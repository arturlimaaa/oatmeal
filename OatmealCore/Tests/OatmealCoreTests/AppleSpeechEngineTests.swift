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
import Speech
import XCTest
@testable import OatmealCore

/// The real on-device recogniser, fed the rendered `say` fixtures the way a
/// capture tap delivers audio. Bounds come from docs/design/spike-apple-speech.md.
final class AppleSpeechEngineTests: XCTestCase {
    private let engine = AppleSpeechEngine()

    /// The spike measured about 1.0 s with `.fastResults` and 3.9 s (en) or
    /// 11.6 s (pt-BR) without, so this bound fails if `.fastResults` is lost.
    private static let firstPartialBound: Duration = .seconds(2)
    /// The spike measured WER 0.13 (en) and 0.15 (pt-BR) on these voices.
    private static let maxWER = 0.25

    func testEnglishStreamsPartialsThenMatchingFinals() async throws {
        try await requireSpeechAssets("en-US")

        let run = try await transcribe("en-US", paced: true)

        XCTAssertEqual(run.verdict, Verdict(), "\(run)")
    }

    func testPortugueseStreamsPartialsThenMatchingFinals() async throws {
        try await requireSpeechAssets("pt-BR")

        let run = try await transcribe("pt-BR", paced: true)

        XCTAssertEqual(run.verdict, Verdict(), "\(run)")
    }

    /// Fed raw, Float32 or stereo input traps inside the framework, so a pass
    /// here means the engine converted it.
    func testConvertsStereoFloat32At48kHz() async throws {
        try await requireSpeechAssets("en-US")
        let fixture = try SayFixture("en-US")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("stereo48k-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try say(fixture.reference, voice: "Samantha", format: "LEF32@48000", channels: 2, to: url)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.processingFormat, AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))

        let run = try await stream(chunks(of: file), locale: "en-US", reference: fixture.reference, paced: false)

        XCTAssertLessThanOrEqual(run.wer, Self.maxWER, "\(run)")
    }

    /// Meetings run one stream per channel in one process.
    func testTwoStreamsTranscribeConcurrently() async throws {
        try await requireSpeechAssets("en-US")
        try await requireSpeechAssets("pt-BR")

        async let en = transcribe("en-US", paced: false)
        async let pt = transcribe("pt-BR", paced: false)
        let runs = try await [en, pt]

        XCTAssertEqual(runs.map { $0.wer <= Self.maxWER }, [true, true], "\(runs)")
    }

    /// A wrong sample rate is reported only on the results sequence (spike Q3).
    /// `finish` must throw it rather than hang or return partial text.
    func testResultsErrorSurfacesFromFinish() async throws {
        try await requireSpeechAssets("en-US")
        let transcriber = SpeechTranscriber(
            locale: Locale(identifier: "en_US"), transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        let wrongRate = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true))
        let stream = try await AppleSpeechStream.start(
            SpeechAnalyzer(modules: [transcriber]), transcriber: transcriber, format: wrongRate)
        let file = try AVAudioFile(forReading: SayFixture("en-US").audio)
        for buffer in try chunks(of: file) { stream.feed(buffer) }
        let finished = expectation(description: "finish returned")
        let outcome = Outcome()

        Task {
            do { try await stream.finish() } catch { outcome.error = error }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 10)

        // The analyzer's own error, not one from the stream's converter.
        XCTAssertEqual((outcome.error as NSError?)?.domain, SFSpeechError.errorDomain, "\(String(describing: outcome.error))")
    }

