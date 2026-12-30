// Copyright 2026 Google LLC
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
// Modified by Artur Lima for Oatmeal, 2026.

import AVFoundation
import XCTest
@testable import OatmealCore

/// These run the real on-device recogniser through the batch adapter. There is
/// no fake worth writing: the thing under test IS the wiring to SpeechAnalyzer,
/// so a fake would only assert that the test's own stub returns what it was told to.
final class FileTranscriberTests: XCTestCase {
    private var root: URL!
    private static let locale = Locale(identifier: "en-US")

    override func setUp() async throws {
        try await requireSpeechAssets("en-US")
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppleASRTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        // Runs even when setUp skipped before assigning root, which is the case
        // on any machine without the on-device models.
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
    }

    /// Synthesised speech at the exact format CAFWriter produces. The voice is
    /// pinned: `say` otherwise follows the machine's locale, and a French voice
    /// reading English gives the recogniser something no user would ever say.
    private func speak(_ phrase: String) throws -> URL {
        let url = root.appendingPathComponent("speech.wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = [
            "-v", "Samantha", "-o", url.path, "--file-format=WAVE",
            "--data-format=LEI16@16000", "--channels=1", phrase,
        ]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0, "say failed: is the Samantha voice installed?")
        return url
    }

    private func silence(seconds: Double) throws -> URL {
        let url = root.appendingPathComponent("silence.wav")
        let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        let file = try AVAudioFile(
            forWriting: url, settings: format.settings,
            commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        memset(buffer.int16ChannelData![0], 0, Int(frames) * MemoryLayout<Int16>.size)
        try file.write(from: buffer)
        return url
    }

    private func service(
        replacementRules: @escaping @Sendable () -> [ReplacementEngine.Rule] = { [] },
        vocabulary: @escaping @Sendable () -> [String] = { [] }
    ) -> FileTranscriber {
        FileTranscriber(
            engine: AppleSpeechEngine(), locale: Self.locale,
            replacementRules: replacementRules, vocabulary: vocabulary)
    }

    func testTranscribesSpeechAndReportsConfidence() async throws {
        let audio = try speak("The quick brown fox jumps over the lazy dog.")
        let service = self.service()

        let result = try await service.transcribe(
            audioURL: audio, durationSeconds: 3, context: DictationContext())

        XCTAssertTrue(
            result.cleanedTranscript.lowercased().contains("brown fox"),
            "expected the spoken phrase, got \"\(result.cleanedTranscript)\"")
        XCTAssertEqual(result.providerID, .local)
        XCTAssertEqual(result.rawTranscript, result.cleanedTranscript)
        let confidence = try XCTUnwrap(result.meanConfidence)
        XCTAssertTrue((0...1).contains(confidence), "confidence \(confidence) out of range")
    }

    func testSilenceThrowsEmptyTranscript() async throws {
        let audio = try silence(seconds: 2)
        let service = self.service()

        do {
            let result = try await service.transcribe(
                audioURL: audio, durationSeconds: 2, context: DictationContext())
            XCTFail("expected emptyTranscript, got \"\(result.cleanedTranscript)\"")
        } catch let error as TranscriptionError {
            XCTAssertEqual(error, .emptyTranscript)
        }
    }

    func testDictionaryRulesRewriteTheTranscript() async throws {
        let audio = try speak("The quick brown fox jumps over the lazy dog.")
        let service = self.service(
            replacementRules: { [ReplacementEngine.Rule(wrong: "brown", right: "BROWN")] })

        let result = try await service.transcribe(
            audioURL: audio, durationSeconds: 3, context: DictationContext())

        XCTAssertTrue(
            result.cleanedTranscript.contains("BROWN"),
            "dictionary rule did not apply to \"\(result.cleanedTranscript)\"")
        XCTAssertTrue(result.rawTranscript.lowercased().contains("brown"))
    }

    /// The on-device model reliably mishears this one, which is the whole reason
    /// the fuzzy pass exists: SpeechTranscriber ignores contextual strings, so a
    /// dictionary term cannot be biased in ahead of time.
    func testVocabularyRepairsAMisheardTerm() async throws {
        let audio = try speak("Deploy it to the Kubernetes cluster.")
        let service = self.service(vocabulary: { ["Kubernetes"] })

        let result = try await service.transcribe(
            audioURL: audio, durationSeconds: 3, context: DictationContext())

        XCTAssertTrue(
            result.cleanedTranscript.contains("Kubernetes"),
            "vocabulary pass did not repair \"\(result.rawTranscript)\"")
    }

    /// With `.fastResults` this amount came back as "5.000". The only "25" in
    /// the reference is the amount, "25 mil reais".
    func testPortugueseBatchKeepsTheMoneyAmount() async throws {
        try await requireSpeechAssets("pt-BR")
        let fixture = try SayFixture("pt-BR")
        let service = FileTranscriber(
            engine: AppleSpeechEngine(), locale: Locale(identifier: "pt-BR"),
            replacementRules: { [] }, vocabulary: { [] })

        let result = try await service.transcribe(
            audioURL: fixture.audio, durationSeconds: 17, context: DictationContext())

        XCTAssertTrue(result.rawTranscript.contains("25"), "the amount lost its 25: \"\(result.rawTranscript)\"")
    }

}
