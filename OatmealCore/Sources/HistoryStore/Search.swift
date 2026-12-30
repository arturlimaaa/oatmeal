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

/// One search result: a final transcript segment, a meeting's notes, or a dictation (PRD 06).
public struct SearchHit: Equatable, Sendable {
    public enum Source: String, Sendable {
        case transcript
        /// The meeting's typed notes.
        case note
        case enhancedNote
        case dictation
    }

    /// Around each match in `snippet`. Control characters, so no transcript contains them.
    public static let matchStart = "\u{2}"
    public static let matchEnd = "\u{3}"

    public let source: Source
    /// The meeting's id, or the dictation's id for a dictation hit.
    public let id: String
    /// Up to 12 tokens around the matches.
    public let snippet: String
    /// Transcript hits only: where the segment starts on the meeting timeline, and its channel.
    public let startSeconds: Double?
    public let channel: String?
}

extension HistoryStore {
    /// Every token must match as a prefix, accents ignored. Input that yields no
    /// token returns nothing, and raw input never reaches MATCH.
    public func search(_ query: String, limit: Int = 50) -> [SearchHit] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: query) else { return [] }
        // ponytail: cross-table bm25 is approximate; move to one contentless table with a kind column if fixture ordering proves wrong.
        let sql = """
            SELECT 'transcript' AS source, segment.meetingId AS id, segment.startSeconds, segment.channel,
                   snippet(segment_ft, -1, :start, :end, '…', 12) AS snippet, bm25(segment_ft) AS score
            FROM segment_ft JOIN segment ON segment.id = segment_ft.rowid
            WHERE segment_ft MATCH :pattern
            UNION ALL
            SELECT 'note', note.meetingId, NULL, NULL,
                   snippet(note_ft, -1, :start, :end, '…', 12), bm25(note_ft)
            FROM note_ft JOIN note ON note.id = note_ft.rowid
            WHERE note_ft MATCH :pattern
            UNION ALL
            SELECT 'enhancedNote', enhanced_note.meetingId, NULL, NULL,
                   snippet(enhanced_note_ft, -1, :start, :end, '…', 12), bm25(enhanced_note_ft)
            FROM enhanced_note_ft JOIN enhanced_note ON enhanced_note.id = enhanced_note_ft.rowid
            WHERE enhanced_note_ft MATCH :pattern
            UNION ALL
            SELECT 'dictation', shown.id, NULL, NULL,
                   snippet(dictation_ft, -1, :start, :end, '…', 12), bm25(dictation_ft)
            FROM dictation_ft JOIN (SELECT rowid AS rid, id FROM dictation WHERE \(Self.visibleDictations)) AS shown
                ON shown.rid = dictation_ft.rowid
            WHERE dictation_ft MATCH :pattern
            ORDER BY score, source, id, startSeconds
            LIMIT :limit
            """
        let arguments: StatementArguments = [
            "pattern": pattern, "start": SearchHit.matchStart, "end": SearchHit.matchEnd, "limit": limit,
        ]
        do {
            return try queue.read { db in
                try Row.fetchAll(db, sql: sql, arguments: arguments).map { row in
                    SearchHit(
                        source: SearchHit.Source(rawValue: row["source"]) ?? .dictation, id: row["id"],
                        snippet: row["snippet"], startSeconds: row["startSeconds"], channel: row["channel"])
                }
            }
        } catch {
            Log.history.error("search failed: \(error)")
            return []
        }
    }

    /// External-content FTS5 tables kept in sync by triggers, so every writer
    /// updates the index (PRD 06 R1). GRDB indexes existing rows on creation.
    /// `dictation` keys on a TEXT id, so its rowids can move: never VACUUM
    /// without then running `INSERT INTO dictation_ft(dictation_ft) VALUES('rebuild')`.
    static func createSearchIndex(_ db: Database) throws {
        try db.create(virtualTable: "dictation_ft", using: FTS5()) { t in
            t.synchronize(withTable: DictationRecord.databaseTableName)
            t.tokenizer = .unicode61(diacritics: .remove)
            t.column("rawTranscript")
            t.column("cleanedTranscript")
            t.column("targetAppName")
        }
        try db.create(virtualTable: "segment_ft", using: FTS5()) { t in
            t.synchronize(withTable: SegmentRecord.databaseTableName)
            t.tokenizer = .unicode61(diacritics: .remove)
            t.column("text")
        }
        try db.create(virtualTable: "note_ft", using: FTS5()) { t in
            t.synchronize(withTable: "note")
            t.tokenizer = .unicode61(diacritics: .remove)
            t.column("body")
        }
        try db.create(virtualTable: "enhanced_note_ft", using: FTS5()) { t in
            t.synchronize(withTable: "enhanced_note")
            t.tokenizer = .unicode61(diacritics: .remove)
            t.column("plainText")
        }
    }
}

public extension SearchHit.Source {
    /// What a result calls its source (PRD 06 R5).
    var label: String {
        switch self {
        case .transcript: "Transcript"
        case .note: "Your notes"
        case .enhancedNote: "Enhanced note"
        case .dictation: "Dictation"
        }
    }
}

public extension SearchHit {
    /// A run of `snippet`, highlighted when it is a match.
    struct SnippetPart: Equatable, Sendable {
        public var text: String
        public var isMatch: Bool
    }

    /// `snippet` split at its match markers.
    var snippetParts: [SnippetPart] {
        var parts: [SnippetPart] = []
        var run = ""
        var isMatch = false
        for character in snippet {
            let marker = String(character)
            guard marker == Self.matchStart || marker == Self.matchEnd else {
                run.append(character)
                continue
            }
            if !run.isEmpty { parts.append(SnippetPart(text: run, isMatch: isMatch)) }
            run = ""
            isMatch = marker == Self.matchStart
        }
        if !run.isEmpty { parts.append(SnippetPart(text: run, isMatch: isMatch)) }
        return parts
    }
}

/// The hits for one meeting or one dictation, which is what a result opens.
public struct SearchResultGroup: Equatable, Sendable {
    public enum Target: Hashable, Sendable {
        case meeting(String)
        case dictation(String)
    }

    public var target: Target
    public var hits: [SearchHit]

    /// Hits arrive ranked, so each group sits where its best hit did.
    public static func grouped(_ hits: [SearchHit]) -> [SearchResultGroup] {
        var groups: [SearchResultGroup] = []
        var positions: [Target: Int] = [:]
        for hit in hits {
            let target: Target = hit.source == .dictation ? .dictation(hit.id) : .meeting(hit.id)
            if let position = positions[target] {
                groups[position].hits.append(hit)
            } else {
                positions[target] = groups.count
                groups.append(SearchResultGroup(target: target, hits: [hit]))
            }
        }
        return groups
    }
}
