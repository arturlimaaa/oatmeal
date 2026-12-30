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
import Darwin
import XCTest
@testable import OatmealCore

/// The PRD 01 section 6 bake-off: each test is one engine row and one locale,
/// scored on the FLEURS and `say` fixtures. Opt-in, because the paced rows run
/// in real time and Parakeet downloads its model on the first run:
///
///   OATMEAL_BENCH=1 scripts/test.sh --filter BenchTests
///
/// Each run writes `OatmealCore/.build/bench/<UTC>-<row>-<locale>.json`.
final class BenchTests: XCTestCase {
    func testAppleSpeechStreamingEnglish() async throws { try await bench(.appleSpeechStreaming, "en-US") }
    func testAppleSpeechStreamingPortuguese() async throws { try await bench(.appleSpeechStreaming, "pt-BR") }
    func testAppleSpeechBatchEnglish() async throws { try await bench(.appleSpeechBatch, "en-US") }
    func testAppleSpeechBatchPortuguese() async throws { try await bench(.appleSpeechBatch, "pt-BR") }
    func testAppleDictationStreamingEnglish() async throws { try await bench(.appleDictationStreaming, "en-US") }
    func testAppleDictationStreamingPortuguese() async throws { try await bench(.appleDictationStreaming, "pt-BR") }
    func testParakeetStreamingEnglish() async throws { try await bench(.parakeetStreaming, "en-US") }
    func testParakeetStreamingPortuguese() async throws { try await bench(.parakeetStreaming, "pt-BR") }
    func testParakeetBatchEnglish() async throws { try await bench(.parakeetBatch, "en-US") }
    func testParakeetBatchPortuguese() async throws { try await bench(.parakeetBatch, "pt-BR") }
    func testDictationLiveEnglish() async throws { try await bench(.dictationLive, "en-US") }
    func testDictationLivePortuguese() async throws { try await bench(.dictationLive, "pt-BR") }
    func testDictationLiveOnePillEnglish() async throws { try await bench(.dictationLiveOnePill, "en-US") }
    func testDictationLiveOnePillPortuguese() async throws { try await bench(.dictationLiveOnePill, "pt-BR") }

    /// Noise at -60 dBFS, a breath 14 dB above it, then speech 40 dB above it: onset is the speech,
    /// at full level and 40 dB down, where no frame reaches -40 dBFS.
    func testSpeechOnsetIsTheFirst20msFrame20dBAboveTheNoiseFloorAtAnyLevel() {
        let clip = [Float](repeating: 0.001, count: 8_000) + [Float](repeating: 0.005, count: 3_200)
            + [Float](repeating: 0.1, count: 4_800)

        let onsets = [speechOnset(clip, sampleRate: 16_000), speechOnset(clip.map { $0 / 100 }, sampleRate: 16_000)]

        XCTAssertEqual(onsets, [0.7, 0.7])
    }

    /// Frames 0, 1 and 3 show changed text. Frame 1's two updates show only its last.
    /// Growing the last word is not a rewrite; dropping the comma from "Chile," is.
    func testPillRewritesCountChangedEarlierWordsPerShownFrame() {
        let updates: [(at: Duration, text: String)] = [
            (.milliseconds(5), "Chile"), (.milliseconds(21), "Chili's"), (.milliseconds(39), "Chile, the"),
            (.milliseconds(45), "Chile, the"), (.milliseconds(61), "Chile the valley"),
        ]

        XCTAssertEqual(pillRewrites(updates), PillRewrites(updates: 3, rewrites: 1))
    }

    func testPercentileRanksAMissingValueAboveEveryMeasurement() {
        let values: [Int?] = [nil, 300, 100, 200]

        XCTAssertEqual([percentile(values, 0.5), percentile(values, 0.95)], [200, nil])
    }

    // MARK: Runner

