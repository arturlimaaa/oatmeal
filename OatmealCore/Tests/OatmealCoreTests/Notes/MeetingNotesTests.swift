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

/// A meeting's typed notes and its one enhancement, against a local fake provider (PRD 03).
@MainActor
final class MeetingNotesTests: XCTestCase {
    private var root: URL!
    private var store: HistoryStore!
    private let meetingID = UUID()
    private let createdAt = Date(timeIntervalSince1970: 1_792_000_000)
    /// A closed local port until a test starts a fake server, so no path can reach a real provider.
    private var serverURL = URL(string: "http://127.0.0.1:9")!

    private static let reply = #"""
    {"title":"Standup","summary":["Billing is blocked."],"decisions":["Hold the 2.4 date."],
     "actionItems":[{"text":"Send the webhook secret","owner":"Bruno"}],"openQuestions":["When does 2.4 ship?"]}
    """#
    private static let blocks = [
        NoteBlock(section: .title, text: "Standup", author: .ai),
        NoteBlock(section: .summary, text: "Billing is blocked.", author: .ai),
        NoteBlock(section: .decisions, text: "Hold the 2.4 date.", author: .ai),
        NoteBlock(section: .actionItems, text: "Bruno: Send the webhook secret", author: .ai),
        NoteBlock(section: .openQuestions, text: "When does 2.4 ship?", author: .ai),
    ]

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingNotes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let meta = MeetingMeta(id: meetingID, startedAt: createdAt, title: "Standup", locale: "en-US", keepAudio: false)
        try store.upsertMeeting(meta.record(folder: root))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func notes(provider: Provider? = .openAI) -> MeetingNotes {
        MeetingNotes(
            meetingID: meetingID, folder: root, store: store, provider: { provider },
            makeClient: { [unowned self] in try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: serverURL) },
            now: { [createdAt] in createdAt })
    }

    private func request() throws -> MeetingNotes.Request {
        let input = try NotesTests.input("en-standup")
        return MeetingNotes.Request(language: input.language, event: input.event, segments: input.segments, duration: 600)
    }

    private func serve(_ reply: FakeHTTPServer.Reply) throws -> FakeHTTPServer {
        let server = try FakeHTTPServer(reply: reply)
        serverURL = server.url
        return server
    }

    private var stored: [EnhancedNoteRecord?] {
        get throws {
            [try store.enhancedNoteRecord(meetingID: meetingID.uuidString), EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: root))]
        }
    }

    // MARK: Typed notes (R1)

    func testTypedNotesAutosaveToFileAndRow() throws {
        let notes = notes()

        notes.setTypedNotes("- launch date?")

        XCTAssertEqual(
            [try String(contentsOf: FileLayout.typedNotes(in: root), encoding: .utf8),
             try store.noteRecord(meetingID: meetingID.uuidString)?.body],
            ["- launch date?", "- launch date?"])
    }

    /// TextEditor can hand back the text it already shows, as when a source selects words in it. That is
    /// no edit, so notes.md keeps its file and the row keeps its time.
    func testUnchangedTypedNotesWriteNothing() throws {
        let clock = TestClock(createdAt)
        let notes = MeetingNotes(
            meetingID: meetingID, folder: root, store: store, provider: { nil }, makeClient: { _ in throw CancellationError() },
            now: { clock.now })
        notes.setTypedNotes("- launch date?")
        let file = { [root] in try FileManager.default.attributesOfItem(atPath: FileLayout.typedNotes(in: root!).path)[.systemFileNumber] as? Int }
        let written = try file()
        clock.now = createdAt.addingTimeInterval(60)

        notes.setTypedNotes("- launch date?")

        XCTAssertEqual(
            [try file() == written, try store.noteRecord(meetingID: meetingID.uuidString)?.updatedAt == createdAt],
            [true, true])
    }

    func testReopenedMeetingLoadsItsNotes() async throws {
        let server = try serve(.respond(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        defer { server.stop() }
        let first = notes()
        first.setTypedNotes("- billing")
        await first.enhance(try request())

        let reopened = notes()

        XCTAssertEqual([reopened.typedNotes, reopened.enhanced?.plainText], ["- billing", first.enhanced?.plainText])
    }

    // MARK: One call per stop (R2)

    func testStopSendsExactlyOneRequest() async throws {
        let server = try serve(.respond(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        defer { server.stop() }
        let notes = notes()

        await notes.enhance(try request())

        let expected = EnhancedNoteRecord(
            meetingId: meetingID.uuidString, promptTemplateVersion: "3", providerID: "openAI", model: "gpt-6.1-sol",
            createdAt: createdAt, inputTokens: 812, outputTokens: 164, coveredUntil: 600, blocks: Self.blocks)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(try stored, [expected, expected])
    }

    func testNoProviderWritesNoEnhancedNote() async throws {
        let notes = notes(provider: nil)

        await notes.enhance(try request())

        XCTAssertEqual(notes.status, .noProvider)
        XCTAssertEqual(try stored, [nil, nil])
    }

    /// With nothing said or typed, the schema's non-empty summary could only be invented.
    func testEmptyMeetingSendsNothing() async throws {
        let server = try serve(.respond(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        defer { server.stop() }
        let notes = notes()

        await notes.enhance(MeetingNotes.Request(language: "en-US", event: nil, segments: [], duration: 30))

        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(notes.status, .nothingToEnhance)
        XCTAssertEqual(try stored, [nil, nil])
    }

    /// The app adopts the model's title only from a note that was saved (owner decision 20).
    func testOnlyASuccessfulEnhancementReportsItsNote() async throws {
        let good = try serve(.respond(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        defer { good.stop() }
        let notes = notes()
        var reported: [String] = []
        notes.onEnhanced = { reported.append($0.blocks[0].text) }
        await notes.enhance(try request())
        let failing = try serve(.respond(status: 500, body: "{}"))
        defer { failing.stop() }

        await notes.enhanceAgain()

        XCTAssertEqual(reported, ["Standup"])
    }

    // MARK: Failure (R13)

    func testFailureKeepsTypedNotesAndThePreviousNote() async throws {
        let good = try serve(.respond(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        defer { good.stop() }
        let notes = notes()
        notes.setTypedNotes("- billing")
        await notes.enhance(try request())
        let before = try stored
        let failing = try serve(.respond(status: 500, body: "{}"))
        defer { failing.stop() }

        await notes.enhanceAgain()

        XCTAssertEqual(notes.status, .failed(EnhancementError.server(status: 500).localizedDescription))
        XCTAssertEqual(failing.requests.count, 1)
        XCTAssertEqual(try stored, before)
        XCTAssertEqual(try store.noteRecord(meetingID: meetingID.uuidString)?.body, "- billing")
    }

    // MARK: User and AI text (R15)

    func testEditFlipsAuthor() async throws {
        let server = try serve(.respond(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        defer { server.stop() }
        let notes = notes()
        await notes.enhance(try request())

        notes.edit(blockAt: 1, to: "Billing is unblocked.")

        let row = try store.enhancedNoteRecord(meetingID: meetingID.uuidString)
        XCTAssertEqual(row?.blocks[1], NoteBlock(section: .summary, text: "Billing is unblocked.", author: .user))
        XCTAssertEqual(try stored, [row, row])
        XCTAssertEqual(row?.plainText.contains("Billing is unblocked."), true)
    }

    func testReenhanceKeepsTypedNotesAndReplacesBlocks() async throws {
        let first = try serve(.respond(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        defer { first.stop() }
        let notes = notes()
        notes.setTypedNotes("- billing")
        await notes.enhance(try request())
        notes.edit(blockAt: 1, to: "My own summary line.")
        let second = try serve(.respond(status: 200, body: ProviderContractTests.chatEnvelope(
            Self.reply.replacingOccurrences(of: "Billing is blocked.", with: "Billing waits on a secret."))))
        defer { second.stop() }

        await notes.enhanceAgain(replacingReview: true)

        var blocks = Self.blocks
        blocks[1].text = "Billing waits on a secret."
        XCTAssertEqual(try store.enhancedNoteRecord(meetingID: meetingID.uuidString)?.blocks, blocks)
        XCTAssertEqual(
            [notes.typedNotes, try String(contentsOf: FileLayout.typedNotes(in: root), encoding: .utf8)],
            ["- billing", "- billing"])
    }
}
