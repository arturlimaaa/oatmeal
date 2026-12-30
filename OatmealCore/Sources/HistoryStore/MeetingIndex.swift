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

/// One `meeting` row. The folder's meta.json is the source of truth; this row is
/// its index and is rebuilt from the folder at launch.
public struct MeetingRecord: Codable, Equatable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "meeting"

    public var id: String
    public var folder: String
    public var startedAt: Date
    public var endedAt: Date?
    public var status: String
    public var title: String
    public var locale: String
    public var origin: String
    public var meStatus: String
    public var themStatus: String
    public var keepAudio: Bool
    public var errorCode: String?
    public var errorMessage: String?
    public var calendarEventID: String?
    public var calendarTitle: String?
    public var calendarStart: Date?
    public var calendarEnd: Date?
    public var calendarAttendees: [String]?
}

/// One meeting's rows as its folder holds them, for the launch reindex.
struct MeetingRows {
    var meeting: MeetingRecord
    var segments: [SegmentRecord]
    var note: NoteRecord?
    var enhanced: EnhancedNoteRecord?
}

/// One final segment. Only finals are stored, so there is no `isFinal` column.
public struct SegmentRecord: Codable, Equatable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "segment"

    public var meetingId: String
    public var channel: String
    public var startSeconds: Double
    public var endSeconds: Double
    public var text: String
    public var engineID: String
    public var confidence: Double?
}

/// The typed notes, as the user wrote them. The folder's notes.md is the source of truth.
public struct NoteRecord: Codable, Equatable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "note"

    public var meetingId: String
    public var body: String
    public var updatedAt: Date

    public init(meetingId: String, body: String, updatedAt: Date) {
        self.meetingId = meetingId
        self.body = body
        self.updatedAt = updatedAt
    }
}

/// One paragraph or list item of an enhanced note (PRD 03 R15). Editing it makes it user text.
public struct NoteBlock: Codable, Equatable, Sendable {
    public enum Section: String, Codable, Sendable {
        case title, summary, decisions, actionItems, openQuestions
    }

    public enum Author: String, Codable, Sendable {
        case ai, user
    }

    public enum Review: String, Codable, Sendable {
        case needsReview, accepted, dismissed
    }

    /// What a decision or action item was drawn from, kept as text and times because recovery
    /// and reindex replace segment rows.
    public enum Source: Codable, Equatable, Sendable {
        /// One final segment: its channel raw value, meeting-relative times and exact text.
        case transcript(channel: String, startSeconds: Double, endSeconds: Double, text: String)
        /// Words from the typed notes, exactly as they stand in notes.md.
        case typedNotes(excerpt: String)
    }

    public var section: Section
    public var text: String
    public var author: Author
    /// Set only on decisions and action items, the claims the user reviews one by one.
    public private(set) var review: Review?
    /// Only on decisions and action items whose citation checked out. An edit keeps it as the original source.
    public private(set) var source: Source?

    /// A decision or action item starts needing review, so an acceptance is always the user's.
    public init(section: Section, text: String, author: Author, source: Source? = nil) {
        self.section = section
        self.text = text
        self.author = author
        review = [.decisions, .actionItems].contains(section) ? .needsReview : nil
        self.source = review == nil ? nil : source
    }

    /// A note saved before review existed has no review key, so its items decode as needing review.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A source this build cannot read drops to none, so the note itself still opens.
        self.init(
            section: try container.decode(Section.self, forKey: .section), text: try container.decode(String.self, forKey: .text),
            author: try container.decode(Author.self, forKey: .author),
            source: try? container.decodeIfPresent(Source.self, forKey: .source))
        if review != nil { review = try container.decodeIfPresent(Review.self, forKey: .review) ?? .needsReview }
    }

    public mutating func accept() {
        if review != nil { review = .accepted }
    }

    /// A dismissed item leaves the active note, Copy note and search; Restore returns it to review.
    public mutating func dismiss() {
        if review != nil { review = .dismissed }
    }

    public mutating func restore() {
        if review == .dismissed { review = .needsReview }
    }

    /// New wording needs review again, so an earlier acceptance never covers it.
    public mutating func edit(to text: String) {
        self.text = text
        author = .user
        if review != nil { review = .needsReview }
    }
}