    /// From the 2026-10-23 run (docs/bench): FLEURS WER plus 2 points, and each p95
    /// doubled or plus 500 ms, whichever is larger, rounded up to 100 ms. Latency
    /// gets the wide margin because the Mac is shared: its load average ran from 4 to 60.
    /// Lowering a limit is an owner decision (PRD 01 section 5).
    private static let limits: [String: Limit] = [
        "apple-speech-streaming/en-US": Limit(fleursWER: 0.085, firstPartialP95Ms: 3800, releaseToFinalP95Ms: 800),
        "apple-speech-streaming/pt-BR": Limit(fleursWER: 0.066, firstPartialP95Ms: 3000, releaseToFinalP95Ms: 600),
        "apple-speech-batch/en-US": Limit(fleursWER: 0.090, firstPartialP95Ms: nil, releaseToFinalP95Ms: 1200),
        "apple-speech-batch/pt-BR": Limit(fleursWER: 0.064, firstPartialP95Ms: nil, releaseToFinalP95Ms: 1100),
        "apple-dictation-streaming/en-US": Limit(fleursWER: 0.120, firstPartialP95Ms: 3500, releaseToFinalP95Ms: 900),
        "apple-dictation-streaming/pt-BR": Limit(fleursWER: 0.082, firstPartialP95Ms: 2200, releaseToFinalP95Ms: 600),
        "parakeet-v3-streaming/en-US": Limit(fleursWER: 0.062, firstPartialP95Ms: 6800, releaseToFinalP95Ms: 800),
        "parakeet-v3-streaming/pt-BR": Limit(fleursWER: 0.045, firstPartialP95Ms: 3200, releaseToFinalP95Ms: 800),
        "parakeet-v3-batch/en-US": Limit(fleursWER: 0.062, firstPartialP95Ms: nil, releaseToFinalP95Ms: 2100),
        "parakeet-v3-batch/pt-BR": Limit(fleursWER: 0.045, firstPartialP95Ms: nil, releaseToFinalP95Ms: 1300),
        // Same rule, from the median of three 2026-10-25 runs per row.
        "dictation-live/en-US": Limit(fleursWER: 0.088, firstPartialP95Ms: 2900, releaseToFinalP95Ms: 800),
        "dictation-live/pt-BR": Limit(fleursWER: 0.070, firstPartialP95Ms: 1800, releaseToFinalP95Ms: 700),
        "dictation-live-1-pill/en-US": Limit(fleursWER: 0.095, firstPartialP95Ms: 3800, releaseToFinalP95Ms: 800),
        "dictation-live-1-pill/pt-BR": Limit(fleursWER: 0.070, firstPartialP95Ms: 3000, releaseToFinalP95Ms: 700),
    ]

    private func bench(_ row: Row, _ id: String) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OATMEAL_BENCH"] == "1", "set OATMEAL_BENCH=1 to run the bake-off")
        let locale = Locale(identifier: id)
        switch await row.engine.assetStatus(for: locale) {
        case .ready: break
        case .needsDownload: try await row.engine.prepare(for: locale) { _ in }
        case .unsupportedLocale: throw XCTSkip("\(row.name) cannot run \(id) on this Mac")
        }
        let loadAtStart = currentLoadAverage()
        let coldStart = try await ContinuousClock().measure {
            try await row.engine.start(locale: locale, partials: row.streaming).cancel()
        }
        var clips: [Clip] = []
        for fixture in try Fixture.all(id) {
            if let leads = row.partialLeads {
                clips.append(try await live(row, leads: leads, fixture, locale: locale))
            } else {
                clips.append(try await run(row, fixture, locale: locale))
            }
        }

        let report = try Report(row: row, locale: id, coldStartMs: coldStart.ms, loadAtStart: loadAtStart, clips: clips)
        let url = try report.write()
        print("\(url.path)\n\(report.summary)")

