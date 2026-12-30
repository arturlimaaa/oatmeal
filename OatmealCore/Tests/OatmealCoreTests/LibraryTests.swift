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

/// The main window's meeting list and sidebar (PRD 05 Main window).
final class LibraryTests: XCTestCase {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Friday 2026-10-23 15:00 UTC.
    private static let now = Date(timeIntervalSince1970: 1_792_767_600)

    private static func at(_ hoursFromNow: Double) -> Date { now.addingTimeInterval(hoursFromNow * 3600) }

    private static func meeting(
        _ id: String, start: Date, minutes: Double? = nil, itemsNeedingReview: Int? = nil
    ) -> LibraryMeeting {
        LibraryMeeting(
            record: MeetingRecord(
                id: id, folder: "/tmp/\(id)", startedAt: start, endedAt: minutes.map { start.addingTimeInterval($0 * 60) },
                status: "done", title: "Meeting \(id)", locale: "en-US", origin: "manual", meStatus: "ok",
                themStatus: "ok", keepAudio: false),
            itemsNeedingReview: itemsNeedingReview)
    }

    private static let todayEnhanced = meeting("a", start: at(-1), minutes: 60, itemsNeedingReview: 0)
    private static let todayPlain = meeting("b", start: at(-6), minutes: 25)
    private static let yesterday = meeting("c", start: at(-20))
    private static let all = [yesterday, todayPlain, todayEnhanced]

    // MARK: Filters

    func testEachFilterKeepsItsMeetingsNewestFirst() {
        let filtered = LibraryFilter.allCases.map { $0.apply(to: Self.all, now: Self.now, calendar: Self.calendar).map(\.id) }

        XCTAssertEqual(filtered, [["a", "b", "c"], ["a", "b"], ["b", "c"]])
    }

    func testFilterTitlesMatchTheSidebar() {
        XCTAssertEqual(LibraryFilter.allCases.map(\.title), ["All meetings", "Today", "Unreviewed"])
    }

    /// Queue item 81: with no meetings at all, every filter invites the first one.
    func testEmptyStateNamesTheFilterOrInvitesTheFirstMeeting() {
        let firstMeeting = LibraryEmptyState(
            title: "No meetings yet", detail: "Start a new meeting, or Oatmeal will offer when your next call starts.")

        let states = [true, false].flatMap { empty in LibraryFilter.allCases.map { $0.emptyState(libraryIsEmpty: empty) } }

        XCTAssertEqual(states, [
            firstMeeting, firstMeeting, firstMeeting,
            firstMeeting,
            LibraryEmptyState(title: "No meetings today", detail: "Meetings you record today appear here."),
            LibraryEmptyState(title: "Nothing to review", detail: "Every meeting is enhanced and reviewed."),
        ])
    }

    // MARK: List

    func testMeetingsGroupUnderTheirDayNewestFirst() {
        struct Day: Equatable { var start: Date; var ids: [String] }

        let days = Library.days(Self.all, calendar: Self.calendar).map { Day(start: $0.start, ids: $0.meetings.map(\.id)) }

        XCTAssertEqual(days, [
            Day(start: Date(timeIntervalSince1970: 1_792_713_600), ids: ["a", "b"]),
            Day(start: Date(timeIntervalSince1970: 1_792_627_200), ids: ["c"]),
        ])
    }

    func testDayLabelsNameTodayAndYesterday() {
        let days = Library.days(Self.all + [Self.meeting("d", start: Self.at(-72))], calendar: Self.calendar)

        let labels = days.map { Library.dayLabel($0.start, now: Self.now, calendar: Self.calendar, locale: Locale(identifier: "en_US")) }

        XCTAssertEqual(labels, ["Today · Fri, Oct 23", "Yesterday · Thu, Oct 22", "Tue, Oct 20"])
    }