extension NoteBlock.Source {
    /// The stored final this source still names, or nil once a re-transcription reworded, moved or removed it,
    /// or put a second line at its start. The transcript jump finds a line by channel and start, so a
    /// source resolves only when exactly one line has both, and that line has the cited end and text.
    /// A typed-notes source names no line, so it never resolves here; `excerptRange(in:)` places it.
    public func segment(in segments: [SegmentRecord]) -> SegmentRecord? {
        switch self {
        case let .transcript(channel, startSeconds, endSeconds, text):
            let starting = segments.filter { $0.channel == channel && abs($0.startSeconds - startSeconds) < 0.001 }
            guard starting.count == 1, let line = starting.first, line.text == text, abs(line.endSeconds - endSeconds) < 0.001
            else { return nil }
            return line
        case .typedNotes:
            return nil
        }
    }
}

/// The current enhanced note of a meeting. The folder's enhanced.json holds the same value.
public struct EnhancedNoteRecord: Codable, Equatable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "enhanced_note"

    public var meetingId: String
    public var promptTemplateVersion: String
    public var providerID: String
    public var model: String
    public var createdAt: Date
    public var inputTokens: Int?
    public var outputTokens: Int?
    /// Meeting-relative seconds of transcript the call covered.
    public var coveredUntil: Double
    public var blocks: [NoteBlock] {
        didSet { plainText = Self.plainText(blocks) }
    }
    /// Derived from `blocks` on every change, for search.
    public private(set) var plainText: String

    public init(
        meetingId: String, promptTemplateVersion: String, providerID: String, model: String, createdAt: Date,
        inputTokens: Int?, outputTokens: Int?, coveredUntil: Double, blocks: [NoteBlock]
    ) {
        self.meetingId = meetingId
        self.promptTemplateVersion = promptTemplateVersion
        self.providerID = providerID
        self.model = model
        self.createdAt = createdAt
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.coveredUntil = coveredUntil
        self.blocks = blocks
        self.plainText = Self.plainText(blocks)
    }

    public var itemsNeedingReview: Int { blocks.count { $0.review == .needsReview } }

    /// A dismissed item stays in `blocks` for Restore, but search must not revive it.
    static func plainText(_ blocks: [NoteBlock]) -> String {
        blocks.filter { $0.review != .dismissed }.map(\.text).joined(separator: "\n")
    }

    /// Atomic, so a kill leaves the previous note or this one, never half of each.
    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public static func read(from url: URL) -> EnhancedNoteRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var note = try? decoder.decode(Self.self, from: data) else { return nil }
        // The file's plainText is derived; rebuilt from the blocks, search never revives a dismissed item.
        note.plainText = Self.plainText(note.blocks)
        return note
    }
}

extension HistoryStore {
    /// The architecture doc's v4 schema (section 7.3). The calendar link is columns on
    /// `meeting`, because a meeting links to at most one event.
    static func createMeetingTables(_ db: Database) throws {
        try db.create(table: "meeting") { t in
            t.primaryKey("id", .text)
            t.column("folder", .text).notNull()
            t.column("startedAt", .datetime).notNull().indexed()
            t.column("endedAt", .datetime)
            t.column("status", .text).notNull().indexed()
            t.column("title", .text).notNull()
            t.column("locale", .text).notNull()
            t.column("origin", .text).notNull()
            t.column("meStatus", .text).notNull()
            t.column("themStatus", .text).notNull()
            t.column("keepAudio", .boolean).notNull().defaults(to: false)
            t.column("errorCode", .text)
            t.column("errorMessage", .text)
            t.column("calendarEventID", .text)
            t.column("calendarTitle", .text)
            t.column("calendarStart", .datetime)
            t.column("calendarEnd", .datetime)
            t.column("calendarAttendees", .jsonText)
        }
        try db.create(table: "segment") { t in
            t.autoIncrementedPrimaryKey("id")
            t.belongsTo("meeting", onDelete: .cascade).notNull()
            t.column("channel", .text).notNull()
            t.column("startSeconds", .double).notNull()
            t.column("endSeconds", .double).notNull()
            t.column("text", .text).notNull()
            t.column("engineID", .text).notNull()
            t.column("confidence", .double)
        }
        try db.create(index: "segment_on_meeting_start", on: "segment", columns: ["meetingId", "startSeconds"])
        try db.create(table: "note") { t in
            t.autoIncrementedPrimaryKey("id")
            t.belongsTo("meeting", onDelete: .cascade).notNull().unique()
            t.column("body", .text).notNull()
            t.column("updatedAt", .datetime).notNull()
        }
        try db.create(table: "enhanced_note") { t in
            t.autoIncrementedPrimaryKey("id")
            t.belongsTo("meeting", onDelete: .cascade).notNull().unique()
            t.column("promptTemplateVersion", .text).notNull()
            t.column("providerID", .text).notNull()
            t.column("model", .text).notNull()
            t.column("createdAt", .datetime).notNull()
            t.column("inputTokens", .integer)
            t.column("outputTokens", .integer)
            t.column("coveredUntil", .double).notNull()
            t.column("blocks", .jsonText).notNull()
            t.column("plainText", .text).notNull()
        }
    }