        let limit = try XCTUnwrap(Self.limits["\(row.name)/\(id)"], "no threshold measured for \(row.name)/\(id)")
        XCTAssertEqual(report.verdict(limit), Verdict(), report.summary)
    }

    /// Streaming rows start before speech and feed at real-time pace, so
    /// release is the end of feed. Batch rows start after release, as today's
    /// dictation does, so their release-to-final includes start and decode.
    private func run(_ row: Row, _ fixture: Fixture, locale: Locale) async throws -> Clip {
        let buffers = try fixture.buffers()
        let onset = speechOnset(buffers.flatMap { Array(UnsafeBufferPointer(start: $0.floatChannelData![0], count: Int($0.frameLength))) },
                                sampleRate: buffers[0].format.sampleRate)
        let clock = ContinuousClock()
        let requested = clock.now
        let stream = try await row.engine.start(locale: locale, partials: row.streaming)
        let started = clock.now
        let collected = Task {
            var events: [(at: ContinuousClock.Instant, segment: Segment)] = []
            for try await segment in stream.segments { events.append((clock.now, segment)) }
            return events
        }
        var fed = Duration.zero
        for buffer in buffers {
            fed += .seconds(Double(buffer.frameLength) / buffer.format.sampleRate)
            if row.streaming { try await Task.sleep(until: started + fed, clock: clock) }
            stream.feed(buffer)
        }
        let released = row.streaming ? clock.now : requested
        try await stream.finish()
        let finished = clock.now
        let events = try await collected.value

        let hypothesis = events.filter(\.segment.isFinal).map(\.segment.text).joined()
        let firstPartial = events.first { !$0.segment.isFinal && !$0.segment.text.trimmingCharacters(in: .whitespaces).isEmpty }
        return Clip(
            set: fixture.set, id: fixture.id, reference: fixture.reference, hypothesis: hypothesis,
            score: score(reference: fixture.reference, hypothesis: hypothesis, locale: locale),
            seconds: fed.asSeconds, onsetMs: Int(onset * 1000), startMs: (started - requested).ms,
            firstPartialMs: row.streaming ? firstPartial.map { ($0.at - (started + .seconds(onset))).ms } : nil,
            releaseToFinalMs: (finished - released).ms, firstAudioMs: nil, pill: nil, pillUpdates: nil)
    }

    /// The app's live path, `DictationCoordinator.startLive`, fed like the mic:
    /// key-down at zero, then each 100 ms buffer once its last frame is captured.
    /// The mic's own start, about 25 ms when prewarmed, is outside it.
    @MainActor
    private func live(_ row: Row, leads: [TimeInterval], _ fixture: Fixture, locale: Locale) async throws -> Clip {
        let buffers = try fixture.buffers()
        let onset = speechOnset(buffers.flatMap { Array(UnsafeBufferPointer(start: $0.floatChannelData![0], count: Int($0.frameLength))) },
                                sampleRate: buffers[0].format.sampleRate)
        let engine = StartClock(row.engine)
        let clock = ContinuousClock()
        var pill: [(at: ContinuousClock.Instant, text: String)] = []
        let keyDown = clock.now
        let live = DictationCoordinator.startLive(engine, locale: locale, partialLeads: leads) { text in
            pill.append((clock.now, text))
        }
        var fed = Duration.zero
        for buffer in buffers {
            fed += .seconds(Double(buffer.frameLength) / buffer.format.sampleRate)
            try await Task.sleep(until: keyDown + fed, clock: clock)
            live.input.yield(buffer)
        }
        let released = clock.now
        live.input.finish()
        let finals = try await live.finals.value
        let finished = clock.now

        let hypothesis = finals.map(\.text).joined()
        let firstPartial = pill.first { !$0.text.isEmpty }?.at
        return Clip(
            set: fixture.set, id: fixture.id, reference: fixture.reference, hypothesis: hypothesis,
            score: score(reference: fixture.reference, hypothesis: hypothesis, locale: locale),
            seconds: fed.asSeconds, onsetMs: Int(onset * 1000), startMs: try XCTUnwrap(engine.started.map { ($0 - keyDown).ms }),
            firstPartialMs: firstPartial.map { ($0 - (keyDown + .seconds(onset))).ms },
            releaseToFinalMs: (finished - released).ms, firstAudioMs: engine.firstAudio.map { ($0 - keyDown).ms },
            pill: pillRewrites(pill.map { ($0.at - keyDown, $0.text) }),
            pillUpdates: pill.map { PillUpdate(ms: ($0.at - keyDown).ms, text: $0.text) })
    }
}

// MARK: Rows

struct Row: Sendable {
    let name: String
    let engine: any TranscriptionEngine
    let model: String
    /// Streaming rows ask for partials and are fed in real time. Batch rows decode the clip after release, unpaced.
    let streaming: Bool
    /// Live rows run the app's dictation path with these pill leads instead of one engine stream.
    var partialLeads: [TimeInterval]? = nil

    /// One instance, so the Parakeet model loads once per process.
    private static let parakeet = ParakeetEngine()
    private static let parakeetModel = "parakeet-tdt-0.6b-v3-coreml, int8 encoder, FluidAudio 0.17.7 SlidingWindowAsrManager"