    /// A meeting still recording has no end, so it adds no recorded time.
    func testMetaLineCountsMeetingsAndRecordedTime() {
        let lines = [
            Library.metaLine(Self.all), Library.metaLine([Self.todayPlain]), Library.metaLine([]),
            Library.metaLine([Self.meeting("e", start: Self.at(-2), minutes: 120)]),
        ]

        XCTAssertEqual(lines, [
            "3 meetings · 1h 25m recorded", "1 meeting · 25m recorded", "0 meetings · 0m recorded",
            "1 meeting · 2h recorded",
        ])
    }

    func testFooterCountsMeetingsOnThisMac() {
        XCTAssertEqual([Library.footer(count: 1), Library.footer(count: 12)], ["1 meeting · on this Mac", "12 meetings · on this Mac"])
    }

    // MARK: Store

    func testStoreListsMeetingsNewestFirstAndMarksEnhancedOnes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        for meeting in Self.all { try store.upsertMeeting(meeting.record) }
        try store.upsertEnhancedNote(EnhancedNoteRecord(
            meetingId: "a", promptTemplateVersion: "1", providerID: "openai", model: "m", createdAt: Self.now,
            inputTokens: nil, outputTokens: nil, coveredUntil: 0, blocks: [NoteBlock(section: .title, text: "T", author: .ai)]))

        let listed = store.libraryMeetings()

        XCTAssertEqual(listed, [Self.todayEnhanced, Self.todayPlain, Self.yesterday])
    }

    /// Delete meeting: the folder, the meeting row, its segment rows and their FTS entries all go.
    /// The FTS tables are counted directly, because `search` joins to content rows and would hide a stale entry.
    func testDeletingAMeetingRemovesItsFolderRowsAndIndexEntries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let folder = root.appendingPathComponent("meetings/a", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("meta.json"))
        var record = Self.todayEnhanced.record
        record.folder = folder.path
        try store.upsertMeeting(record)
        try store.insertSegment(SegmentRecord(
            meetingId: "a", channel: "me", startSeconds: 0, endSeconds: 2, text: "kickoff", engineID: "appleSpeech", confidence: nil))
        try store.upsertNote(NoteRecord(meetingId: "a", body: "agenda", updatedAt: Self.now))

        try store.deleteMeeting(id: "a")

        let ftsEntries = try store.queue.read { db in
            try [("segment_ft", "kickoff"), ("note_ft", "agenda")].map { table, word in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table) WHERE \(table) MATCH ?", arguments: [word]) ?? -1
            }
        }
        XCTAssertEqual(
            [FileManager.default.fileExists(atPath: folder.path) ? 1 : 0, store.libraryMeetings().count,
             try store.segmentRecords(of: "a").count] + ftsEntries,
            [0, 0, 0, 0, 0])
    }

    // MARK: Coming up

    private static func event(
        _ id: String, start: Date, minutes: Double = 30, participants: Int = 3, declined: Bool = false, allDay: Bool = false
    ) -> CalendarEventSnapshot {
        CalendarEventSnapshot(
            id: id, title: id, start: start, end: start.addingTimeInterval(minutes * 60), participants: participants,
            declined: declined, allDay: allDay, attendeeNames: nil)
    }

    /// Today's events not yet over, with two or more people, as detection counts them.
    func testComingUpKeepsTodaysRemainingEventsWithTwoOrMorePeople() {
        let events = [
            Self.event("later", start: Self.at(2)),
            Self.event("over", start: Self.at(-3)),
            Self.event("alone", start: Self.at(1), participants: 1),
            Self.event("tomorrow", start: Self.at(10)),
            Self.event("now", start: Self.at(-0.25)),
            Self.event("declined", start: Self.at(1), declined: true),
            Self.event("allDay", start: Self.at(-15), minutes: 24 * 60, allDay: true),
        ]

        let shown = MeetingDetection.comingUp(events, now: Self.now, calendar: Self.calendar)

        XCTAssertEqual(shown.map(\.id), ["now", "later"])
    }
}
