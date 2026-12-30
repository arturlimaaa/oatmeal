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

/// Re-enhancing a reviewed note, through a saved meeting folder, the `HistoryStore` index rebuilt
/// from it, and `MeetingNotes` against a sequence of local fake provider replies.
@MainActor
final class MeetingReenhanceTests: XCTestCase {
    private let meetingID = UUID()
    private var root: URL!
    private var folder: URL!
    private var store: HistoryStore!
    /// A closed local port until a test starts a fake server, so no path can reach a real provider.
    private var serverURL = URL(string: "http://127.0.0.1:9")!

    private var meetingsRoot: URL { root.appendingPathComponent("meetings", isDirectory: true) }

    /// Blocks: title, three summary lines, two cited decisions (4, 5), three cited action items (6, 7, 8), one open question.
    private static var cited: String {
        get throws {
            try String(contentsOf: NotesTests.fixtures.appendingPathComponent("responses/valid/en-standup-cited.json"), encoding: .utf8)
        }
    }

    private static let replacement = #"""
        {"title":"Standup, take two","summary":["Billing waits on a secret."],"openQuestions":[],
         "decisions":[{"text":"Hold the 2.4 date.","sources":[8]}],"actionItems":[]}
        """#

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingReenhance-\(UUID().uuidString)", isDirectory: true)
        folder = meetingsRoot.appendingPathComponent(meetingID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var meta = MeetingMeta(
            id: meetingID, startedAt: Date(timeIntervalSince1970: 1_792_000_000), title: "Standup", locale: "en-US", keepAudio: false)
        meta.record(.done)
        let saved = MeetingFolder(url: folder)
        try saved.writeMeta(meta)
        for segment in try NotesTests.input("en-standup").segments {
            try saved.append(MeetingSegment(
                channel: segment.channel, start: segment.startSeconds, end: segment.endSeconds, text: segment.text,
                engineID: .appleSpeech, confidence: nil))
        }
        store = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))
    }

    override func tearDown() async throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: root)
    }

    /// The index as launch builds it from the meeting folders.
    private func rebuiltIndex(at url: URL) async throws -> HistoryStore {
        let store = try HistoryStore(databaseURL: url)
        await MeetingCoordinator(
            store: store, engine: ScriptedEngine(), locale: { Locale(identifier: "en-US") },
            microphone: { TestAudioSource() }, systemAudio: nil, meetingsRoot: meetingsRoot, keepAudio: { false }
        ).recoverInterruptedMeetings()
        return store
    }

    private func notes() -> MeetingNotes {
        MeetingNotes(
            meetingID: meetingID, folder: folder, store: store, provider: { .openAI },
            makeClient: { [unowned self] in try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: serverURL) },
            now: { Date(timeIntervalSince1970: 1_792_000_000) })
    }

    /// The next fake provider reply; the notes' client reads `serverURL` at each call.
    private func serve(_ reply: FakeHTTPServer.Reply) throws -> FakeHTTPServer {
        let server = try FakeHTTPServer(reply: reply)
        serverURL = server.url
        return server
    }

    private static func ok(_ reply: String) -> FakeHTTPServer.Reply {
        .respond(status: 200, body: ProviderContractTests.chatEnvelope(reply))
    }

    /// The meeting freshly enhanced with the cited fixture, as the workspace requests it from the stored rows.
    /// Any earlier note is removed first, so no review work carries over from a previous call.
    private func enhancedNotes(typedNotes: String = "- billing secret?") async throws -> MeetingNotes {
        try? FileManager.default.removeItem(at: FileLayout.enhancedNote(in: folder))
        let server = try serve(Self.ok(Self.cited))
        defer { server.stop() }
        let id = meetingID.uuidString
        let notes = notes()
        notes.setTypedNotes(typedNotes)
        await notes.enhance(MeetingNotes.Request(
            meeting: try XCTUnwrap(store.meetingRecord(id: id)), segments: try store.segmentRecords(of: id)))
        _ = try XCTUnwrap(server.requests.count == 1 ? notes.enhanced : nil, "a fresh enhancement")
        return notes
    }

    /// Edited, accepted and dismissed items, the review work Re-enhance would replace.
    private func reviewedNotes() async throws -> MeetingNotes {
        let notes = try await enhancedNotes()
        notes.accept(blockAt: 4)
        notes.dismiss(blockAt: 6)
        notes.edit(blockAt: 7, to: "Bruno covers support on Friday.")
        return notes
    }

    /// What the user would lose: the note in memory, its index row, its folder file, the copied text and the typed notes.
    private struct Snapshot: Equatable {
        var note: EnhancedNoteRecord?
        var row: EnhancedNoteRecord?
        var file: EnhancedNoteRecord?
        var copy: String
        var typedNotes: String
    }

    private func snapshot(_ notes: MeetingNotes) throws -> Snapshot {
        Snapshot(
            note: notes.enhanced, row: try store.enhancedNoteRecord(meetingID: meetingID.uuidString),
            file: EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: folder)), copy: notes.copyText,
            typedNotes: try String(contentsOf: FileLayout.typedNotes(in: folder), encoding: .utf8))
    }

    // MARK: Confirmation

    /// Asks before replacing user text (PRD 03 R15), acceptances or dismissals.
    func testEditsAcceptancesAndDismissalsAreReviewWork() async throws {
        let reviews: [@MainActor (MeetingNotes) -> Void] = [
            { _ in }, { $0.edit(blockAt: 1, to: "Mine.") }, { $0.edit(blockAt: 5, to: "Mine.") }, { $0.accept(blockAt: 5) },
            { $0.dismiss(blockAt: 5) },
        ]
        var work: [Bool] = []
        for review in reviews {
            let notes = try await enhancedNotes()
            review(notes)
            work.append(notes.hasReviewWork)
        }

        XCTAssertEqual(work, [false, true, true, true, true])
    }

    /// Cancel is a Re-enhance that was never confirmed: it sends nothing and the note stays as it was,
    /// for an acceptance alone and for a dismissal alone, with no user-written text in either note.
    func testUnconfirmedReenhanceSendsNothingAndKeepsTheReviewedNote() async throws {
        let reviews: [@MainActor (MeetingNotes) -> Void] = [{ $0.accept(blockAt: 4) }, { $0.dismiss(blockAt: 6) }]
        var requests: [Int] = []
        var unchanged: [Bool] = []

        for review in reviews {
            let notes = try await enhancedNotes()
            review(notes)
            let before = try snapshot(notes)
            let server = try serve(Self.ok(Self.replacement))
            await notes.enhanceAgain()
            server.stop()
            requests.append(server.requests.count)
            unchanged.append(try snapshot(notes) == before)
        }

        XCTAssertEqual(requests, [0, 0])
        XCTAssertEqual(unchanged, [true, true])
    }

    func testConfirmedReenhanceSendsOneRequestAndReplacesItemsWithNeedsReview() async throws {
        let notes = try await reviewedNotes()
        let server = try serve(Self.ok(Self.replacement))
        defer { server.stop() }

        await notes.enhanceAgain(replacingReview: true)

        let line8 = try store.segmentRecords(of: meetingID.uuidString)[7]
        let expected = [
            NoteBlock(section: .title, text: "Standup, take two", author: .ai),
            NoteBlock(section: .summary, text: "Billing waits on a secret.", author: .ai),
            NoteBlock(section: .decisions, text: "Hold the 2.4 date.", author: .ai, source: .transcript(
                channel: line8.channel, startSeconds: line8.startSeconds, endSeconds: line8.endSeconds, text: line8.text)),
        ]
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(try snapshot(notes).file?.blocks, expected)
        XCTAssertEqual([notes.typedNotes, try snapshot(notes).typedNotes], ["- billing secret?", "- billing secret?"])
    }

    /// The existing Retry path: a note with nothing reviewed or edited re-enhances without asking.
    func testNoteWithoutReviewWorkReenhancesWithoutConfirmation() async throws {
        let notes = try await enhancedNotes()
        let server = try serve(Self.ok(Self.replacement))
        defer { server.stop() }

        await notes.enhanceAgain()

        XCTAssertEqual([server.requests.count, notes.enhanced?.blocks.count], [1, 3])
    }

    func testRetryAfterAFailedFirstEnhancementNeedsNoConfirmation() async throws {
        let id = meetingID.uuidString
        let notes = notes()
        let failing = try serve(.respond(status: 500, body: "{}"))
        await notes.enhance(MeetingNotes.Request(
            meeting: try XCTUnwrap(store.meetingRecord(id: id)), segments: try store.segmentRecords(of: id)))
        failing.stop()
        let server = try serve(Self.ok(Self.replacement))
        defer { server.stop() }

        await notes.enhanceAgain()

        XCTAssertEqual([server.requests.count, notes.enhanced?.blocks.count], [1, 3])
    }

    // MARK: Failure keeps the review work

    func testProviderErrorKeepsTextCitationsReviewChoicesAndCopy() async throws {
        let notes = try await reviewedNotes()
        let before = try snapshot(notes)
        let server = try serve(.respond(status: 500, body: "{}"))
        defer { server.stop() }

        await notes.enhanceAgain(replacingReview: true)

        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(try snapshot(notes), before)
    }

    func testInvalidOutputKeepsTextCitationsReviewChoicesAndCopy() async throws {
        let notes = try await reviewedNotes()
        let before = try snapshot(notes)
        let server = try serve(Self.ok(#"{"title":"t","summary":[],"decisions":[],"actionItems":[],"openQuestions":[]}"#))
        defer { server.stop() }

        await notes.enhanceAgain(replacingReview: true)

        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(try snapshot(notes), before)
    }

    // MARK: Storage

    /// A save error is about the last save, so the next save that reaches the folder and the index clears it.
    func testStorageErrorClearsAfterTheNextSuccessfulSave() async throws {
        let notes = try await enhancedNotes()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        notes.accept(blockAt: 4)
        let failed = notes.storageError
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        notes.accept(blockAt: 4)

        XCTAssertEqual([failed == nil, notes.storageError == nil, notes.enhanced?.blocks[4].review == .accepted], [false, true, true])
    }

    /// notes.md and enhanced.json fail apart, so saving one must not clear the other's error: a stale
    /// notes.md behind a cleared message would lose the typed text at quit without a word.
    func testTypedNotesErrorSurvivesASuccessfulNoteSave() async throws {
        let notes = try await enhancedNotes()
        let typed = FileLayout.typedNotes(in: folder)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: typed.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: typed.path) }
        notes.setTypedNotes("- billing secret? ask Bruno")
        let typedError = notes.storageError

        notes.accept(blockAt: 4)

        XCTAssertEqual(
            [typedError != nil, notes.storageError == typedError, notes.enhanced?.blocks[4].review == .accepted],
            [true, true, true])
    }

    /// enhanced.json is the source of truth, but its plainText is derived: a hand-edited file whose
    /// plainText still holds a dismissed item must not make that item searchable after a rebuild.
    func testSearchFollowsTheBlocksOfAHandEditedNote() async throws {
        try Data(#"""
            {"blocks":[{"author":"ai","section":"title","text":"Standup"},
                       {"author":"ai","section":"decisions","text":"Announce the zeppelin launch.","review":"dismissed"},
                       {"author":"ai","section":"decisions","text":"Hold the 2.4 date.","review":"accepted"}],
             "coveredUntil":71.8,"createdAt":"2026-10-20T14:05:00Z","meetingId":"\#(meetingID.uuidString)","model":"m",
             "plainText":"Standup\nAnnounce the zeppelin launch.\nHold the 2.4 date.","promptTemplateVersion":"2","providerID":"openAI"}
            """#.utf8).write(to: FileLayout.enhancedNote(in: folder))

        let rebuilt = try await rebuiltIndex(at: root.appendingPathComponent("rebuilt.sqlite"))

        XCTAssertEqual(
            [rebuilt.search("zeppelin").filter { $0.source == .enhancedNote }.count,
             rebuilt.search("hold").filter { $0.source == .enhancedNote }.count],
            [0, 1])
    }
}