    static let appleSpeechStreaming = Row(
        name: "apple-speech-streaming", engine: AppleSpeechEngine(),
        model: "SpeechTranscriber, reportingOptions [.volatileResults, .fastResults]", streaming: true)
    static let appleSpeechBatch = Row(
        name: "apple-speech-batch", engine: AppleSpeechEngine(), model: "SpeechTranscriber, reportingOptions []",
        streaming: false)
    static let appleDictationStreaming = Row(
        name: "apple-dictation-streaming", engine: DictationEngine(),
        model: "DictationTranscriber, preset .progressiveShortDictation", streaming: true)
    static let parakeetStreaming = Row(
        name: "parakeet-v3-streaming", engine: parakeet, model: parakeetModel + ", partials", streaming: true)
    static let parakeetBatch = Row(
        name: "parakeet-v3-batch", engine: parakeet, model: parakeetModel + ", finals only", streaming: false)
    static let dictationLive = Row(
        name: "dictation-live", engine: AppleSpeechEngine(),
        model: "SpeechTranscriber: inserted text from a finals-only stream; pill from the first of 3 [.volatileResults, .fastResults] streams, led by 0, 1/3 and 2/3 s of silence, to show words",
        streaming: true, partialLeads: DictationCoordinator.partialLeads)
    static let dictationLiveOnePill = Row(
        name: "dictation-live-1-pill", engine: AppleSpeechEngine(),
        model: "SpeechTranscriber: inserted text from a finals-only stream; pill from 1 [.volatileResults, .fastResults] stream",
        streaming: true, partialLeads: [0])
}

/// Times the finals-only stream from key-down: when `start` returns and when
/// it first takes audio, the part of first-partial latency the app controls.
final class StartClock: TranscriptionEngine, @unchecked Sendable {
    private let engine: any TranscriptionEngine
    private let lock = NSLock()
    private var startedAt: ContinuousClock.Instant?
    private var firstAudioAt: ContinuousClock.Instant?

    init(_ engine: any TranscriptionEngine) {
        self.engine = engine
    }

    var started: ContinuousClock.Instant? { lock.withLock { startedAt } }
    var firstAudio: ContinuousClock.Instant? { lock.withLock { firstAudioAt } }
    var id: EngineID { engine.id }

    func assetStatus(for locale: Locale) async -> AssetStatus { await engine.assetStatus(for: locale) }

    func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await engine.prepare(for: locale, progress: progress)
    }

    func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
        let stream = try await engine.start(locale: locale, partials: partials)
        guard !partials else { return stream }
        lock.withLock { startedAt = .now }
        return Timed(stream) { [weak self] in
            guard let self else { return }
            lock.withLock { self.firstAudioAt = self.firstAudioAt ?? .now }
        }
    }

    private final class Timed: TranscriptionStream, @unchecked Sendable {
        private let stream: any TranscriptionStream
        private let fed: () -> Void

        init(_ stream: any TranscriptionStream, fed: @escaping () -> Void) {
            self.stream = stream
            self.fed = fed
        }

        var segments: AsyncThrowingStream<Segment, Error> { stream.segments }

        func feed(_ buffer: AVAudioPCMBuffer) {
            stream.feed(buffer)
            fed()
        }

        func finish() async throws { try await stream.finish() }
        func cancel() { stream.cancel() }
    }
}

struct Limit {
    let fleursWER: Double
    /// Nil for batch rows, which report no partials.
    let firstPartialP95Ms: Int?
    let releaseToFinalP95Ms: Int
}

struct Verdict: Equatable {
    var werWithinLimit = true
    var firstPartialWithinLimit = true
    var releaseToFinalWithinLimit = true
}

// MARK: Fixtures

struct Fixture {
    let set: String
    let id: String
    let audio: URL
    let reference: String

    static let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// The FLEURS clips in id order, then the `say` clip.
    static func all(_ locale: String) throws -> [Fixture] {
        let fleurs = tests.appending(path: "Bench/Fixtures/fleurs/\(locale)")
        let ids = try FileManager.default.contentsOfDirectory(atPath: fleurs.path)
            .filter { $0.hasSuffix(".flac") }.map { String($0.dropLast(5)) }.sorted()
        return try ids.map { try Fixture(set: "fleurs", id: $0, audio: fleurs.appending(path: "\($0).flac")) }
            + [Fixture(set: "say", id: locale, audio: tests.appending(path: "Fixtures/say/\(locale).wav"))]
    }

