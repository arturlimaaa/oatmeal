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

import os
import XCTest
@testable import OatmealCore

/// The workspace's "Review N items" prompt and the library's Unreviewed filter, through saved meeting
/// folders, the `HistoryStore` index rebuilt from them, and `MeetingNotes` against a local fake provider.
@MainActor
final class ReviewPromptTests: XCTestCase {
    /// Oldest first, an hour apart.
    private static let ids = (0..<5).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }
    private var root: URL!
    private var store: HistoryStore!
    /// A closed local port until a test starts a fake server, so no path can reach a real provider.
    private var serverURL = URL(string: "http://127.0.0.1:9")!

    /// Blocks: 0 title, 1 summary, 2 decision, 3 action item, 4 open question.
    private static let reply = #"""
    {"title":"Standup","summary":["Billing is blocked."],"decisions":["Hold the 2.4 date."],
     "actionItems":[{"text":"Send the webhook secret","owner":"Bruno"}],"openQuestions":["When does 2.4 ship?"]}
    """#

    private static let noItems =
        #"{"title":"Standup","summary":["Billing is blocked."],"decisions":[],"actionItems":[],"openQuestions":["When does 2.4 ship?"]}"#

    private var meetingsRoot: URL { root.appendingPathComponent("meetings", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPrompt-\(UUID().uuidString)", isDirectory: true)
        let segments = try NotesTests.input("en-standup").segments
        for (offset, id) in Self.ids.enumerated() {
            let folder = MeetingFolder(url: folder(of: id))
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
            var meta = MeetingMeta(
                id: id, startedAt: Date(timeIntervalSince1970: 1_792_000_000 + Double(offset) * 3600), title: "Standup",
                locale: "en-US", keepAudio: false)
            meta.record(.done)
            try folder.writeMeta(meta)
            for segment in segments {
                try folder.append(MeetingSegment(
                    channel: segment.channel, start: segment.startSeconds, end: segment.endSeconds, text: segment.text,
                    engineID: .appleSpeech, confidence: nil))
            }
        }
        store = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func folder(of id: UUID) -> URL {
        meetingsRoot.appendingPathComponent(id.uuidString, isDirectory: true)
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

    private func notes(_ id: UUID, provider: Provider? = .openAI) -> MeetingNotes {
        MeetingNotes(
            meetingID: id, folder: folder(of: id), store: store, provider: { provider },
            makeClient: { [unowned self] in try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: serverURL) },
            now: { Date(timeIntervalSince1970: 1_792_000_000) })
    }

    /// The request the workspace builds from the stored meeting.
    private func request(_ id: UUID) throws -> MeetingNotes.Request {
        MeetingNotes.Request(
            meeting: try XCTUnwrap(store.meetingRecord(id: id.uuidString)), segments: try store.segmentRecords(of: id.uuidString))
    }

    /// Runs Enhance notes, or a confirmed Re-enhance on notes already enhanced, against a provider that answers `reply`.
    private func enhance(_ notes: MeetingNotes, reply: String = ReviewPromptTests.reply) async throws {
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: ProviderContractTests.chatEnvelope(reply)))
        defer { server.stop() }
        serverURL = server.url
        await notes.enhance(try request(notes.meetingID), replacingReview: true)
        XCTAssertEqual(notes.status, .idle)
    }

    private func enhanced(_ id: UUID, reply: String = ReviewPromptTests.reply) async throws -> MeetingNotes {
        let notes = notes(id)
        try await enhance(notes, reply: reply)
        return notes
    }

    /// The meetings the sidebar's Unreviewed row lists, in list order.
    private func unreviewed(in store: HistoryStore? = nil) -> [UUID] {
        LibraryFilter.unreviewed.apply(to: (store ?? self.store).libraryMeetings(), now: Date(), calendar: .current)
            .compactMap { UUID(uuidString: $0.id) }
    }

    private static func prompt(_ title: String, at firstItem: Int) -> MeetingNotes.ReviewPrompt {
        MeetingNotes.ReviewPrompt(title: title, firstItem: firstItem)
    }

    // MARK: Workspace prompt

    func testTwoPendingItemsPromptReviewOfTwoAtTheFirstOne() async throws {
        let notes = try await enhanced(Self.ids[0])

        XCTAssertEqual(notes.reviewPrompt, Self.prompt("Review 2 items", at: 2))
    }

    func testAcceptAndDismissCountDownAndTheLastOneRemovesThePrompt() async throws {
        let notes = try await enhanced(Self.ids[0])

        notes.accept(blockAt: 2)
        let accepted = notes.reviewPrompt
        notes.dismiss(blockAt: 3)

        XCTAssertEqual([accepted, notes.reviewPrompt], [Self.prompt("Review 1 item", at: 3), nil])
    }

    /// An edit or a restore asks for review again, so the prompt comes back.
    func testRestoreAndEditBringThePromptBack() async throws {
        let notes = try await enhanced(Self.ids[0])
        notes.accept(blockAt: 2)
        notes.dismiss(blockAt: 3)

        notes.restore(blockAt: 3)
        let restored = notes.reviewPrompt
        notes.accept(blockAt: 3)
        notes.edit(blockAt: 2, to: "Hold the 2.4 date until Friday.")

        XCTAssertEqual([restored, notes.reviewPrompt], [Self.prompt("Review 1 item", at: 3), Self.prompt("Review 1 item", at: 2)])
    }

    func testNoProviderNoEnhancedNoteAndNoItemsShowNoPrompt() async throws {
        let unconfigured = notes(Self.ids[0], provider: nil)
        await unconfigured.enhance(try request(Self.ids[0]))
        let neverEnhanced = notes(Self.ids[1])
        let noItems = try await enhanced(Self.ids[2], reply: Self.noItems)

        XCTAssertEqual([unconfigured.reviewPrompt, neverEnhanced.reviewPrompt, noItems.reviewPrompt], [nil, nil, nil])
    }

    /// The library reloads on this notification, so the Unreviewed count follows a choice made in the workspace.
    func testAReviewChoiceAnnouncesTheHistoryChange() async throws {
        let notes = try await enhanced(Self.ids[0])
        let announced = expectation(forNotification: .gtHistoryDidChange, object: nil)

        notes.accept(blockAt: 2)

        await fulfillment(of: [announced], timeout: 1)
    }

    /// Each keystroke in an item is an edit, so only a change to the pending count may reload the library.
    func testTypingInAnAcceptedItemAnnouncesOnlyTheEditThatReopensIt() async throws {
        let notes = try await enhanced(Self.ids[0])
        notes.accept(blockAt: 2)
        let announced = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(forName: .gtHistoryDidChange, object: nil, queue: nil) { _ in
            announced.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        for text in ["Hold the 2.4 date u", "Hold the 2.4 date un", "Hold the 2.4 date unt"] { notes.edit(blockAt: 2, to: text) }

        XCTAssertEqual(announced.withLock { $0 }, 1)
    }

    // MARK: Unreviewed filter

    /// Never enhanced, or items awaiting review; fully reviewed notes and notes with no items leave. Newest first.
    func testUnreviewedListsMeetingsWithoutNotesOrWithPendingItemsNewestFirst() async throws {
        _ = try await enhanced(Self.ids[0])
        let reviewed = try await enhanced(Self.ids[2])
        reviewed.accept(blockAt: 2)
        reviewed.dismiss(blockAt: 3)
        _ = try await enhanced(Self.ids[3], reply: Self.noItems)
        _ = try await enhanced(Self.ids[4])

        XCTAssertEqual(unreviewed(), [Self.ids[4], Self.ids[1], Self.ids[0]])
    }

    func testUnreviewedFollowsEachReviewChoice() async throws {
        let notes = try await enhanced(Self.ids[4])
        let steps: [(String, () -> Void)] = [
            ("accept one", { notes.accept(blockAt: 2) }),
            ("dismiss the other", { notes.dismiss(blockAt: 3) }),
            ("restore it", { notes.restore(blockAt: 3) }),
            ("accept it", { notes.accept(blockAt: 3) }),
            ("edit an accepted one", { notes.edit(blockAt: 2, to: "Hold the 2.4 date until Friday.") }),
        ]

        let listed = steps.map { name, step in
            step()
            return "\(name): \(unreviewed().contains(Self.ids[4]))"
        }

        XCTAssertEqual(listed, [
            "accept one: true", "dismiss the other: false", "restore it: true", "accept it: false", "edit an accepted one: true",
        ])
    }

    /// Re-enhancement replaces the items, so the meeting is unreviewed exactly when the new note has items.
    func testReEnhancementListsTheMeetingByItsNewItems() async throws {
        let notes = try await enhanced(Self.ids[4])
        notes.accept(blockAt: 2)
        notes.accept(blockAt: 3)
        let reviewed = unreviewed().contains(Self.ids[4])

        try await enhance(notes)
        let reenhanced = unreviewed().contains(Self.ids[4])
        try await enhance(notes, reply: Self.noItems)

        XCTAssertEqual([reviewed, reenhanced, unreviewed().contains(Self.ids[4])], [false, true, false])
    }

    /// After a relaunch, and after a quarantine and rebuild from the folders, the list is the same.
    func testUnreviewedSurvivesRelaunchAndRebuild() async throws {
        _ = try await enhanced(Self.ids[0])
        let reviewed = try await enhanced(Self.ids[2])
        reviewed.dismiss(blockAt: 2)
        reviewed.dismiss(blockAt: 3)
        let corrupt = root.appendingPathComponent("rebuilt.sqlite")
        try Data("not a database".utf8).write(to: corrupt)

        let relaunched = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))
        let rebuilt = try await rebuiltIndex(at: corrupt)

        let expected = [Self.ids[4], Self.ids[3], Self.ids[1], Self.ids[0]]
        XCTAssertEqual([unreviewed(in: relaunched), unreviewed(in: rebuilt)], [expected, expected])
    }

    func testADeletedMeetingLeavesUnreviewedAndARelaunchKeepsItOut() async throws {
        _ = try await enhanced(Self.ids[4])

        try store.deleteMeeting(id: Self.ids[4].uuidString)
        let relaunched = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))

        let expected = Array(Self.ids[0..<4].reversed())
        XCTAssertEqual([unreviewed(), unreviewed(in: relaunched)], [expected, expected])
    }

    /// A note saved before review existed has items needing review; the list and the prompt count them alike.
    func testALegacyNoteCountsTheSameInTheLibraryAndThePrompt() async throws {
        let fixture = try String(
            contentsOf: NotesTests.fixtures.appendingPathComponent("legacy-enhanced-ptbr.json"), encoding: .utf8)
        try Data(fixture.replacingOccurrences(of: "3F2A9C1E-7B4D-4E8A-9F61-0C5D2B7E8A14", with: Self.ids[2].uuidString).utf8)
            .write(to: FileLayout.enhancedNote(in: folder(of: Self.ids[2])))
        store = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))

        let listed = store.libraryMeetings().first { $0.id == Self.ids[2].uuidString }

        XCTAssertEqual(
            [listed?.itemsNeedingReview.map(String.init), notes(Self.ids[2]).reviewPrompt?.title], ["3", "Review 3 items"])
    }

    /// The workspace opens such a note as none, so the library lists it as never enhanced rather than listing nothing.
    func testANoteThisBuildCannotReadListsAsNeverEnhanced() throws {
        try store.queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO enhanced_note
                    (meetingId, promptTemplateVersion, providerID, model, createdAt, coveredUntil, blocks, plainText)
                    VALUES (?, '9', 'openAI', 'm', ?, 0, '[{"section":"decisions","text":"x","author":"ai","review":"snoozed"}]', 'x')
                    """,
                arguments: [Self.ids[0].uuidString, Date()])
        }

        let listed = store.libraryMeetings()

        XCTAssertEqual(listed.map(\.itemsNeedingReview), Array(repeating: nil, count: 5))
    }
}