    public func upsertMeeting(_ record: MeetingRecord) throws {
        try queue.write { db in try record.save(db) }
    }

    public func insertSegment(_ record: SegmentRecord) throws {
        try queue.write { db in try record.insert(db) }
    }

    /// Rebuilds one meeting's segment rows from its folder in one transaction.
    public func replaceSegments(of meetingID: String, with records: [SegmentRecord]) throws {
        try queue.write { db in try Self.replaceSegments(of: meetingID, with: records, in: db) }
    }

    /// Rebuilds one meeting's rows from `read`, which runs inside the write and gets its connection. A delete, rename
    /// or notes edit made meanwhile writes its file before the read or its row after the commit, so it is never
    /// reverted. Nil, a folder that is gone, writes nothing.
    func reindexMeeting(_ read: (Database) -> MeetingRows?) throws {
        let announce = try queue.write { db -> Bool in
            guard let rows = read(db) else { return false }
            try rows.meeting.save(db)
            try Self.replaceSegments(of: rows.meeting.id, with: rows.segments, in: db)
            try rows.note?.upsert(db)
            return try rows.enhanced.map { try Self.upsert($0, in: db) } ?? false
        }
        if announce { Self.notifyChanged() }
    }

    private static func replaceSegments(of meetingID: String, with records: [SegmentRecord], in db: Database) throws {
        try SegmentRecord.filter(Column("meetingId") == meetingID).deleteAll(db)
        for record in records { try record.insert(db) }
    }

    /// Drops rows of meetings whose folders are gone; segments cascade.
    public func deleteMeetings(notIn ids: Set<String>) throws {
        try queue.write { db in
            _ = try MeetingRecord.filter(!ids.contains(Column("id"))).deleteAll(db)
        }
    }

    /// One row per meeting; the rowid stays stable across updates for search.
    public func upsertNote(_ record: NoteRecord) throws {
        try queue.write { db in try record.upsert(db) }
    }

    /// Announced when the pending count changes, all the Unreviewed list reads, so typing in an item reloads nothing.
    public func upsertEnhancedNote(_ record: EnhancedNoteRecord) throws {
        if try queue.write({ db in try Self.upsert(record, in: db) }) { Self.notifyChanged() }
    }

    /// True when the pending count changed.
    private static func upsert(_ record: EnhancedNoteRecord, in db: Database) throws -> Bool {
        // An unreadable previous row counts as none, so replacing it is announced.
        let before = try? EnhancedNoteRecord.filter(Column("meetingId") == record.meetingId).fetchOne(db)
        try record.upsert(db)
        return before?.itemsNeedingReview != record.itemsNeedingReview
    }

    public func noteRecord(meetingID: String) throws -> NoteRecord? {
        try queue.read { db in try NoteRecord.filter(Column("meetingId") == meetingID).fetchOne(db) }
    }

    public func enhancedNoteRecord(meetingID: String) throws -> EnhancedNoteRecord? {
        try queue.read { db in try EnhancedNoteRecord.filter(Column("meetingId") == meetingID).fetchOne(db) }
    }

    public func meetingRecord(id: String) throws -> MeetingRecord? {
        try queue.read { db in try MeetingRecord.fetchOne(db, key: id) }
    }

    /// In transcript order: by start, Me first on ties.
    public func segmentRecords(of meetingID: String) throws -> [SegmentRecord] {
        try queue.read { db in
            try SegmentRecord
                .filter(Column("meetingId") == meetingID)
                .order(Column("startSeconds"), Column("channel"))
                .fetchAll(db)
        }
    }
}
