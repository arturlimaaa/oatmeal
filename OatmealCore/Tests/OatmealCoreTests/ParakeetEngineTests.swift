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

/// Parakeet TDT v3 on the rendered `say` fixtures.
final class ParakeetEngineTests: XCTestCase {
    private static let engine = ParakeetEngine()
    /// Same bound as the Apple engine on these voices.
    private static let maxWER = 0.25

    /// Paced, because partials stop at release: fed all at once, no preview window runs.
    func testEnglishStreamsPartialsThenOneMatchingFinal() async throws {
        try await requireParakeetModel()

        let run = try await transcribe("en-US", partials: true, paced: true)

        XCTAssertEqual(run.verdict, Verdict(partials: true), "\(run)")
    }

    func testPortugueseTranscribesToOneMatchingFinal() async throws {
        try await requireParakeetModel()

        let run = try await transcribe("pt-BR", partials: false, paced: false)

        XCTAssertEqual(run.verdict, Verdict(partials: false), "\(run)")
    }

    func testWithoutPartialsOnlyTheFinalArrives() async throws {
        try await requireParakeetModel()

        let run = try await transcribe("en-US", partials: false, paced: false)

        XCTAssertEqual(run.verdict, Verdict(partials: false), "\(run)")
    }

    func testCancelEndsSegmentsWithCancellation() async throws {
        try await requireParakeetModel()
        let stream = try await Self.engine.start(locale: Locale(identifier: "en-US"), partials: true)
        for buffer in try chunks(SayFixture("en-US").audio).prefix(10) { stream.feed(buffer) }

        stream.cancel()

        do {
            for try await _ in stream.segments {}
            XCTFail("segments ended without an error")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// A cache whose files exist but do not load must fail in `start` with a typed
    /// error, never by deleting the folder and downloading 470 MB.
    func testModelThatFailsToLoadThrowsNotInstalled() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("parakeet-tdt-0.6b-v3")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        for model in ["Preprocessor", "Encoder", "Decoder", "JointDecisionv3"] {
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent("\(model).mlmodelc"), withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: folder.appendingPathComponent("parakeet_vocab.json"))
        let engine = ParakeetEngine(directory: folder)
        let en = Locale(identifier: "en-US")

        let status = await engine.assetStatus(for: en)
        var thrown: TranscriptionError?
        do { _ = try await engine.start(locale: en, partials: false) } catch { thrown = error as? TranscriptionError }

        XCTAssertEqual(LoadOutcome(status: status, thrown: thrown), LoadOutcome(status: .ready, thrown: .speechModelNotInstalled))
    }

    func testUnsupportedLocaleReportsUnsupported() async {
        let status = await Self.engine.assetStatus(for: Locale(identifier: "ja-JP"))

        XCTAssertEqual(status, .unsupportedLocale)
    }

    func testStartOnUnsupportedLocaleThrowsUnsupported() async {
        await XCTAssertThrowsTranscriptionError(.speechLocaleUnsupported) {
            _ = try await Self.engine.start(locale: Locale(identifier: "ja-JP"), partials: true)
        }
    }

    // MARK: Helpers

    private struct LoadOutcome: Equatable {
        var status: AssetStatus
        var thrown: TranscriptionError?
    }

    private struct Verdict: Equatable {
        var partials: Bool
        var oneFinalLast = true
        var accurate = true
        var engineID = EngineID.parakeet
    }

    private struct Run: CustomStringConvertible {
        var segments: [Segment]
        var reference: String

        var final: String { segments.filter(\.isFinal).map(\.text).joined() }
        var wer: Double { wordErrorRate(reference: reference, hypothesis: final) }

        var verdict: Verdict {
            Verdict(
                partials: segments.contains { !$0.isFinal && !$0.text.isEmpty },
                oneFinalLast: segments.filter(\.isFinal).count == 1 && segments.last?.isFinal == true,
                accurate: wer <= ParakeetEngineTests.maxWER,
                engineID: segments.first?.engineID ?? .appleSpeech)
        }

        var description: String { "WER \(wer), \(segments.count) segments, final \"\(final)\"" }
    }

    /// Paced runs sleep until each buffer's audio would have been captured.
    private func transcribe(_ id: String, partials: Bool, paced: Bool) async throws -> Run {
        let fixture = try SayFixture(id)
        let stream = try await Self.engine.start(locale: Locale(identifier: id), partials: partials)
        let collected = Task { try await stream.segments.reduce(into: [Segment]()) { $0.append($1) } }
        let clock = ContinuousClock()
        let started = clock.now
        var audio = 0.0
        for buffer in try chunks(fixture.audio) {
            audio += Double(buffer.frameLength) / buffer.format.sampleRate
            if paced { try await Task.sleep(until: started + .seconds(audio), clock: clock) }
            stream.feed(buffer)
        }
        try await stream.finish()
        return try await Run(segments: collected.value, reference: fixture.reference)
    }

    /// 100 ms buffers in the file's processing format, as a capture tap delivers them.
    private func chunks(_ url: URL) throws -> [AVAudioPCMBuffer] {
        let file = try AVAudioFile(forReading: url)
        var buffers: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.processingFormat.sampleRate / 10)))
            try file.read(into: buffer)
            buffers.append(buffer)
        }
        return buffers
    }

    /// Opt-in like the Bench rows, so the default gate does not depend on whether
    /// this Mac has the model. Skips, never fails, without it: `prepare` downloads 470 MB.
    private func requireParakeetModel() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OATMEAL_BENCH"] == "1", "set OATMEAL_BENCH=1 to run Parakeet")
        let status = await Self.engine.assetStatus(for: Locale(identifier: "en-US"))
        try XCTSkipUnless(status == .ready, "Parakeet v3 is not downloaded on this Mac (\(status))")
    }
}
