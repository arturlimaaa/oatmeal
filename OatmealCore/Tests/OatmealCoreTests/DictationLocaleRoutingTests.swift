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
import XCTest
@testable import OatmealCore

/// A dictation's language must reach every decode of its recording: the batch
/// fallback, the retry queue and crash recovery.
@MainActor
final class DictationLocaleRoutingTests: XCTestCase {
    private typealias FakeEngine = DictationCoordinatorTests.FakeEngine
    private typealias RecordingTranscription = DictationCoordinatorTests.RecordingTranscription
    private var root: URL!
    private var store: HistoryStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DictationLocaleRoutingTests-\(UUID().uuidString)", isDirectory: true)
        FileLayout.overrideRoot = root
        try FileManager.default.createDirectory(at: FileLayout.recordingsRoot, withIntermediateDirectories: true)
        store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
    }

    override func tearDownWithError() throws {
        FileLayout.overrideRoot = nil
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func recording(_ status: SessionMeta.Status, locale: String?) throws -> URL {
        var meta = SessionMeta(id: UUID(), startedAt: Date(), status: status)
        meta.locale = locale
        meta.audioDurationSeconds = 2
        let folder = FileLayout.recordingsRoot.appendingPathComponent(meta.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        meta.write(to: folder)
        FileManager.default.createFile(atPath: FileLayout.audioCAF(in: folder).path, contents: Data())
        store.upsert(meta: meta, folder: folder)
        return folder
    }

    func testFileTranscriberDecodesInTheDictationsLanguage() async throws {
        let engine = FakeEngine()
        engine.text.finalsAtFinish = [Segment(start: 0, end: 1, text: " Bom dia", isFinal: true, confidence: nil, engineID: .appleSpeech)]
        let transcriber = FileTranscriber(
            engine: engine, locale: Locale(identifier: "en-US"), replacementRules: { [] }, vocabulary: { [] })

        _ = try await transcriber.transcribe(
            audioURL: try SayFixture("pt-BR").audio, durationSeconds: 17,
            context: DictationContext(locale: Locale(identifier: "pt-BR")))

        XCTAssertEqual(engine.startedLocales, ["pt-BR"])
    }

    func testMissingModelAsksTheInstallerForTheDictationsLanguage() async throws {
        let engine = FakeEngine()
        engine.startError = TranscriptionError.speechModelNotInstalled
        let asked = Recorder()
        let transcriber = FileTranscriber(
            engine: engine, locale: Locale(identifier: "en-US"), install: { asked.append($0.identifier) })

        _ = try? await transcriber.transcribe(
            audioURL: try SayFixture("pt-BR").audio, durationSeconds: 17,
            context: DictationContext(locale: Locale(identifier: "pt-BR")))

        XCTAssertEqual(asked.values, ["pt-BR"])
    }

    func testRetryDecodesInTheDictationsLanguage() async throws {
        _ = try recording(.queuedForRetry, locale: "pt-BR")
        let transcription = RecordingTranscription()

        await RetryQueue(store: store, transcription: transcription).drain()

        XCTAssertEqual(transcription.contexts.map(\.locale?.identifier), ["pt-BR"])
    }

    /// PRD 01 R13: the install's completion drains the queue, so a drain that
    /// runs first must leave the row queued, not failed.
    func testRetryKeepsTheRowQueuedWhileItsModelInstalls() async throws {
        let folder = try recording(.queuedForRetry, locale: "pt-BR")
        let transcription = RecordingTranscription()
        transcription.result = .failure(TranscriptionError.speechModelNotInstalled)

        await RetryQueue(store: store, transcription: transcription).drain()

        XCTAssertEqual(SessionMeta.read(from: folder)?.status, .queuedForRetry)
    }

    /// A manual Retry during the download must say why nothing happened, not stay silent.
    func testManualRetryWhileTheModelInstallsSaysSo() async throws {
        let folder = try recording(.queuedForRetry, locale: "pt-BR")
        let transcription = RecordingTranscription()
        transcription.result = .failure(TranscriptionError.speechModelNotInstalled)
        let record = DictationRecord(meta: try XCTUnwrap(SessionMeta.read(from: folder)), folder: folder)

        let outcome = await RetryQueue(store: store, transcription: transcription).retrySingle(record)

        XCTAssertEqual(outcome, .speechModelDownloading)
    }

    func testRecoveryDecodesInTheDictationsLanguage() async throws {
        _ = try recording(.recorded, locale: "pt-BR")
        let transcription = RecordingTranscription()

        await RecoveryScanner(store: store, transcription: transcription).scanAndRecover()

        XCTAssertEqual(transcription.contexts.map(\.locale?.identifier), ["pt-BR"])
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        var values: [String] { lock.withLock { stored } }
        func append(_ value: String) { lock.withLock { stored.append(value) } }
    }
}
