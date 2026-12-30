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

import XCTest
@testable import OatmealCore

final class HistoryStoreTests: XCTestCase {
    private var root: URL!
    private var store: HistoryStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("recordings", isDirectory: true),
            withIntermediateDirectories: true
        )
        store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func makeSession(status: SessionMeta.Status, transcript: String?, onDisk: Bool) throws -> SessionMeta {
        var meta = SessionMeta(id: UUID(), startedAt: Date(), status: status)
        meta.rawTranscript = transcript
        let folder = root
            .appendingPathComponent("recordings", isDirectory: true)
            .appendingPathComponent(meta.id.uuidString, isDirectory: true)
        if onDisk {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            meta.write(to: folder)
        }
        store.upsert(meta: meta, folder: folder)
        return meta
    }

    private func record(
        _ status: SessionMeta.Status, transcript: String? = nil, errorCode: String? = nil, audio: Bool = false
    ) throws -> DictationRecord {
        var meta = SessionMeta(id: UUID(), startedAt: Date(), status: status)
        meta.rawTranscript = transcript
        meta.errorCode = errorCode
        let folder = root.appendingPathComponent("recordings/\(meta.id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        meta.write(to: folder)
        if audio {
            FileManager.default.createFile(atPath: FileLayout.audioCAF(in: folder).path, contents: Data())
        }
        store.upsert(meta: meta, folder: folder)
        return DictationRecord(meta: meta, folder: folder)
    }

    /// History's "Needs attention" shelf; every other row is the timeline.
    func testRowsWithNoWordsOrQueuedOrFailedNeedAttention() throws {
        let rows = try [
            record(.inserted, transcript: "hello"), record(.cancelled, transcript: "half a thought"),
            record(.recovered, transcript: "found it"), record(.cancelled), record(.queuedForRetry),
            record(.failed), record(.failed, transcript: "words, then a failure"),
        ]

        XCTAssertEqual(rows.map(\.needsAttention), [false, false, false, true, true, true, true])
    }

    func testAttentionTitlesSayWhatHappened() throws {
        let titles = try [
            record(.queuedForRetry, errorCode: "speech_model"), record(.queuedForRetry),
            record(.cancelled, audio: true), record(.cancelled),
            record(.failed, errorCode: "audio_purged"), record(.failed, errorCode: "tooNoisy"),
            record(.failed, errorCode: "bad_request"), record(.failed, errorCode: "model"),
            record(.failed, errorCode: "retry_unexpected"), record(.recorded),
            record(.failed, errorCode: "empty"), record(.failed, errorCode: "retry_emptyTranscript"),
        ].map(\.attentionTitle)

        XCTAssertEqual(titles, [
            "Waiting for the speech model to download", "Waiting for network",
            "Cancelled recording — audio kept", "Cancelled recording — audio deleted by your retention setting",
            "Audio was deleted by your retention setting", "Too noisy — no speech heard",
            "Couldn't process this one", "Model not available to your key — see Settings → Advanced",
            "Transcription failed", "Recovered recording",
            "No speech heard", "No speech heard",
        ])
    }

    func testRetryIsOfferedOnlyWithAudioOrATranscriptToRetryFrom() throws {
        let offers = try [record(.failed, audio: true), record(.failed, transcript: "words"), record(.failed)]
            .map(\.retryPlacement)

        XCTAssertEqual(offers, [.button, .button, nil])
    }

    /// The engine heard no words. Retry re-reads the same audio, so the row offers it only in its menu.
    func testANoSpeechRowOffersRetryOnlyInItsMenu() throws {
        let offers = try [
            record(.failed, errorCode: "empty", audio: true),
            record(.failed, errorCode: "retry_emptyTranscript", audio: true),
            record(.failed, errorCode: "tooNoisy", audio: true),
            record(.failed, errorCode: "network", audio: true),
        ].map(\.retryPlacement)

        XCTAssertEqual(offers, [.menuOnly, .menuOnly, .menuOnly, .button])
    }

    /// The shelf's Retry: a failed row with its audio transcribes, and leaves the shelf with its words.
    @MainActor
    func testRetryingAFailedRowRecoversItsWordsAndTakesItOffTheShelf() async throws {
        let failed = try record(.failed, errorCode: "retry_unexpected", audio: true)
        let queue = RetryQueue(store: store, transcription: DictationCoordinatorTests.RecordingTranscription())

        let outcome = await queue.retrySingle(failed)

        let row = try XCTUnwrap(store.records().first { $0.id == failed.id })
        XCTAssertEqual(
            [String(describing: outcome), row.status, row.displayText, String(row.needsAttention)],
            ["recovered", "recovered", "batch", "false"])
    }

    /// A Retry that hears no words again stores its own code, and the row still reads as no speech.
    @MainActor
    func testARetryThatHearsNoSpeechLeavesANoSpeechRow() async throws {
        let failed = try record(.failed, errorCode: "empty", audio: true)
        let transcription = DictationCoordinatorTests.RecordingTranscription()
        transcription.result = .failure(TranscriptionError.emptyTranscript)
        let queue = RetryQueue(store: store, transcription: transcription)

        _ = await queue.retrySingle(failed)

        let row = try XCTUnwrap(store.records().first { $0.id == failed.id })
        XCTAssertEqual([row.errorCode, row.attentionTitle], ["retry_emptyTranscript", "No speech heard"])
    }

    /// Rows whose folders vanished must be pruned even when the visibility
    /// filter hides them (silent / short-cancelled) — otherwise they linger as
    /// invisible ghosts forever and the DB stops mirroring the disk.
    func testReindexPrunesInvisibleOrphans() throws {
        let recordings = root.appendingPathComponent("recordings", isDirectory: true)
        _ = try makeSession(status: .silent, transcript: nil, onDisk: false)
        _ = try makeSession(status: .cancelled, transcript: nil, onDisk: false)
        let keptVisible = try makeSession(status: .inserted, transcript: "hello there", onDisk: true)
        let keptInvisible = try makeSession(status: .silent, transcript: nil, onDisk: true)

        store.reindex(recordingsRoot: recordings)

        let remaining = Set(store.allIDsForTesting())
        XCTAssertEqual(remaining, [keptVisible.id.uuidString, keptInvisible.id.uuidString])
    }

    func testReindexKeepsRowsWithFolders() throws {
        let recordings = root.appendingPathComponent("recordings", isDirectory: true)
        let kept = try makeSession(status: .inserted, transcript: "still here", onDisk: true)
        store.reindex(recordingsRoot: recordings)
        XCTAssertEqual(store.allIDsForTesting(), [kept.id.uuidString])
    }

    /// The v3 columns must survive the whole meta.json -> record -> SQLite ->
    /// read-back trip. A field named differently from its column fails HERE
    /// rather than silently reading back nil in History.
    func testProviderFieldsRoundTripThroughTheIndex() throws {
        var meta = try makeSession(status: .inserted, transcript: "hello there", onDisk: true)
        meta.providerID = "gemini"
        meta.meanConfidence = 0.82
        let folder = root
            .appendingPathComponent("recordings", isDirectory: true)
            .appendingPathComponent(meta.id.uuidString, isDirectory: true)
        store.upsert(meta: meta, folder: folder)

        let record = store.records().first { $0.id == meta.id.uuidString }

        XCTAssertEqual([record?.providerID, record?.meanConfidence.map { "\($0)" }],
                       ["gemini", "0.82"])
    }

    /// Reopening an existing database must migrate without losing rows. A
    /// migration registered under a name that already ran would re-run its
    /// ALTER TABLE and throw, which surfaces here as a quarantined empty index.
    func testExistingRowsSurviveReopen() throws {
        var meta = try makeSession(status: .inserted, transcript: "still here", onDisk: true)
        meta.providerID = "gemini"
        let folder = root
            .appendingPathComponent("recordings", isDirectory: true)
            .appendingPathComponent(meta.id.uuidString, isDirectory: true)
        store.upsert(meta: meta, folder: folder)
        store = nil

        let reopened = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))

        XCTAssertEqual(reopened.records().map(\.providerID), ["gemini"])
    }
}
