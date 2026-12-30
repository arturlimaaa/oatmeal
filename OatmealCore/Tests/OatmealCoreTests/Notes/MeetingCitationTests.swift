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

/// Transcript citations on decisions and action items, through a saved meeting folder,
/// the `HistoryStore` index rebuilt from it, and `MeetingNotes` against a local fake provider.
@MainActor
final class MeetingCitationTests: XCTestCase {
    private let meetingID = UUID()
    private var root: URL!
    private var folder: URL!
    private var store: HistoryStore!
    /// A closed local port until a test starts a fake server, so no path can reach a real provider.
    private var serverURL = URL(string: "http://127.0.0.1:9")!

    private var meetingsRoot: URL { root.appendingPathComponent("meetings", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingCitation-\(UUID().uuidString)", isDirectory: true)
        folder = meetingsRoot.appendingPathComponent(meetingID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Saves a finished meeting with these segments the way the app does, then indexes it from its folder.
    private func save(
        _ input: EnhancementInput, startedAt: Date = Date(timeIntervalSince1970: 1_792_000_000), endedAt: Date? = nil
    ) async throws {
        var meta = MeetingMeta(id: meetingID, startedAt: startedAt, title: "Meeting", locale: input.language, keepAudio: false)
        meta.endedAt = endedAt
        meta.record(.done)
        let saved = MeetingFolder(url: folder)
        try saved.writeMeta(meta)
        for segment in input.segments {
            try saved.append(MeetingSegment(
                channel: segment.channel, start: segment.startSeconds, end: segment.endSeconds, text: segment.text,
                engineID: .appleSpeech, confidence: nil))
        }
        store = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))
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

    private func notes(provider: Provider = .openAI) -> MeetingNotes {
        MeetingNotes(
            meetingID: meetingID, folder: folder, store: store, provider: { provider },
            makeClient: { [unowned self] in
                try $0.makeClient(apiKey: "test-key", modelOverride: $0 == .ollama ? "llama3" : nil, baseURL: serverURL)
            },
            now: { Date(timeIntervalSince1970: 1_792_000_000) })
    }

    /// One enhancement of the saved meeting answered with `reply`. The request is the workspace's, built
    /// from the stored rows, unless the test passes the stop path's.
    private func enhanced(
        _ reply: String, provider: Provider = .openAI, request: MeetingNotes.Request? = nil
    ) async throws -> MeetingNotes {
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: ProviderContractTests.chatEnvelope(reply)))
        defer { server.stop() }
        serverURL = server.url
        let id = meetingID.uuidString
        let notes = notes(provider: provider)
        await notes.enhance(try request ?? MeetingNotes.Request(
            meeting: try XCTUnwrap(store.meetingRecord(id: id)), segments: try store.segmentRecords(of: id)))
        _ = try XCTUnwrap(notes.enhanced)
        return notes
    }

    /// The coverage notice as the workspace shows it, from the meeting and segment rows.
    private func coverageNotice(_ notes: MeetingNotes, in store: HistoryStore) throws -> String? {
        let id = meetingID.uuidString
        return notes.enhanced?.coverageNotice(meeting: try XCTUnwrap(store.meetingRecord(id: id)), segments: try store.segmentRecords(of: id))
    }

    private func response(_ name: String) throws -> String {
        try String(contentsOf: NotesTests.fixtures.appendingPathComponent("responses/valid/\(name)"), encoding: .utf8)
    }

    /// Stored segment `number`, counted from 1 in transcript order as the prompt numbers them, as a source.
    private func line(_ number: Int) throws -> NoteBlock.Source {
        let segment = try store.segmentRecords(of: meetingID.uuidString)[number - 1]
        return .transcript(channel: segment.channel, startSeconds: segment.startSeconds, endSeconds: segment.endSeconds, text: segment.text)
    }

    /// Blocks: title, three summary lines, two decisions, three action items, one open question.
    private func enStandupSources() throws -> [NoteBlock.Source?] {
        [nil, nil, nil, nil, try line(8), try line(8), try line(3), try line(4), try line(10), nil]
    }

    // MARK: Citing

