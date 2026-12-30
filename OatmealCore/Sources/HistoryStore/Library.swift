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

import Foundation
import GRDB

/// One meeting in the main window's list: its row, and how many decisions and action items await review.
public struct LibraryMeeting: Equatable, Identifiable, Sendable {
    public var record: MeetingRecord
    /// Nil when the notes were never enhanced.
    public var itemsNeedingReview: Int?
    public var id: String { record.id }

    public init(record: MeetingRecord, itemsNeedingReview: Int?) {
        self.record = record
        self.itemsNeedingReview = itemsNeedingReview
    }
}

/// The sidebar's library rows (PRD 05 Main window).
public enum LibraryFilter: String, CaseIterable, Sendable {
    case all, today, unreviewed

    public var title: String {
        switch self {
        case .all: "All meetings"
        case .today: "Today"
        case .unreviewed: "Unreviewed"
        }
    }

    /// Newest first. Unreviewed means the notes were never enhanced, or decisions or action items await review.
    public func apply(to meetings: [LibraryMeeting], now: Date, calendar: Calendar) -> [LibraryMeeting] {
        meetings.filter { meeting in
            switch self {
            case .all: true
            case .today: calendar.isDate(meeting.record.startedAt, inSameDayAs: now)
            case .unreviewed: meeting.itemsNeedingReview.map { $0 > 0 } ?? true
            }
        }
        .sorted { $0.record.startedAt > $1.record.startedAt }
    }
}

/// The meeting list's copy when a filter keeps no meetings.
public struct LibraryEmptyState: Equatable, Sendable {
    public var title: String
    public var detail: String
}

extension LibraryFilter {
    /// With no meetings at all, every filter invites the first one.
    public func emptyState(libraryIsEmpty: Bool) -> LibraryEmptyState {
        let firstMeeting = LibraryEmptyState(
            title: "No meetings yet", detail: "Start a new meeting, or Oatmeal will offer when your next call starts.")
        if libraryIsEmpty { return firstMeeting }
        switch self {
        case .all: return firstMeeting
        case .today: return LibraryEmptyState(title: "No meetings today", detail: "Meetings you record today appear here.")
        case .unreviewed: return LibraryEmptyState(title: "Nothing to review", detail: "Every meeting is enhanced and reviewed.")
        }
    }
}

/// The meetings that started on one day.
public struct LibraryDay: Equatable, Sendable {
    public var start: Date
    public var meetings: [LibraryMeeting]
}

public enum Library {
    /// Newest day first, newest meeting first within a day.
    public static func days(_ meetings: [LibraryMeeting], calendar: Calendar) -> [LibraryDay] {
        var days: [LibraryDay] = []
        for meeting in meetings.sorted(by: { $0.record.startedAt > $1.record.startedAt }) {
            let start = calendar.startOfDay(for: meeting.record.startedAt)
            if days.last?.start == start {
                days[days.count - 1].meetings.append(meeting)
            } else {
                days.append(LibraryDay(start: start, meetings: [meeting]))
            }
        }
        return days
    }

    /// "Today · Fri, Oct 23", "Yesterday · Thu, Oct 22", or the date alone.
    public static func dayLabel(_ day: Date, now: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let date = day.formatted(style.weekday(.abbreviated).month(.abbreviated).day())
        let today = calendar.startOfDay(for: now)
        if calendar.isDate(day, inSameDayAs: today) { return "Today · \(date)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday · \(date)"
        }
        return date
    }

    /// The page head's meta line. A meeting still recording has no end, so it adds no time yet.
    public static func metaLine(_ meetings: [LibraryMeeting]) -> String {
        let seconds = meetings.compactMap { meeting in
            meeting.record.endedAt.map { max(0, $0.timeIntervalSince(meeting.record.startedAt)) }
        }.reduce(0, +)
        let minutes = Int(seconds / 60)
        let recorded = minutes < 60 ? "\(minutes)m"
            : minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
        return "\(count(meetings.count)) · \(recorded) recorded"
    }

    public static func footer(count: Int) -> String {
        "\(Self.count(count)) · on this Mac"
    }

    private static func count(_ meetings: Int) -> String {
        meetings == 1 ? "1 meeting" : "\(meetings) meetings"
    }
}

extension HistoryStore {
    /// The dictation a search result opens.
    public func dictationRecord(id: String) -> DictationRecord? {
        try? queue.read { db in try DictationRecord.fetchOne(db, key: id) }
    }

    /// Delete meeting: the folder, then the row, whose segments and notes cascade. If the
    /// folder cannot go, nothing changes; a row whose folder is gone is pruned at the next launch.
    public func deleteMeeting(id: String) throws {
        guard let record = try meetingRecord(id: id) else { return }
        let folder = URL(fileURLWithPath: record.folder, isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        _ = try queue.write { db in try MeetingRecord.deleteOne(db, key: id) }
    }

    /// Every meeting row, newest first. Items are counted by `itemsNeedingReview`, as the workspace prompt counts them.
    /// ponytail: decodes every enhanced note per reload; add a count column if libraries reach thousands of meetings.
    public func libraryMeetings() -> [LibraryMeeting] {
        do {
            return try queue.read { db in
                var pending: [String: Int] = [:]
                for row in try Row.fetchAll(db, sql: "SELECT * FROM enhanced_note") {
                    // The workspace opens a note this build cannot read as none, so it lists as never enhanced.
                    if let note = try? EnhancedNoteRecord(row: row) { pending[note.meetingId] = note.itemsNeedingReview }
                }
                return try MeetingRecord.order(Column("startedAt").desc).fetchAll(db).map {
                    LibraryMeeting(record: $0, itemsNeedingReview: pending[$0.id])
                }
            }
        } catch {
            Log.history.error("library query failed: \(error)")
            return []
        }
    }
}
