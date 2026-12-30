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

/// Reviewing an enhanced note's decisions and action items, through a saved meeting folder,
/// the `HistoryStore` index rebuilt from it, and `MeetingNotes` against a local fake provider.
@MainActor
final class MeetingReviewTests: XCTestCase {
    /// The meeting `legacy-enhanced-ptbr.json` belongs to.
    private static let meetingID = UUID(uuidString: "3F2A9C1E-7B4D-4E8A-9F61-0C5D2B7E8A14")!
    private var root: URL!
    private var store: HistoryStore!
    private var folder: URL!
    /// A closed local port until a test starts a fake server, so no path can reach a real provider.
    private var serverURL = URL(string: "http://127.0.0.1:9")!

    /// Blocks: 0 title, 1 summary, 2 and 3 decisions, 4 and 5 action items, 6 open question.
    private static let reply = #"""
    {"title":"Standup","summary":["Billing is blocked."],
     "decisions":["Hold the 2.4 date.","Ship after staging is clean."],
     "actionItems":[{"text":"Send the webhook secret","owner":"Bruno"},{"text":"Rotate the staging keys","owner":null}],
     "openQuestions":["When does 2.4 ship?"]}
    """#

    private static let typedNotes = "- billing: blocked on the secret?\n  - ask Bruno\n\nTODO: \"rotate staging keys\" before 5 pm"

    private static let legacyTypedNotes = "- orçamento: 40 mil?\n  - gráfica até sexta"

    /// `legacy-enhanced-ptbr.json`, a note saved before review existed, as it decodes now.
    private static let legacyBlocks = [
        NoteBlock(section: .title, text: "Planejamento do quarto trimestre", author: .ai),
        NoteBlock(section: .summary, text: "O marketing propôs um orçamento de R$ 40 mil para a campanha de fim de ano.", author: .ai),
        NoteBlock(section: .summary, text: "O lançamento ainda pode ficar em novembro ou dezembro.", author: .ai),
        NoteBlock(section: .decisions, text: "Orçamento de R$ 40 mil aprovado para a campanha de fim de ano.", author: .ai),
        NoteBlock(section: .actionItems, text: "Joao: Fechar o contrato com a gráfica até sexta-feira.", author: .ai),
        NoteBlock(section: .actionItems, text: "Revisar o cronograma e enviar para todos na quarta-feira.", author: .user),
        NoteBlock(
            section: .openQuestions, text: "O lançamento fica em novembro ou dezembro? Depende da resposta do fornecedor de vídeo.",
            author: .ai),
    ]

    private var meetingsRoot: URL { root.appendingPathComponent("meetings", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingReview-\(UUID().uuidString)", isDirectory: true)
        folder = meetingsRoot.appendingPathComponent(Self.meetingID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var meta = MeetingMeta(
            id: Self.meetingID, startedAt: Date(timeIntervalSince1970: 1_792_000_000), title: "Standup", locale: "en-US",
            keepAudio: false)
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

    private func notes(provider: Provider? = .openAI) -> MeetingNotes {
        MeetingNotes(
            meetingID: Self.meetingID, folder: folder, store: store, provider: { provider },
            makeClient: { [unowned self] in try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: serverURL) },
            now: { Date(timeIntervalSince1970: 1_792_000_000) })
    }

    /// The request the workspace builds from the stored meeting.
    private func request() throws -> MeetingNotes.Request {
        let id = Self.meetingID.uuidString
        return MeetingNotes.Request(meeting: try XCTUnwrap(store.meetingRecord(id: id)), segments: try store.segmentRecords(of: id))
    }

    /// The meeting's notes after one enhancement that returned `reply`.
    private func enhancedNotes(_ reply: String = MeetingReviewTests.reply, typedNotes: String = "") async throws -> MeetingNotes {
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: ProviderContractTests.chatEnvelope(reply)))
        defer { server.stop() }
        serverURL = server.url
        let notes = notes()
        if !typedNotes.isEmpty { notes.setTypedNotes(typedNotes) }
        await notes.enhance(try request())
        _ = try XCTUnwrap(notes.enhanced)
        return notes
    }

    /// The index row, then the folder's enhanced.json.
    private var stored: [EnhancedNoteRecord?] {
        get throws {
            [try store.enhancedNoteRecord(meetingID: Self.meetingID.uuidString),
             EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: folder))]
        }
    }

    /// The meetings whose enhanced note matches `query`, through the search the library runs.
    private func enhancedNoteHits(_ query: String, in store: HistoryStore? = nil) -> [String] {
        (store ?? self.store).search(query).filter { $0.source == .enhancedNote }.map(\.id)
    }

    /// One item's review in the index row and in enhanced.json, and the enhanced-note hits for a word of it.
    private struct Item: Equatable {
        var review: [NoteBlock.Review?]
        var hits: [String]
    }

    private func item(_ index: Int, matching query: String) throws -> Item {
        Item(review: try stored.map { $0?.blocks[index].review }, hits: enhancedNoteHits(query))
    }

    /// The index row, enhanced.json and the shown note; the meetings search finds; whether a save error shows.
    private struct Observed: Equatable {
        var notes: [EnhancedNoteRecord?]
        var hits: [String]
        var saveFailed: Bool
    }

    // MARK: Review state

    func testGeneratedDecisionsAndActionsStartNeedingReview() async throws {
        let notes = try await enhancedNotes()

        XCTAssertEqual(notes.enhanced?.blocks.map(\.review), [nil, nil, .needsReview, .needsReview, .needsReview, .needsReview, nil])
    }

    func testItemsNeedingReviewCountsOnlyPendingDecisionsAndActions() async throws {
        let notes = try await enhancedNotes()

        notes.accept(blockAt: 2)

        XCTAssertEqual(notes.enhanced?.itemsNeedingReview, 3)
    }

    // MARK: Older notes

    /// A note saved before review existed opens without being rewritten: every decision and action needs review.
    func testLegacyEnhancedNoteOpensWithItsItemsNeedingReviewAndUnchanged() throws {
        let fixture = try Data(contentsOf: NotesTests.fixtures.appendingPathComponent("legacy-enhanced-ptbr.json"))
        try fixture.write(to: FileLayout.enhancedNote(in: folder))
        try Data(Self.legacyTypedNotes.utf8).write(to: FileLayout.typedNotes(in: folder))

        let notes = notes()

        XCTAssertEqual(notes.enhanced?.blocks.map(\.review), [nil, nil, nil, .needsReview, .needsReview, .needsReview, nil])
        XCTAssertEqual(notes.enhanced?.blocks, Self.legacyBlocks)
        XCTAssertEqual(
            [notes.typedNotes, try String(contentsOf: FileLayout.enhancedNote(in: folder), encoding: .utf8)],
            [Self.legacyTypedNotes, String(decoding: fixture, as: UTF8.self)])
    }

    /// An index row written before review existed still decodes.
    func testLegacyIndexRowDecodesWithItsItemsNeedingReview() throws {
        let fixture = try Data(contentsOf: NotesTests.fixtures.appendingPathComponent("legacy-enhanced-ptbr.json"))
        let legacy = try XCTUnwrap(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        let blocks = try JSONSerialization.data(withJSONObject: try XCTUnwrap(legacy["blocks"]))
        try store.queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO enhanced_note
                    (meetingId, promptTemplateVersion, providerID, model, createdAt, coveredUntil, blocks, plainText)
                    VALUES (?, '1', 'openAI', 'gpt-5-mini', ?, 412.5, ?, ?)
                    """,
                arguments: [Self.meetingID.uuidString, Date(), String(decoding: blocks, as: UTF8.self), legacy["plainText"] as? String])
        }

        let row = try store.enhancedNoteRecord(meetingID: Self.meetingID.uuidString)

        XCTAssertEqual(row?.blocks.map(\.review), [nil, nil, nil, .needsReview, .needsReview, .needsReview, nil])
        XCTAssertEqual(row?.blocks, Self.legacyBlocks)
    }

    // MARK: Accept

    func testAcceptWritesTheFolderAndTheIndex() async throws {
        let notes = try await enhancedNotes()

        notes.accept(blockAt: 2)

        XCTAssertEqual(notes.enhanced?.blocks[2].review, .accepted)
        XCTAssertEqual(try stored, [notes.enhanced, notes.enhanced])
    }

    func testAcceptanceSurvivesReopen() async throws {
        let notes = try await enhancedNotes()
        notes.accept(blockAt: 2)
        notes.accept(blockAt: 5)

        let reopened = self.notes()

        XCTAssertEqual(reopened.enhanced?.blocks.map(\.review), [nil, nil, .accepted, .needsReview, .needsReview, .accepted, nil])
    }

    func testAcceptanceSurvivesQuarantineAndRebuild() async throws {
        try await enhancedNotes().accept(blockAt: 4)
        let corrupt = root.appendingPathComponent("rebuilt.sqlite")
        try Data("not a database".utf8).write(to: corrupt)

        let rebuilt = try await rebuiltIndex(at: corrupt)

        XCTAssertEqual(
            try rebuilt.enhancedNoteRecord(meetingID: Self.meetingID.uuidString)?.blocks.map(\.review),
            [nil, nil, .needsReview, .needsReview, .accepted, .needsReview, nil])
    }

    /// The folder is the source of truth, so an acceptance it did not take is not shown or indexed.
    func testFailedFolderWriteKeepsTheItemNeedingReviewAndShowsAnError() async throws {
        let notes = try await enhancedNotes()
        let before = try stored
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        notes.accept(blockAt: 2)

        XCTAssertEqual(try stored + [notes.enhanced], before + [before[0]])
        XCTAssertNotNil(notes.storageError)
    }

    // MARK: Edit

    func testEditingAnAcceptedItemMakesItUserTextNeedingReview() async throws {
        let notes = try await enhancedNotes()
        notes.accept(blockAt: 2)

        notes.edit(blockAt: 2, to: "Hold the 2.4 date until Friday.")

        let edited = try stored.map { $0?.blocks[2] }
        XCTAssertEqual(edited.map { $0?.review }, [.needsReview, .needsReview])
        XCTAssertEqual(edited, Array(repeating: NoteBlock(section: .decisions, text: "Hold the 2.4 date until Friday.", author: .user), count: 2))
    }

    /// A text field can hand back the text it already has; that is not an edit.
    func testUnchangedTextKeepsTheAcceptance() async throws {
        let notes = try await enhancedNotes()
        notes.accept(blockAt: 2)
        let accepted = try stored

        notes.edit(blockAt: 2, to: "Hold the 2.4 date.")

        XCTAssertEqual(try stored, accepted)
    }

    // MARK: Dismiss and restore

    func testDismissWritesTheFolderAndTheIndex() async throws {
        let notes = try await enhancedNotes()

        notes.dismiss(blockAt: 4)

        XCTAssertEqual(notes.enhanced?.blocks[4].review, .dismissed)
        XCTAssertEqual(try stored, [notes.enhanced, notes.enhanced])
    }

    func testDismissedItemsLeaveTheReviewCount() async throws {
        let notes = try await enhancedNotes()

        notes.dismiss(blockAt: 2)

        XCTAssertEqual(notes.enhanced?.itemsNeedingReview, 3)
    }

    /// Search must not revive a rejected claim, and the rest of the note stays findable.
    func testDismissedTextLeavesSearchAndTheRestStays() async throws {
        let notes = try await enhancedNotes()
        let id = Self.meetingID.uuidString

        notes.dismiss(blockAt: 4)

        XCTAssertEqual(
            [try item(4, matching: "webhook"), try item(5, matching: "rotate")],
            [Item(review: [.dismissed, .dismissed], hits: []), Item(review: [.needsReview, .needsReview], hits: [id])])
    }

    func testRestoreReturnsTheItemToReviewAndToSearch() async throws {
        let notes = try await enhancedNotes()
        notes.dismiss(blockAt: 4)
        let dismissed = try item(4, matching: "webhook")

        notes.restore(blockAt: 4)

        XCTAssertEqual(
            [dismissed, try item(4, matching: "webhook")],
            [Item(review: [.dismissed, .dismissed], hits: []), Item(review: [.needsReview, .needsReview], hits: [Self.meetingID.uuidString])])
    }

    /// The saved-meeting path end to end: after a restart, and after a quarantine and rebuild from the folder,
    /// the review choices, Copy note and search all still leave the dismissed item out.
    func testDismissalSurvivesRestartAndRebuildWithoutReturningToSearch() async throws {
        let notes = try await enhancedNotes(typedNotes: Self.typedNotes)
        notes.accept(blockAt: 2)
        notes.dismiss(blockAt: 4)
        let corrupt = root.appendingPathComponent("rebuilt.sqlite")
        try Data("not a database".utf8).write(to: corrupt)
        let id = Self.meetingID.uuidString

        let restarted = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))
        let rebuilt = try await rebuiltIndex(at: corrupt)
        let reopened = self.notes()

        XCTAssertEqual(
            try [restarted, rebuilt].map { index in
                Item(
                    review: try XCTUnwrap(index.enhancedNoteRecord(meetingID: id)).blocks.map(\.review),
                    hits: ["webhook", "hold"].flatMap { enhancedNoteHits($0, in: index) })
            },
            Array(repeating: Item(review: [nil, nil, .accepted, .needsReview, .dismissed, .needsReview, nil], hits: [id]), count: 2))
        XCTAssertEqual(reopened.copyText, """
            # Standup

            ## Summary
            - Billing is blocked.

            ## Decisions
            - Hold the 2.4 date.

            ## Open questions
            - When does 2.4 ship?

            ## Your notes
            \(Self.typedNotes)
            """)
    }

    /// A note saved before review existed can be reviewed the same way; search ignores accents, as before.
    func testDismissingALegacyPtBRItemTakesItOutOfSearch() async throws {
        let fixture = try Data(contentsOf: NotesTests.fixtures.appendingPathComponent("legacy-enhanced-ptbr.json"))
        try fixture.write(to: FileLayout.enhancedNote(in: folder))
        store = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))
        let notes = notes()
        let before = enhancedNoteHits("aprovado")
        let id = Self.meetingID.uuidString

        notes.dismiss(blockAt: 3)

        XCTAssertEqual([before, enhancedNoteHits("aprovado"), enhancedNoteHits("grafica")], [[id], [], [id]])
    }

    /// The folder is the source of truth: a dismissal it refused is not shown, and the item stays searchable.
    func testFailedDismissKeepsTheItemShownAndSearchable() async throws {
        let notes = try await enhancedNotes()
        let before = try stored
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        notes.dismiss(blockAt: 4)

        XCTAssertEqual(
            Observed(notes: try stored + [notes.enhanced], hits: enhancedNoteHits("webhook"), saveFailed: notes.storageError != nil),
            Observed(notes: before + [before[0]], hits: [Self.meetingID.uuidString], saveFailed: true))
    }

    func testFailedRestoreKeepsTheItemDismissedAndOutOfSearch() async throws {
        let notes = try await enhancedNotes()
        notes.dismiss(blockAt: 4)
        let before = try stored
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        notes.restore(blockAt: 4)

        XCTAssertEqual(
            Observed(notes: try stored + [notes.enhanced], hits: enhancedNoteHits("webhook"), saveFailed: notes.storageError != nil),
            Observed(notes: before + [before[0]], hits: [], saveFailed: true))
    }

    /// Delete meeting takes the review choices and every search entry with it, and a relaunch brings none back.
    func testDeletingTheMeetingRemovesItsReviewStateAndSearchEntries() async throws {
        let notes = try await enhancedNotes()
        notes.accept(blockAt: 2)
        notes.dismiss(blockAt: 4)

        try store.deleteMeeting(id: Self.meetingID.uuidString)
        let relaunched = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))

        XCTAssertEqual(
            Observed(
                notes: try stored, hits: ["hold", "webhook", "rotate"].flatMap { relaunched.search($0).map(\.id) },
                saveFailed: notes.storageError != nil),
            Observed(notes: [nil, nil], hits: [], saveFailed: false))
    }

    // MARK: Copy note

    func testCopyNoteHasTitleSummaryAcceptedItemsAndExactTypedNotes() async throws {
        let notes = try await enhancedNotes(typedNotes: Self.typedNotes)
        notes.accept(blockAt: 3)

        XCTAssertEqual(notes.copyText, """
            # Standup

            ## Summary
            - Billing is blocked.

            ## Decisions
            - Ship after staging is clean.

            ## Open questions
            - When does 2.4 ship?

            ## Your notes
            \(Self.typedNotes)
            """)
    }

    /// Dismissal outranks an earlier acceptance.
    func testCopyNoteOmitsDismissedItems() async throws {
        let notes = try await enhancedNotes(typedNotes: Self.typedNotes)
        for index in [2, 3, 5] { notes.accept(blockAt: index) }

        notes.dismiss(blockAt: 3)
        notes.dismiss(blockAt: 4)

        XCTAssertEqual(notes.copyText, """
            # Standup

            ## Summary
            - Billing is blocked.

            ## Decisions
            - Hold the 2.4 date.

            ## Action items
            - Rotate the staging keys

            ## Open questions
            - When does 2.4 ship?

            ## Your notes
            \(Self.typedNotes)
            """)
    }

    func testCopyNoteWithNoProposedItemsHasTitleSummaryAndTypedNotes() async throws {
        let notes = try await enhancedNotes(
            #"{"title":"Standup","summary":["Billing is blocked."],"decisions":[],"actionItems":[],"openQuestions":[]}"#,
            typedNotes: Self.typedNotes)

        XCTAssertEqual(notes.copyText, "# Standup\n\n## Summary\n- Billing is blocked.\n\n## Your notes\n\(Self.typedNotes)")
    }

    func testCopyNoteWithoutAnEnhancedNoteIsTheTypedNotes() async throws {
        let notes = notes(provider: nil)
        notes.setTypedNotes(Self.typedNotes)

        await notes.enhance(try request())

        XCTAssertEqual(notes.copyText, Self.typedNotes)
    }
}
