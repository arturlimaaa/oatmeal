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

import GRDB
import XCTest
@testable import OatmealCore

/// PRD 06: one FTS5 search over dictations and meeting transcripts.
final class SearchTests: XCTestCase {
    private var root: URL!
    private var store: HistoryStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Fixture (R6)

    private static let en = "00000000-0000-0000-0000-0000000000E1"
    private static let pt = "00000000-0000-0000-0000-0000000000B2"
    private static let cafe = "00000000-0000-0000-0000-0000000000D1"
    private static let slack = "00000000-0000-0000-0000-0000000000D2"

    private static let ptBudget = [
        transcript(pt, 12, "them", "Precisamos revisar o [orçamento]"),
        transcript(pt, 15, "me", "O [orçamento] do marketing entra na pauta"),
    ]

    /// Each query and its hits, best first. The shorter pt-BR segment ranks first under bm25.
    private static let fixtureQueries: [QueryResult] = [
        QueryResult("budget", [transcript(en, 3, "me", "We need to cut the [budget] by ten percent")]),
        QueryResult("orcamento", ptBudget),
        QueryResult("orçamento", ptBudget),
        QueryResult("orçam", ptBudget),
        QueryResult("reuniao", [note(pt, "[Reunião] com o time de vendas")]),
        QueryResult("decisao lancamento", [enhancedNote(pt, "[Decisão]: [lançamento] em março")]),
        QueryResult("cafe", [dictation(cafe, "Vamos tomar um [café] amanhã")]),
        QueryResult("slack", [dictation(slack, "[Slack]")]),
        QueryResult("xyzzy", []),
        QueryResult("\"", []),
        QueryResult("-", []),
        QueryResult("AND (", []),
        QueryResult("", []),
    ]

    func testFixtureQueries() throws {
        try seed()

        let results = Self.fixtureQueries.map { QueryResult($0.query, store.search($0.query)) }

        XCTAssertEqual(results, Self.fixtureQueries)
    }

    /// Segments and notes leave the index through the meeting's cascade delete.
    func testFixtureQueriesAfterDeletingTheMeeting() throws {
        try seed()

        try store.deleteMeetings(notIn: [Self.en])
        let results = Self.fixtureQueries.map { QueryResult($0.query, store.search($0.query)) }

        XCTAssertEqual(results, Self.fixtureQueries.map { QueryResult($0.query, $0.hits.filter { $0.id != Self.pt }) })
    }

    /// History's own search runs on the same index and shows dictations only (R7).
    /// "release" sits mid-sentence; the R6 syntax rows find nothing there either.
    func testHistorySearchFindsFixtureDictations() throws {
        try seed()

        let ids = ["cafe", "slack", "release", "budget", "xyzzy", "\"", "-", "AND ("].map { store.records(matching: $0).map(\.id) }

        XCTAssertEqual(ids, [[Self.cafe], [Self.slack], [Self.slack], [], [], [], [], []])
    }

    // MARK: Index upkeep (R1)

    /// Counts entries in each FTS table itself. `search` joins to the content
    /// tables, which would hide an entry a missing trigger left behind.
    func testInsertUpdateDeleteKeepIndexInSync() throws {
        var meta = SessionMeta(id: UUID(), startedAt: Date(), status: .inserted)
        meta.rawTranscript = "first draft of the memo"
        let meeting = UUID()
        let probes = [
            ("dictation_ft", "draft"), ("dictation_ft", "final"), ("segment_ft", "kickoff"), ("segment_ft", "wrapup"),
            ("note_ft", "agenda"), ("note_ft", "minutes"), ("enhanced_note_ft", "alpha"), ("enhanced_note_ft", "gamma"),
        ]
        var counts: [[Int]] = []
        func count() throws {
            counts.append(try store.queue.read { db in
                try probes.map { table, word in
                    try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table) WHERE \(table) MATCH ?", arguments: [word]) ?? -1
                }
            })
        }