    func testCancelEndsSegmentsWithCancellation() async throws {
        try await requireSpeechAssets("en-US")
        let stream = try await engine.start(locale: Locale(identifier: "en-US"), partials: true)
        let file = try AVAudioFile(forReading: SayFixture("en-US").audio)
        for buffer in try chunks(of: file).prefix(10) { stream.feed(buffer) }

        stream.cancel()

        do {
            for try await _ in stream.segments {}
            XCTFail("segments ended without an error")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    // MARK: Readiness

    func testUnsupportedLocaleReportsUnsupported() async {
        let status = await engine.assetStatus(for: Locale(identifier: "ru-RU"))

        XCTAssertEqual(status, .unsupportedLocale)
    }

    func testStartOnUnsupportedLocaleThrowsUnsupported() async {
        await XCTAssertThrowsTranscriptionError(.speechLocaleUnsupported) {
            _ = try await self.engine.start(locale: Locale(identifier: "ru-RU"), partials: true)
        }
    }

    func testSupportedLocaleWithoutAssetsNeedsDownload() async throws {
        let locale = try await uninstalledSupportedLocale()

        let status = await engine.assetStatus(for: locale)

        XCTAssertEqual(status, .needsDownload)
    }

    func testStartWithoutAssetsThrowsModelNotInstalled() async throws {
        let locale = try await uninstalledSupportedLocale()

        await XCTAssertThrowsTranscriptionError(.speechModelNotInstalled) {
            _ = try await self.engine.start(locale: locale, partials: true)
        }
    }

    func testPrepareOnInstalledLocaleReportsComplete() async throws {
        try await requireSpeechAssets("en-US")
        let reported = Outcome()

        try await engine.prepare(for: Locale(identifier: "en-US")) { reported.fraction = $0 }

        XCTAssertEqual(reported.fraction, 1)
    }

    func testWordErrorRateCountsEditsOverReferenceWords() {
        let wer = wordErrorRate(reference: "Bom dia, a sala três", hypothesis: "bom dia sala 3")

        XCTAssertEqual(wer, 0.4)
    }

    // MARK: Helpers

    private struct Verdict: Equatable {
        var partialInTime = true
        var partialBeforeFirstFinal = true
        var accurate = true
    }

    private struct Run: CustomStringConvertible {
        var firstPartial: Duration?
        var partialBeforeFirstFinal: Bool
        var text: String
        var wer: Double

        var verdict: Verdict {
            Verdict(
                partialInTime: firstPartial.map { $0 < AppleSpeechEngineTests.firstPartialBound } ?? false,
                partialBeforeFirstFinal: partialBeforeFirstFinal,
                accurate: wer <= AppleSpeechEngineTests.maxWER)
        }

        var description: String {
            "first partial \(firstPartial.map { "\($0)" } ?? "none"), WER \(wer), text \"\(text)\""
        }
    }

    private final class Outcome: @unchecked Sendable {
        var error: Error?
        var fraction: Double?
    }

    private func uninstalledSupportedLocale() async throws -> Locale {
        try XCTSkipUnless(AppleSpeechEngine.isAvailable, "SpeechTranscriber is unavailable on this Mac")
        let installed = Set(await SpeechTranscriber.installedLocales.map(\.identifier))
        guard let candidate = await SpeechTranscriber.supportedLocales.first(where: { !installed.contains($0.identifier) })
        else { throw XCTSkip("no supported locale is uninstalled on this Mac, so none can report needsDownload") }
        return candidate
    }

    private func transcribe(_ id: String, paced: Bool) async throws -> Run {
        let fixture = try SayFixture(id)
        let file = try AVAudioFile(forReading: fixture.audio)
        return try await stream(chunks(of: file), locale: id, reference: fixture.reference, paced: paced)
    }

    /// Paced runs sleep until each buffer's audio would have been captured.
    private func stream(
        _ buffers: [AVAudioPCMBuffer], locale: String, reference: String, paced: Bool
    ) async throws -> Run {
        let stream = try await engine.start(locale: Locale(identifier: locale), partials: true)
        let clock = ContinuousClock()
        let started = clock.now
        let collected = Task {
            var events: [(at: ContinuousClock.Instant, segment: Segment)] = []
            for try await segment in stream.segments { events.append((clock.now, segment)) }
            return events
        }
        var audio = 0.0
        for buffer in buffers {
            audio += Double(buffer.frameLength) / buffer.format.sampleRate
            if paced { try await Task.sleep(until: started + .seconds(audio), clock: clock) }
            stream.feed(buffer)
        }
        try await stream.finish()
        let events = try await collected.value

        let firstPartial = events.first { !$0.segment.isFinal && !$0.segment.text.isEmpty }
        let firstFinal = events.firstIndex { $0.segment.isFinal }
        let firstPartialIndex = events.firstIndex { !$0.segment.isFinal }
        let text = events.filter(\.segment.isFinal).map(\.segment.text).joined()
        let run = Run(
            firstPartial: firstPartial.map { $0.at - started },
            partialBeforeFirstFinal: (firstPartialIndex ?? .max) < (firstFinal ?? .max),
            text: text,
            wer: wordErrorRate(reference: reference, hypothesis: text))
        // Measurements in the log let a reviewer compare runs against the spike.
        print("\(locale) \(paced ? "paced" : "unpaced") \(buffers[0].format): \(run)")
        return run
    }

    /// 100 ms buffers in the file's processing format, which is Float32.
    private func chunks(of file: AVAudioFile) throws -> [AVAudioPCMBuffer] {
        let frames = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        var buffers: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            try file.read(into: buffer)
            buffers.append(buffer)
        }
        return buffers
    }

    private func say(
        _ text: String, voice: String, format: String, channels: Int, to url: URL
    ) throws {
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = [
            "-v", voice, "-o", url.path, "--file-format=WAVE",
            "--data-format=\(format)", "--channels=\(channels)", text,
        ]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0, "say failed: is the \(voice) voice installed?")
    }
}

/// A rendered `say` clip and the text spoken into it.
struct SayFixture {
    let audio: URL
    let reference: String

    init(_ name: String) throws {
        let dir = "Fixtures/say"
        audio = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "wav", subdirectory: dir))
        reference = try String(
            contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: dir)),
            encoding: .utf8)
    }
}

/// Speech tests skip, never fail, on a Mac without the locale's model. CI runners have none.
func requireSpeechAssets(_ id: String) async throws {
    let status = await AppleSpeechEngine().assetStatus(for: Locale(identifier: id))
    try XCTSkipUnless(status == .ready, "\(id) speech assets are not installed on this Mac (\(status))")
}

/// Lenient on purpose: case and punctuation are ignored, numbers are not
/// normalised. Accented letters count as letters.
func wordErrorRate(reference: String, hypothesis: String) -> Double {
    func words(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
    let ref = words(reference), hyp = words(hypothesis)
    guard !ref.isEmpty else { return hyp.isEmpty ? 0 : 1 }
    var row = Array(0...hyp.count)
    for i in 1...ref.count {
        var diagonal = row[0]
        row[0] = i
        for j in stride(from: 1, through: hyp.count, by: 1) {
            let above = row[j]
            row[j] = min(row[j] + 1, row[j - 1] + 1, diagonal + (ref[i - 1] == hyp[j - 1] ? 0 : 1))
            diagonal = above
        }
    }
    return Double(row[hyp.count]) / Double(ref.count)
}

func XCTAssertThrowsTranscriptionError(
    _ expected: TranscriptionError, file: StaticString = #filePath, line: UInt = #line,
    _ body: () async throws -> Void
) async {
    do {
        try await body()
        XCTFail("expected \(expected), got no error", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? TranscriptionError, expected, file: file, line: line)
    }
}