    func testCitedTranscriptLinesBecomeTheItemsSources() async throws {
        try await save(NotesTests.input("en-standup"))

        let notes = try await enhanced(response("en-standup-cited.json"))

        XCTAssertEqual(notes.enhanced?.blocks.map(\.source), try enStandupSources())
    }

    func testPortugueseCitationKeepsTheSpokenWords() async throws {
        try await save(NotesTests.input("ptbr-planning"))

        let notes = try await enhanced(response("ptbr-planning-cited.json"))

        XCTAssertEqual(notes.enhanced?.blocks.map(\.source), [nil, nil, nil, try line(3), try line(4), try line(7), nil])
    }

    /// The same words said twice cite the line the model named, never the first match.
    func testRepeatedPhraseCitesTheLineTheModelNamed() async throws {
        try await save(EnhancementInput(language: "en-US", event: nil, typedNotes: "", segments: [
            .init(channel: .them, startSeconds: 2, endSeconds: 4, text: "Yes, I'll take support on Friday."),
            .init(channel: .me, startSeconds: 5, endSeconds: 9, text: "Wait, who covers Friday?"),
            .init(channel: .them, startSeconds: 10, endSeconds: 12, text: "Yes, I'll take support on Friday."),
        ]))

        let notes = try await enhanced(#"""
            {"title":"t","summary":["s"],"decisions":[],"openQuestions":[],
             "actionItems":[{"text":"Cover support on Friday.","owner":null,"sources":[3]}]}
            """#)

        XCTAssertEqual(notes.enhanced?.blocks.last?.source, try line(3))
    }

    /// Out of range, zero, repeated, not a number, or absent: each leaves its item uncited, never a guess.
    func testInvalidCitationsLeaveTheItemsUncited() async throws {
        try await save(NotesTests.input("en-standup"))

        let notes = try await enhanced(response("en-standup-bad-sources.json"))

        XCTAssertEqual(notes.enhanced?.blocks.map(\.source), Array(repeating: nil, count: 10))
    }

    func testUncitedItemCanBeAcceptedAndEdited() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-bad-sources.json"))

        notes.accept(blockAt: 4)
        notes.edit(blockAt: 5, to: "Ship 2.4 after staging is clean.")

        var accepted = NoteBlock(section: .decisions, text: "Do not announce a 2.4 release date yet.", author: .ai)
        accepted.accept()
        XCTAssertEqual(
            Array(try XCTUnwrap(notes.enhanced).blocks[4...5]),
            [accepted, NoteBlock(section: .decisions, text: "Ship 2.4 after staging is clean.", author: .user)])
    }

    /// An edited item keeps its citation, which the workspace then labels as the original source.
    func testEditKeepsTheSource() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))

        notes.edit(blockAt: 4, to: "Do not announce 2.4 until Wednesday.")

        XCTAssertEqual(
            notes.enhanced?.blocks[4],
            NoteBlock(section: .decisions, text: "Do not announce 2.4 until Wednesday.", author: .user, source: try line(8)))
    }

    // MARK: Durability

    func testSourcesSurviveReopenAndQuarantineRebuild() async throws {
        try await save(NotesTests.input("en-standup"))
        _ = try await enhanced(response("en-standup-cited.json"))
        let corrupt = root.appendingPathComponent("rebuilt.sqlite")
        try Data("not a database".utf8).write(to: corrupt)

        let reopened = notes()
        let rebuilt = try await rebuiltIndex(at: corrupt)

        XCTAssertEqual(
            [reopened.enhanced?.blocks.map(\.source), try rebuilt.enhancedNoteRecord(meetingID: meetingID.uuidString)?.blocks.map(\.source)],
            [try enStandupSources(), try enStandupSources()])
    }

    func testLegacyNoteOpensWithNoSources() async throws {
        try await save(NotesTests.input("ptbr-planning"))
        try Data(contentsOf: NotesTests.fixtures.appendingPathComponent("legacy-enhanced-ptbr.json"))
            .write(to: FileLayout.enhancedNote(in: folder))

        let notes = notes()

        XCTAssertEqual(notes.enhanced?.blocks.map(\.source), Array(repeating: nil, count: 7))
    }

    // MARK: Stale sources

    /// Rewrites segments.jsonl as a re-transcription that changed lines would leave it, then relaunches,
    /// which rebuilds the segment rows from the folder.
    private func retranscribe(_ change: (inout [MeetingSegment]) -> Void) async throws {
        let saved = MeetingFolder(url: folder)
        var segments = saved.readSegments()
        change(&segments)
        try FileManager.default.removeItem(at: saved.segmentsURL)
        for segment in segments { try saved.append(segment) }
        store = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))
    }

    /// Each block's source resolved against the stored rows, as the workspace resolves it before it offers a jump.
    private func resolved(_ blocks: [NoteBlock]?, in store: HistoryStore? = nil) throws -> [SegmentRecord?] {
        let rows = try (store ?? self.store).segmentRecords(of: meetingID.uuidString)
        return (blocks ?? []).map { $0.source?.segment(in: rows) }
    }

    /// Stored row `number`, counted from 1 in transcript order.
    private func row(_ number: Int) throws -> SegmentRecord {
        try store.segmentRecords(of: meetingID.uuidString)[number - 1]
    }

    /// The blocks in memory, in the index row and in enhanced.json.
    private func stored(_ notes: MeetingNotes) throws -> [[NoteBlock]?] {
        [notes.enhanced?.blocks, try store.enhancedNoteRecord(meetingID: meetingID.uuidString)?.blocks,
         EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: folder))?.blocks]
    }

    /// The note as stored, and where each source can still jump.
    private struct Resolution: Equatable {
        var blocks: [[NoteBlock]?]
        var resolved: [SegmentRecord?]
    }

    private static let reworded = "I can get you that secret tomorrow, after the release call."

    func testCitedSourcesResolveToTheirStoredLines() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))

        let resolved = try resolved(notes.enhanced?.blocks)

        XCTAssertEqual(resolved, [nil, nil, nil, nil, try row(8), try row(8), try row(3), try row(4), try row(10), nil])
    }

    /// Rewording the cited line leaves the item, its review and its stored source as they were, but the source
    /// no longer resolves, so it cannot jump. Sources on lines the re-transcription left alone still resolve.
    func testRewordedCitedLineMakesOnlyItsSourceUnavailable() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))
        notes.accept(blockAt: 6)
        let before = try stored(notes)

        try await retranscribe { $0[2].text = Self.reworded }

        XCTAssertEqual(
            Resolution(blocks: try stored(notes), resolved: try resolved(notes.enhanced?.blocks)),
            Resolution(blocks: before, resolved: [nil, nil, nil, nil, try row(8), try row(8), nil, try row(4), try row(10), nil]))
    }

    func testRetimedCitedLineMakesItsSourceUnavailable() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))

        try await retranscribe { segments in
            segments[3].start += 1.5
            segments[3].end += 1.5
        }

        XCTAssertEqual(
            try resolved(notes.enhanced?.blocks), [nil, nil, nil, nil, try row(8), try row(8), try row(3), nil, try row(10), nil])
    }

    func testCitedLineWithANewEndMakesItsSourceUnavailable() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))

        try await retranscribe { $0[3].end += 1.5 }

        XCTAssertEqual(
            try resolved(notes.enhanced?.blocks), [nil, nil, nil, nil, try row(8), try row(8), try row(3), nil, try row(10), nil])
    }

    func testRemovedCitedLineMakesItsSourceUnavailable() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))

        try await retranscribe { $0.remove(at: 9) }

        XCTAssertEqual(
            try resolved(notes.enhanced?.blocks), [nil, nil, nil, nil, try row(8), try row(8), try row(3), try row(4), nil, nil])
    }

    /// Lines 1 and 2 are cited by no item, so rewording and retiming them changes no source.
    func testChangingUncitedLinesKeepsEverySourceUsable() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))

        try await retranscribe { segments in
            segments[0].text = "Morning, everyone."
            segments[1].start += 0.5
        }

        XCTAssertEqual(
            try resolved(notes.enhanced?.blocks),
            [nil, nil, nil, nil, try row(8), try row(8), try row(3), try row(4), try row(10), nil])
    }

    /// The cited line's words, said once more earlier, must not take over when the cited line itself changes.
    private func saveRepeatedPhrase() async throws -> MeetingNotes {
        try await save(EnhancementInput(language: "en-US", event: nil, typedNotes: "", segments: [
            .init(channel: .them, startSeconds: 2, endSeconds: 4, text: "Yes, I'll take support on Friday."),
            .init(channel: .me, startSeconds: 5, endSeconds: 9, text: "Wait, who covers Friday?"),
            .init(channel: .them, startSeconds: 10, endSeconds: 12, text: "Yes, I'll take support on Friday."),
        ]))
        return try await enhanced(#"""
            {"title":"t","summary":["s"],"decisions":[],"openQuestions":[],
             "actionItems":[{"text":"Cover support on Friday.","owner":null,"sources":[3]}]}
            """#)
    }

    func testDuplicateTextAtAnotherTimeCannotRedirectTheSource() async throws {
        let notes = try await saveRepeatedPhrase()

        try await retranscribe { $0[2].text = "Yes, I'll take support on Thursday." }

        XCTAssertEqual(try resolved(notes.enhanced?.blocks), [nil, nil, nil])
    }

    func testCitedWordsOnTheOtherChannelDoNotResolve() async throws {
        let notes = try await saveRepeatedPhrase()

        try await retranscribe { $0[2].channel = .me }

        XCTAssertEqual(try resolved(notes.enhanced?.blocks), [nil, nil, nil])
    }

    /// Two Them lines now start at the cited time, and the transcript jump goes by channel and start. The new
    /// line is stored after the cited one, so the cited line is the first match and only the count rejects it.
    func testASecondLineAtTheCitedStartMakesTheSourceUnavailable() async throws {
        let notes = try await saveRepeatedPhrase()

        try await retranscribe {
            $0.insert(MeetingSegment(channel: .them, start: 10, end: 11, text: "Yes.", engineID: .appleSpeech, confidence: nil), at: 3)
        }

        XCTAssertEqual(try resolved(notes.enhanced?.blocks), [nil, nil, nil])
    }

    func testUnavailableSourceSurvivesReopenAndQuarantineRebuild() async throws {
        try await save(NotesTests.input("en-standup"))
        let before = try await enhanced(response("en-standup-cited.json")).enhanced?.blocks
        try await retranscribe { $0[2].text = Self.reworded }
        let corrupt = root.appendingPathComponent("rebuilt.sqlite")
        try Data("not a database".utf8).write(to: corrupt)

        let reopened = notes()
        let rebuilt = try await rebuiltIndex(at: corrupt)

        let indexed = try rebuilt.enhancedNoteRecord(meetingID: meetingID.uuidString)?.blocks
        let expected = [nil, nil, nil, nil, try row(8), try row(8), nil, try row(4), try row(10), nil]
        XCTAssertEqual(
            Resolution(
                blocks: [reopened.enhanced?.blocks, indexed],
                resolved: try resolved(reopened.enhanced?.blocks, in: rebuilt) + resolved(indexed, in: rebuilt)),
            Resolution(blocks: [before, before], resolved: expected + expected))
    }

    /// An item whose source went stale is reviewed like any other, and Copy note follows its review.
    func testUnavailableSourceItemStaysReviewableAndCopyFollowsItsReview() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))
        try await retranscribe { segments in
            segments[2].text = Self.reworded
            segments[3].text = "Great. Priya here, I'm out on Friday."
        }

        notes.accept(blockAt: 6)
        notes.accept(blockAt: 7)
        notes.dismiss(blockAt: 7)

        XCTAssertEqual(Array(try resolved(notes.enhanced?.blocks)[6...7]), [nil, nil])
        XCTAssertEqual(notes.copyText, """
            # Daily standup: billing migration and 2.4 timing

            ## Summary
            - Bruno finished the billing migration script, but it is blocked on the Stripe webhook secret for staging.
            - Priya is still working on the onboarding emails and is out on Friday.
            - The 2.4 release date is not set; it depends on the migration landing.

            ## Action items
            - Send Bruno the Stripe webhook secret for staging after the call.

            ## Open questions
            - When will 2.4 ship? Next Wednesday is possible but not promised.
            """)
    }

    /// Retry transcribes only past the last stored final, so the line a note cites stays as it was and still resolves.
    func testRetryKeepsTheCitedSourceUsable() async throws {
        let engine = ScriptedEngine()
        let h = try MeetingHarness(engine: engine)
        defer { h.cleanUp() }
        await h.coordinator.start()
        let live = try XCTUnwrap(engine.streams.first)
        live.yield(" Ship 2.4 on Friday.", from: 0.1, to: 0.3)
        try await eventually { h.coordinator.transcript.finals.count == 1 }
        engine.startError = TranscriptionError.speechModelNotInstalled
        live.fail(CocoaError(.featureUnsupported))
        await h.coordinator.stop(.manual)
        let id = try XCTUnwrap(h.coordinator.meta?.id)
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: ProviderContractTests.chatEnvelope(#"""
            {"title":"t","summary":["s"],"actionItems":[],"openQuestions":[],
             "decisions":[{"text":"Ship 2.4 on Friday.","sources":[1]}]}
            """#)))
        defer { server.stop() }
        let notes = MeetingNotes(
            meetingID: id, folder: try h.folder.url, store: h.store, provider: { .openAI },
            makeClient: { try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: server.url) })
        let failed = h.coordinator.state
        await notes.enhance(MeetingNotes.Request(
            meeting: try XCTUnwrap(h.store.meetingRecord(id: id.uuidString)), segments: try h.store.segmentRecords(of: id.uuidString)))
        engine.startError = nil
        engine.batchFinals = [(" And the docs on Monday.", 0, 0.1)]

        await h.coordinator.retry()

        let rows = try h.store.segmentRecords(of: id.uuidString)
        XCTAssertEqual(
            Retried(
                before: failed, after: h.coordinator.state, lines: rows.map(\.text),
                resolved: try XCTUnwrap(notes.enhanced?.blocks[2].source).segment(in: rows)),
            Retried(
                before: .failed(.transcription("Me: the on-device speech model for this language is not installed")),
                after: .done, lines: ["Ship 2.4 on Friday.", "And the docs on Monday."], resolved: rows.first))
    }

    private struct Retried: Equatable {
        var before: MeetingState
        var after: MeetingState
        var lines: [String]
        var resolved: SegmentRecord?
    }

    /// Delete meeting takes the citations, the review choices and every search hit with it, and a relaunch
    /// brings none back.
    func testDeletingTheMeetingRemovesItsCitationsReviewAndSearchHits() async throws {
        try await save(NotesTests.input("en-standup"))
        let notes = try await enhanced(response("en-standup-cited.json"))
        notes.accept(blockAt: 6)
        try await retranscribe { $0[2].text = Self.reworded }

        try store.deleteMeeting(id: meetingID.uuidString)
        let relaunched = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))

        XCTAssertEqual(
            Deleted(
                blocks: [try relaunched.enhancedNoteRecord(meetingID: meetingID.uuidString)?.blocks,
                         EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: folder))?.blocks],
                segments: try relaunched.segmentRecords(of: meetingID.uuidString),
                hits: ["webhook", "staging", "tomorrow"].flatMap { relaunched.search($0) }),
            Deleted(blocks: [nil, nil], segments: [], hits: []))
    }

    private struct Deleted: Equatable {
        var blocks: [[NoteBlock]?]
        var segments: [SegmentRecord]
        var hits: [SearchHit]
    }

    // MARK: Coverage (PRD 03 R12)

    private static let shortReply = #"{"title":"t","summary":["s"],"decisions":[],"actionItems":[],"openQuestions":[]}"#

    /// meta.json keeps whole seconds, so after a relaunch the meeting's wall-clock length can read
    /// longer than the length the stop path sent. Only the transcript can say a note left lines out.
    func testWholeTranscriptNoteShowsNoCoverageNoticeAfterRelaunch() async throws {
        let startedAt = Date(timeIntervalSince1970: 1_792_000_000.8)
        let input = EnhancementInput(language: "en-US", event: nil, typedNotes: "", segments: [
            .init(channel: .me, startSeconds: 5.2, endSeconds: 9.7, text: "Let's lock the launch date."),
            .init(channel: .them, startSeconds: 690.4, endSeconds: 700, text: "Agreed, March it is."),
        ])
        try await save(input, startedAt: startedAt, endedAt: startedAt.addingTimeInterval(754.3))
        let stopPath = MeetingNotes.Request(language: "en-US", event: nil, segments: input.segments, duration: 754.3)
        _ = try await enhanced(Self.shortReply, request: stopPath)
        let corrupt = root.appendingPathComponent("relaunch.sqlite")
        try Data("not a database".utf8).write(to: corrupt)

        let relaunched = try await rebuiltIndex(at: corrupt)
        store = relaunched

        XCTAssertNil(try coverageNotice(notes(), in: relaunched))
    }

    /// A 40-line meeting, longer than Ollama's budget, saved; returns the notice its truncated note must show.
    private func saveLongMeeting() async throws -> String {
        // Spelled-out types: Xcode 26.6 gives up type-checking this inline.
        let segments = (0..<40).map { (n: Int) -> EnhancementInput.Segment in
            let start = Double(n * 10)
            return EnhancementInput.Segment(
                channel: n % 2 == 0 ? .me : .them, startSeconds: start, endSeconds: start + 8,
                text: "Line \(n): we went over the launch plan, the budget, and who owns each follow-up before Friday.")
        }
        let input = EnhancementInput(language: "en-US", event: nil, typedNotes: "", segments: segments)
        try await save(input)
        let sent = NoteEnhancementPromptV3.render(input, budgetTokens: Provider.ollama.tokenBudget).sent
        return "Enhanced from 00:00 to \(String(format: "%02d:%02d", sent * 10 / 60, sent * 10 % 60)) of 06:38."
    }

    /// Ollama's budget keeps only the first lines of a long meeting, so the note says how far it got.
    func testTruncatedNoteShowsCoverageNotice() async throws {
        let expected = try await saveLongMeeting()

        let notes = try await enhanced(Self.shortReply, provider: .ollama)

        XCTAssertEqual(try coverageNotice(notes, in: store), expected)
    }

    // MARK: Dismiss and restore

    /// Dismissing and restoring a cited item keeps its source in memory, the index and the folder,
    /// and leaves the coverage notice as it was.
    func testDismissAndRestoreKeepTheSourceAndTheCoverageNotice() async throws {
        let expectedNotice = try await saveLongMeeting()
        let notes = try await enhanced(#"""
            {"title":"t","summary":["s"],"actionItems":[],"openQuestions":[],
             "decisions":[{"text":"Review the launch plan.","sources":[2]}]}
            """#, provider: .ollama)
        let enhancedNotice = try coverageNotice(notes, in: store)
        let stored = {
            [notes.enhanced?.blocks[2], try self.store.enhancedNoteRecord(meetingID: self.meetingID.uuidString)?.blocks[2],
             EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: self.folder))?.blocks[2]]
        }

        notes.dismiss(blockAt: 2)
        let afterDismiss = try stored()
        let dismissedNotice = try coverageNotice(notes, in: store)
        notes.restore(blockAt: 2)

        let restored = NoteBlock(section: .decisions, text: "Review the launch plan.", author: .ai, source: try line(2))
        var dismissed = restored
        dismissed.dismiss()
        XCTAssertEqual(afterDismiss + (try stored()), Array(repeating: dismissed, count: 3) + Array(repeating: restored, count: 3))
        XCTAssertEqual([enhancedNotice, dismissedNotice, try coverageNotice(notes, in: store)], Array(repeating: expectedNotice, count: 3))
    }

    /// A source this build cannot read, such as a kind added later, costs the citation and never the note.
    func testUnreadableSourceOpensTheNoteUncited() async throws {
        try await save(NotesTests.input("en-standup"))
        try Data(#"""
            {"blocks":[{"author":"ai","section":"decisions","text":"Hold the date.","review":"accepted",
                        "source":{"somethingNew":{"excerpt":"x"}}}],
             "coveredUntil":71.8,"createdAt":"2026-10-20T14:05:00Z","meetingId":"\#(meetingID.uuidString)","model":"m",
             "plainText":"Hold the date.","promptTemplateVersion":"2","providerID":"openAI"}
            """#.utf8).write(to: FileLayout.enhancedNote(in: folder))

        let notes = notes()

        var expected = NoteBlock(section: .decisions, text: "Hold the date.", author: .ai)
        expected.accept()
        XCTAssertEqual(notes.enhanced?.blocks, [expected])
    }
}