        store.upsert(meta: meta, folder: root)
        try addMeeting(id: meeting, segments: [segment("kickoff notes")])
        try addNotes(meeting: meeting.uuidString, note: "agenda items", enhanced: "summary alpha")
        try count()
        meta.rawTranscript = "final memo"
        store.upsert(meta: meta, folder: root)
        try store.replaceSegments(of: meeting.uuidString, with: [segment("wrapup notes").record(meetingID: meeting)])
        try store.queue.write { db in
            try db.execute(sql: "UPDATE note SET body = 'minutes taken'")
            try db.execute(sql: "UPDATE enhanced_note SET plainText = 'summary gamma'")
        }
        try count()
        store.delete(id: meta.id.uuidString, removeFolder: false)
        try store.deleteMeetings(notIn: [])
        try count()

        XCTAssertEqual(counts, [[1, 0, 1, 0, 1, 0, 1, 0], [0, 1, 0, 1, 0, 1, 0, 1], [0, 0, 0, 0, 0, 0, 0, 0]])
    }

    func testMigrationIndexesExistingRows() throws {
        let url = root.appendingPathComponent("v4.sqlite")
        let v4 = try DatabaseQueue(path: url.path)
        try HistoryStore.migrator.migrate(v4, upTo: "v4-meetings")
        var meta = SessionMeta(id: UUID(), startedAt: Date(), status: .inserted)
        meta.rawTranscript = "written before search existed"
        let meeting = MeetingMeta(id: UUID(), startedAt: Date(), title: "Earlier", locale: "en-US", keepAudio: false)
        try v4.write { db in
            try DictationRecord(meta: meta, folder: root).insert(db)
            try meeting.record(folder: root).insert(db)
            try db.execute(
                sql: "INSERT INTO note (meetingId, body, updatedAt) VALUES (?, 'typed before search existed', ?)",
                arguments: [meeting.id.uuidString, Date()])
        }
        try v4.close()

        let upgraded = try HistoryStore(databaseURL: url)

        XCTAssertEqual(
            [upgraded.search("written").map(\.id), upgraded.search("typed").map(\.id)],
            [[meta.id.uuidString], [meeting.id.uuidString]])
    }

    /// VACUUM may renumber `dictation` rowids, which external content keys on, so
    /// the rule is VACUUM then `rebuild` (R1).
    func testVacuumThenRebuildKeepsDictationHits() throws {
        var gone = SessionMeta(id: UUID(), startedAt: Date(), status: .inserted)
        gone.rawTranscript = "deleted to leave a rowid gap"
        store.upsert(meta: gone, folder: root)
        try seed()
        store.delete(id: gone.id.uuidString, removeFolder: false)

        try store.queue.writeWithoutTransaction { db in try db.execute(sql: "VACUUM") }
        try store.queue.write { db in try db.execute(sql: "INSERT INTO dictation_ft(dictation_ft) VALUES('rebuild')") }

        XCTAssertEqual(["cafe", "slack"].map { store.search($0).map(\.id) }, [[Self.cafe], [Self.slack]])
    }

    // MARK: Hits (R5)

    func testSegmentHitCarriesMeetingIdAndStartSeconds() throws {
        let id = try addMeeting(segments: [
            MeetingSegment(channel: .them, start: 42.5, end: 44, text: "ship it on Thursday", engineID: .appleSpeech, confidence: nil),
        ])

        XCTAssertEqual(store.search("thursday"), [Self.transcript(id, 42.5, "them", "ship it on [Thursday]")])
    }

    /// Silent rows and short cancels carry no transcript, so only their app name could match.
    func testHiddenDictationsNeverReturned() throws {
        var silent = SessionMeta(id: UUID(), startedAt: Date(), status: .silent)
        silent.targetAppName = "Hiddenapp"
        var shortCancel = SessionMeta(id: UUID(), startedAt: Date(), status: .cancelled)
        shortCancel.targetAppName = "Hiddenapp"
        shortCancel.audioDurationSeconds = 3
        for meta in [silent, shortCancel] { store.upsert(meta: meta, folder: root) }

        XCTAssertEqual([store.search("hiddenapp").count, store.records(matching: "hiddenapp").count], [0, 0])
    }

    // MARK: Results (PRD 05 Main window, PRD 06 R5)

    /// Hits group under the meeting or dictation they open, in order of each group's best hit.
    func testResultsGroupHitsByWhatTheyOpenBestFirst() {
        let hits = [
            Self.transcript("m1", 12, "me", "[a]"), Self.dictation("d1", "[b]"), Self.note("m1", "[c]"),
            Self.transcript("m2", 3, "them", "[d]"), Self.transcript("m1", 30, "them", "[e]"),
        ]

        let groups = SearchResultGroup.grouped(hits)

        XCTAssertEqual(groups, [
            SearchResultGroup(target: .meeting("m1"), hits: [hits[0], hits[2], hits[4]]),
            SearchResultGroup(target: .dictation("d1"), hits: [hits[1]]),
            SearchResultGroup(target: .meeting("m2"), hits: [hits[3]]),
        ])
    }

    func testEachSourceHasTheSpecLabel() {
        XCTAssertEqual(
            [SearchHit.Source.transcript, .note, .enhancedNote, .dictation].map(\.label),
            ["Transcript", "Your notes", "Enhanced note", "Dictation"])
    }

    func testSnippetSplitsIntoPlainAndMatchedParts() {
        let hit = Self.dictation("d", "Vamos [tomar] um [café]!")

        XCTAssertEqual(hit.snippetParts, [
            SearchHit.SnippetPart(text: "Vamos ", isMatch: false), SearchHit.SnippetPart(text: "tomar", isMatch: true),
            SearchHit.SnippetPart(text: " um ", isMatch: false), SearchHit.SnippetPart(text: "café", isMatch: true),
            SearchHit.SnippetPart(text: "!", isMatch: false),
        ])
    }

    // MARK: Rebuild from folders

    /// The index is derived: after a corrupt database is quarantined, reindexing
    /// the folders makes dictations and transcripts searchable again.
    @MainActor
    func testQuarantinedIndexRebuildsFromFolders() async throws {
        let recordings = root.appendingPathComponent("recordings", isDirectory: true)
        let meetings = root.appendingPathComponent("meetings", isDirectory: true)
        var said = SessionMeta(id: UUID(), startedAt: Date(), status: .inserted)
        said.rawTranscript = "Vamos tomar um café amanhã"
        let saidFolder = recordings.appendingPathComponent(said.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: saidFolder, withIntermediateDirectories: true)
        said.write(to: saidFolder)
        var meeting = MeetingMeta(id: UUID(), startedAt: Date(), title: "Planejamento", locale: "pt-BR", keepAudio: false)
        meeting.record(.done)
        let folder = MeetingFolder(url: meetings.appendingPathComponent(meeting.id.uuidString, isDirectory: true))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try folder.writeMeta(meeting)
        try folder.append(segment("Precisamos revisar o orçamento", start: 12))
        let database = root.appendingPathComponent("rebuilt.sqlite")
        try Data("not a database".utf8).write(to: database)

        let rebuilt = try HistoryStore(databaseURL: database)
        rebuilt.reindex(recordingsRoot: recordings)
        await MeetingCoordinator(
            store: rebuilt, engine: ScriptedEngine(), locale: { Locale(identifier: "pt-BR") },
            microphone: { TestAudioSource() }, systemAudio: nil, meetingsRoot: meetings, keepAudio: { false }
        ).recoverInterruptedMeetings()

        XCTAssertEqual(
            rebuilt.search("cafe") + rebuilt.search("orcamento"),
            [Self.dictation(said.id.uuidString, "Vamos tomar um [café] amanhã"),
             Self.transcript(meeting.id.uuidString, 12, "them", "Precisamos revisar o [orçamento]")])
    }

    // MARK: Helpers

    private struct QueryResult: Equatable, CustomStringConvertible {
        var query: String
        var hits: [SearchHit]
        init(_ query: String, _ hits: [SearchHit]) {
            self.query = query
            self.hits = hits
        }
        var description: String { "\(query) → \(hits.map { "\($0.id.suffix(2)) \($0.snippet)" })" }
    }

    private struct Seed: Decodable {
        struct Meeting: Decodable {
            var id: UUID
            var title: String
            var locale: String
            var segments: [MeetingSegment]
            var note: String?
            var enhancedNote: String?
        }

        struct Dictation: Decodable {
            var id: UUID
            var status: SessionMeta.Status
            var targetAppName: String?
            var text: String
        }

        var meetings: [Meeting]
        var dictations: [Dictation]
    }

    /// Seeds through the APIs that write these rows in the app: `upsertMeeting`,
    /// `insertSegment` and `upsert(meta:folder:)`. Notes have no writer yet, so they go in as rows.
    private func seed() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "seed", withExtension: "json", subdirectory: "Fixtures/search"))
        let seed = try JSONDecoder().decode(Seed.self, from: Data(contentsOf: url))
        for meeting in seed.meetings {
            try addMeeting(id: meeting.id, title: meeting.title, locale: meeting.locale, segments: meeting.segments)
            try addNotes(meeting: meeting.id.uuidString, note: meeting.note, enhanced: meeting.enhancedNote)
        }
        for dictation in seed.dictations {
            var meta = SessionMeta(id: dictation.id, startedAt: Date(), status: dictation.status)
            meta.targetAppName = dictation.targetAppName
            meta.rawTranscript = dictation.text
            store.upsert(meta: meta, folder: root.appendingPathComponent(dictation.id.uuidString))
        }
    }

    @discardableResult
    private func addMeeting(
        id: UUID = UUID(), title: String = "Meeting", locale: String = "en-US", segments: [MeetingSegment]
    ) throws -> String {
        var meta = MeetingMeta(id: id, startedAt: Date(), title: title, locale: locale, keepAudio: false)
        meta.record(.done)
        try store.upsertMeeting(meta.record(folder: root.appendingPathComponent(id.uuidString)))
        for segment in segments { try store.insertSegment(segment.record(meetingID: id)) }
        return id.uuidString
    }

    private func addNotes(meeting: String, note: String?, enhanced: String?) throws {
        try store.queue.write { db in
            if let note {
                try db.execute(
                    sql: "INSERT INTO note (meetingId, body, updatedAt) VALUES (?, ?, ?)", arguments: [meeting, note, Date()])
            }
            if let enhanced {
                try db.execute(
                    sql: """
                        INSERT INTO enhanced_note
                        (meetingId, promptTemplateVersion, providerID, model, createdAt, coveredUntil, blocks, plainText)
                        VALUES (?, 'v1', 'test', 'test', ?, 0, '[]', ?)
                        """,
                    arguments: [meeting, Date(), enhanced])
            }
        }
    }

    private func segment(_ text: String, start: Double = 0) -> MeetingSegment {
        MeetingSegment(channel: .them, start: start, end: start + 2, text: text, engineID: .appleSpeech, confidence: nil)
    }

    private static func transcript(_ meeting: String, _ start: Double, _ channel: String, _ marked: String) -> SearchHit {
        SearchHit(source: .transcript, id: meeting, snippet: mark(marked), startSeconds: start, channel: channel)
    }

    private static func note(_ meeting: String, _ marked: String) -> SearchHit {
        SearchHit(source: .note, id: meeting, snippet: mark(marked), startSeconds: nil, channel: nil)
    }

    private static func enhancedNote(_ meeting: String, _ marked: String) -> SearchHit {
        SearchHit(source: .enhancedNote, id: meeting, snippet: mark(marked), startSeconds: nil, channel: nil)
    }

    private static func dictation(_ id: String, _ marked: String) -> SearchHit {
        SearchHit(source: .dictation, id: id, snippet: mark(marked), startSeconds: nil, channel: nil)
    }

    /// "[word]" in an expected snippet stands for a highlighted match.
    private static func mark(_ text: String) -> String {
        text.replacingOccurrences(of: "[", with: SearchHit.matchStart).replacingOccurrences(of: "]", with: SearchHit.matchEnd)
    }
}