    init(set: String, id: String, audio: URL) throws {
        self.set = set
        self.id = id
        self.audio = audio
        reference = try String(contentsOf: audio.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 100 ms buffers in the file's processing format, 16 kHz mono Float32, as the capture tap delivers.
    func buffers() throws -> [AVAudioPCMBuffer] {
        let file = try AVAudioFile(forReading: audio)
        var buffers: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.processingFormat.sampleRate / 10)))
            try file.read(into: buffer)
            buffers.append(buffer)
        }
        return buffers
    }
}

/// Speech onset: the first 20 ms frame 20 dB above the clip's noise floor, its
/// 10th-percentile frame. PRD 01 says -40 dBFS, but 15 of the 20 FLEURS en
/// clips never reach it.
func speechOnset(_ samples: [Float], sampleRate: Double) -> TimeInterval {
    let frame = Int(sampleRate / 50)
    let levels = stride(from: 0, to: samples.count - frame + 1, by: frame).map { start in
        sqrt(samples[start..<start + frame].reduce(0) { $0 + Double($1) * Double($1) } / Double(frame))
    }
    guard !levels.isEmpty else { return 0 }
    // -100 dBFS keeps digital silence from making any dither count as speech.
    let floor = max(levels.sorted()[levels.count / 10], 1e-5)
    let first = levels.firstIndex { $0 > floor * 10 } ?? 0
    return Double(first * frame) / sampleRate
}

/// Pill flicker as a user would see it: the last text of each 20 ms frame, one
/// update per frame whose text changed. A rewrite changes any word but the last one shown before.
struct PillRewrites: Encodable, Equatable {
    var updates = 0
    var rewrites = 0

    static func + (a: Self, b: Self) -> Self { Self(updates: a.updates + b.updates, rewrites: a.rewrites + b.rewrites) }
}

func pillRewrites(_ updates: [(at: Duration, text: String)]) -> PillRewrites {
    var shown: [(frame: Int64, text: String)] = []
    for update in updates {
        let frame = Int64(update.at / .milliseconds(20))
        if shown.last?.frame == frame { shown.removeLast() }
        shown.append((frame, update.text))
    }
    var result = PillRewrites()
    var previous: [Substring] = []
    for (_, text) in shown {
        let words = text.split(separator: " ")
        guard words != previous else { continue }
        result.updates += 1
        if !words.starts(with: previous.dropLast()) { result.rewrites += 1 }
        previous = words
    }
    return result
}

func currentLoadAverage() -> Double {
    var loads = [Double](repeating: 0, count: 1)
    getloadavg(&loads, 1)
    return (loads[0] * 10).rounded() / 10
}

/// Nearest rank. A clip with no value, such as no partial at all, ranks above
/// every measured one, so a percentile that lands on it is nil.
func percentile(_ values: [Int?], _ p: Double) -> Int? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted { ($0 ?? .max) < ($1 ?? .max) }
    return sorted[Int((p * Double(sorted.count)).rounded(.up)) - 1]
}

// MARK: Report

struct Clip: Encodable {
    let set: String
    let id: String
    let reference: String
    let hypothesis: String
    let score: Score
    let seconds: Double
    let onsetMs: Int
    let startMs: Int
    let firstPartialMs: Int?
    let releaseToFinalMs: Int
    /// Live rows: from key-down to the finals-only stream's first audio.
    let firstAudioMs: Int?
    /// Live rows: how the pill changed, and every text it was given, in ms from key-down.
    let pill: PillRewrites?
    let pillUpdates: [PillUpdate]?
}

struct PillUpdate: Encodable {
    let ms: Int
    let text: String
}

struct Percentiles: Encodable {
    let p50: Int?
    let p95: Int?

    init(_ values: [Int?]) {
        p50 = percentile(values, 0.5)
        p95 = percentile(values, 0.95)
    }
}

