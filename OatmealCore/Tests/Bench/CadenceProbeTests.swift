// Copyright 2026 Artur Lima
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import AVFoundation
import XCTest
@testable import OatmealCore

/// Maps when `SpeechTranscriber` emits volatile results, which decides what the
/// app can do about first-partial latency (docs/bench, "First partial"). Each
/// mode feeds the first 10 FLEURS clips in real time through pill streams only:
///
///   OATMEAL_BENCH=1 scripts/test.sh --filter CadenceProbeTests
///
/// Each test prints one line per clip and mode, then p50 and p95 per mode.
final class CadenceProbeTests: XCTestCase {
    /// A start 500 ms late with the backlog replayed, as a slow analyzer start would cause, and 20 ms buffers.
    func testStartDelayAndBufferSizeEnglish() async throws { try await probe("en-US", [.realtime, .backlog500, .buffers20]) }
    func testStartDelayAndBufferSizePortuguese() async throws { try await probe("pt-BR", [.realtime, .backlog500, .buffers20]) }
    /// Concurrent pill streams led by silence, as `DictationCoordinator.partialLeads` does.
    func testLeadsEnglish() async throws { try await probe("en-US", [.realtime, .leads2, .leads3, .leads4]) }
    func testLeadsPortuguese() async throws { try await probe("pt-BR", [.realtime, .leads2, .leads3, .leads4]) }

    struct Mode {
        let name: String
        var bufferMs = 100
        /// Feeding starts this long after the stream was requested, then catches up on the backlog.
        var delayMs = 0
        /// One stream per lead, each fed that much silence first. The first partial is the earliest of them.
        var leads: [Double] = [0]

        static let realtime = Mode(name: "realtime")
        static let backlog500 = Mode(name: "backlog500", delayMs: 500)
        static let buffers20 = Mode(name: "buffers20", bufferMs: 20)
        static let leads2 = Mode(name: "leads 0, 1/2", leads: [0, 0.5])
        static let leads3 = Mode(name: "leads 0, 1/3, 2/3", leads: [0, 1.0 / 3, 2.0 / 3])
        static let leads4 = Mode(name: "leads 0, 1/4, 1/2, 3/4", leads: [0, 0.25, 0.5, 0.75])
    }

    private func probe(_ id: String, _ modes: [Mode]) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OATMEAL_BENCH"] == "1", "set OATMEAL_BENCH=1 to run the probe")
        let locale = Locale(identifier: id)
        let engine = AppleSpeechEngine()
        guard await engine.assetStatus(for: locale) == .ready else { throw XCTSkip("no \(id) model on this Mac") }
        try await engine.start(locale: locale, partials: true).cancel()
        let load = currentLoadAverage()
        var firstPartials: [String: [Int?]] = [:]
        for fixture in try Fixture.all(id).filter({ $0.set == "fleurs" }).prefix(10) {
            for mode in modes {
                let (onsetMs, ticks) = try await run(engine, fixture, locale: locale, mode)
                let first = ticks.first.map { $0 - onsetMs }
                firstPartials[mode.name, default: []].append(first)
                print("cadence \(id) \(fixture.id) \(mode.name): onset \(onsetMs) ms, volatile at \(ticks.prefix(5)) ms, first partial \(first.map(String.init) ?? "none") ms")
            }
        }
        for mode in modes {
            let values = firstPartials[mode.name] ?? []
            print("cadence \(id) \(mode.name): first partial p50 \(percentile(values, 0.5).map(String.init) ?? "none") p95 \(percentile(values, 0.95).map(String.init) ?? "none") ms, load \(load) to \(currentLoadAverage())")
        }
    }

    /// Onset and the times of non-empty volatile results, in ms from the clip's first frame
    /// at the capture's pace. `delayMs` counts from the request, so its start cost is inside.
    private func run(_ engine: AppleSpeechEngine, _ fixture: Fixture, locale: Locale, _ mode: Mode) async throws -> (Int, [Int]) {
        let file = try AVAudioFile(forReading: fixture.audio)
        let format = file.processingFormat
        var buffers: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * Double(mode.bufferMs) / 1000)))
            try file.read(into: buffer)
            buffers.append(buffer)
        }
        let onset = speechOnset(buffers.flatMap { Array(UnsafeBufferPointer(start: $0.floatChannelData![0], count: Int($0.frameLength))) },
                                sampleRate: format.sampleRate)
        let clock = ContinuousClock()
        let requested = clock.now
        var streams: [any TranscriptionStream] = []
        for _ in mode.leads { streams.append(try await engine.start(locale: locale, partials: true)) }
        let zero = mode.delayMs > 0 ? requested : clock.now
        let collectors = streams.map { stream in
            Task {
                var ticks: [ContinuousClock.Instant] = []
                for try await segment in stream.segments where !segment.isFinal && !segment.text.trimmingCharacters(in: .whitespaces).isEmpty {
                    ticks.append(clock.now)
                }
                return ticks
            }
        }
        for (stream, lead) in zip(streams, mode.leads) where lead > 0 {
            let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount((lead * format.sampleRate).rounded())))
            silence.frameLength = silence.frameCapacity
            for i in 0..<Int(silence.frameLength) { silence.floatChannelData![0][i] = 0 }
            stream.feed(silence)
        }
        if mode.delayMs > 0 { try await Task.sleep(until: requested + .milliseconds(mode.delayMs), clock: clock) }
        var fed = Duration.zero
        for buffer in buffers {
            fed += .seconds(Double(buffer.frameLength) / format.sampleRate)
            if clock.now < zero + fed { try await Task.sleep(until: zero + fed, clock: clock) }
            for stream in streams { stream.feed(buffer) }
        }
        for stream in streams { try await stream.finish() }
        var ticks: [ContinuousClock.Instant] = []
        for collector in collectors { ticks += try await collector.value }
        let ms = ticks.sorted().map { instant in
            let d = instant - zero
            return Int((Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15).rounded())
        }
        return (Int(onset * 1000), ms)
    }
}