struct Report: Encodable {
    let row: String
    let engine: String
    let model: String
    let mode: String
    let locale: String
    let date: String
    let gitDescribe: String
    let macModel: String
    let chip: String
    let macOS: String
    /// One-minute load average at the start and end of the run. The Mac is shared, so latency varies with it.
    let loadAverage: [Double]
    let coldStartMs: Int
    let sets: [String: Score]
    let firstPartialMs: Percentiles?
    let releaseToFinalMs: Percentiles
    /// Engine rows: `start` alone. Live rows: from key-down until the finals-only stream started.
    let startMs: Percentiles
    let firstAudioMs: Percentiles?
    let pill: PillRewrites?
    let clips: [Clip]

    init(row: Row, locale: String, coldStartMs: Int, loadAtStart: Double, clips: [Clip]) throws {
        self.row = row.name
        engine = row.engine.id.rawValue
        model = row.model
        mode = row.streaming ? "streaming" : "batch"
        self.locale = locale
        date = Date.now.formatted(.iso8601)
        gitDescribe = try Self.git("describe", "--always", "--dirty", "--abbrev=40")
        macModel = Self.sysctl("hw.model")
        chip = Self.sysctl("machdep.cpu.brand_string")
        let os = ProcessInfo.processInfo.operatingSystemVersion
        macOS = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion) (\(Self.sysctl("kern.osversion")))"
        loadAverage = [loadAtStart, currentLoadAverage()]
        self.coldStartMs = coldStartMs
        sets = Dictionary(grouping: clips, by: \.set).mapValues { $0.map(\.score).reduce(Score(), +) }
        firstPartialMs = row.streaming ? Percentiles(clips.map(\.firstPartialMs)) : nil
        releaseToFinalMs = Percentiles(clips.map(\.releaseToFinalMs))
        startMs = Percentiles(clips.map(\.startMs))
        firstAudioMs = row.partialLeads == nil ? nil : Percentiles(clips.map(\.firstAudioMs))
        pill = row.partialLeads == nil ? nil : clips.compactMap(\.pill).reduce(PillRewrites(), +)
        self.clips = clips
    }

    var summary: String {
        let wer = sets.sorted { $0.key < $1.key }.map { name, s in
            "\(name) WER \(String(format: "%.3f", s.wer)) (\(s.edits)/\(s.words)), numbers \(s.numberErrors)/\(s.numbers) missed, terms \(s.termErrors)/\(s.terms) missed"
        }
        let partial = firstPartialMs.map { "first partial p50 \($0.p50.map(String.init) ?? "none") p95 \($0.p95.map(String.init) ?? "none") ms" } ?? "no partials"
        let audio = (firstAudioMs.map { ["first audio p50 \($0.p50 ?? 0) p95 \($0.p95 ?? 0) ms"] } ?? [])
            + (pill.map { ["pill rewrites \($0.rewrites) of \($0.updates) updates"] } ?? [])
        return "\(row) \(locale): " + (wer + [partial] + audio + ["release-to-final p50 \(releaseToFinalMs.p50 ?? 0) p95 \(releaseToFinalMs.p95 ?? 0) ms, cold start \(coldStartMs) ms, load \(loadAverage)"]).joined(separator: "; ")
    }

    func verdict(_ limit: Limit) -> Verdict {
        Verdict(
            werWithinLimit: (sets["fleurs"]?.wer ?? 1) <= limit.fleursWER,
            firstPartialWithinLimit: limit.firstPartialP95Ms.map { bound in (firstPartialMs?.p95).map { $0 <= bound } ?? false } ?? true,
            releaseToFinalWithinLimit: (releaseToFinalMs.p95 ?? .max) <= limit.releaseToFinalP95Ms)
    }

    func write() throws -> URL {
        let dir = Fixture.tests.deletingLastPathComponent().appending(path: ".build/bench")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Date.now.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))
        let url = dir.appending(path: "\(stamp)-\(row)-\(locale).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url)
        return url
    }

    private static func git(_ arguments: String...) throws -> String {
        let git = Process()
        let out = Pipe()
        git.executableURL = URL(filePath: "/usr/bin/git")
        git.arguments = ["-C", Fixture.tests.path] + arguments
        git.standardOutput = out
        try git.run()
        git.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        var value = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &value, &size, nil, 0)
        return String(cString: value)
    }
}

private extension Duration {
    var ms: Int { Int((asSeconds * 1000).rounded()) }
    var asSeconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
