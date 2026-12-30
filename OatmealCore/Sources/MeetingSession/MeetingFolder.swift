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

extension Channel: CodingKeyRepresentable {}

public enum MeetingOrigin: String, Codable, Sendable {
    case manual
    case calendar
    case micInUse
}

/// Health of one channel, stored as `meStatus` and `themStatus`.
public enum ChannelStatus: String, Codable, Sendable {
    case ok
    /// No capture exists for this channel, so the meeting records the other one only.
    case unavailable
    /// The capture stopped mid-meeting. Audio up to the failure is kept.
    case audioFailed
    /// The live transcript failed. Finalizing transcribes the rest from the CAF.
    case transcriptPaused
}

/// Where a channel's stream time (frames fed) sits on the meeting timeline. A
/// channel gets one at its first buffer and one after every discontinuity, so
/// every anchor after the first is a gap marker.
public struct ClockAnchor: Codable, Equatable, Sendable {
    public var stream: Double
    public var meeting: Double
}

/// meta.json: the source of truth for a meeting. The `meeting` row is rebuilt from it.
public struct MeetingMeta: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case armed, recording, finalizing, done, failed
    }

    public var id: UUID
    public var startedAt: Date
    public var endedAt: Date?
    public private(set) var status: Status
    public var title: String
    /// True once the user typed the title, which then always wins. Absent from older meta.json.
    public internal(set) var titleEdited: Bool?
    public var locale: String
    public var origin: MeetingOrigin
    public var meStatus: ChannelStatus
    public var themStatus: ChannelStatus
    public var keepAudio: Bool
    public var stopReason: StopReason?
    /// The calendar event this meeting was started from, if any.
    public var calendar: CalendarEventSnapshot?
    public private(set) var errorCode: String?
    public private(set) var errorMessage: String?
    public var anchors: [Channel: [ClockAnchor]]

    init(id: UUID, startedAt: Date, title: String, locale: String, keepAudio: Bool) {
        self.id = id
        self.startedAt = startedAt
        self.status = .armed
        self.title = title
        self.locale = locale
        self.origin = .manual
        self.meStatus = .ok
        self.themStatus = .ok
        self.keepAudio = keepAudio
        self.anchors = [:]
    }

    /// The title of a meeting with no given title, until enhancement names it (owner decision 20).
    /// Owner decision 20: the model's title replaces only the "Meeting <date> <time>"
    /// placeholder of a meeting with no event that the user never renamed.
    public func acceptsModelTitle(_ title: String) -> Bool {
        titleEdited != true && calendar == nil && self.title == Self.defaultTitle(startedAt: startedAt)
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A title the user typed, trimmed. A blank one changes nothing.
    @discardableResult
    public mutating func rename(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        self.title = trimmed
        titleEdited = true
        return true
    }

    static func defaultTitle(startedAt: Date) -> String {
        "Meeting \(startedAt.formatted(date: .abbreviated, time: .shortened))"
    }

    /// A folder is never `idle`, so recording `.idle` changes nothing.
    public var state: MeetingState { Self.state(status, errorCode: errorCode, errorMessage: errorMessage) }

    static func state(_ status: Status, errorCode: String?, errorMessage: String?) -> MeetingState {
        switch status {
        case .armed: return .armed
        case .recording: return .recording
        case .finalizing: return .finalizing
        case .done: return .done
        case .failed:
            switch errorCode {
            case "could_not_start": return .failed(.couldNotStart(errorMessage ?? ""))
            case "interrupted": return .failed(.interrupted)
            default: return .failed(.transcription(errorMessage ?? ""))
            }
        }
    }

    mutating func record(_ state: MeetingState) {
        errorCode = nil
        errorMessage = nil
        switch state {
        case .idle: return
        case .armed: status = .armed
        case .recording: status = .recording
        case .finalizing: status = .finalizing
        case .done: status = .done
        case .failed(let failure):
            status = .failed
            switch failure {
            case .couldNotStart(let message):
                (errorCode, errorMessage) = ("could_not_start", message)
            case .transcription(let message):
                (errorCode, errorMessage) = ("transcription", message)
            case .interrupted:
                (errorCode, errorMessage) = ("interrupted", "Oatmeal quit unexpectedly during this meeting.")
            }
        }
    }

    func record(folder: URL) -> MeetingRecord {
        MeetingRecord(
            id: id.uuidString, folder: folder.path, startedAt: startedAt, endedAt: endedAt,
            status: status.rawValue, title: title, locale: locale, origin: origin.rawValue,
            meStatus: meStatus.rawValue, themStatus: themStatus.rawValue, keepAudio: keepAudio,
            errorCode: errorCode, errorMessage: errorMessage, calendarEventID: calendar?.id,
            calendarTitle: calendar?.title, calendarStart: calendar?.start, calendarEnd: calendar?.end,
            calendarAttendees: calendar?.attendeeNames)
    }
}

extension MeetingRecord {
    /// The stored state, which the workspace shows for a meeting the coordinator does not hold.
    /// Nil for a status this build can't read.
    public var state: MeetingState? {
        MeetingMeta.Status(rawValue: status).map { MeetingMeta.state($0, errorCode: errorCode, errorMessage: errorMessage) }
    }
}

/// One line of segments.jsonl: a final segment on the meeting timeline.
public struct MeetingSegment: Codable, Equatable, Sendable {
    public var channel: Channel
    /// Seconds from the meeting's first Me buffer.
    public var start: Double
    public var end: Double
    public var text: String
    public var engineID: EngineID
    public var confidence: Double?

    func record(meetingID: UUID) -> SegmentRecord {
        SegmentRecord(
            meetingId: meetingID.uuidString, channel: channel.rawValue, startSeconds: start,
            endSeconds: end, text: text, engineID: engineID.rawValue, confidence: confidence)
    }

    /// Transcript order: by start time, Me first on ties (PRD 02 R9).
    static func precedes(_ a: MeetingSegment, _ b: MeetingSegment) -> Bool {
        a.start != b.start ? a.start < b.start : (a.channel == .me && b.channel == .them)
    }
}

/// A meeting's folder on disk: meta.json, segments.jsonl and one CAF per channel.
/// notes.md and enhanced.json belong to the notes lane and are written only on edit.
struct MeetingFolder: Sendable {
    let url: URL

    var metaURL: URL { url.appendingPathComponent("meta.json") }
    var segmentsURL: URL { url.appendingPathComponent("segments.jsonl") }
    func audio(_ channel: Channel) -> URL { url.appendingPathComponent("\(channel.rawValue).caf") }

    static func list(in root: URL) -> [MeetingFolder] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return urls.filter(\.hasDirectoryPath).map(MeetingFolder.init)
    }

    /// Folders whose meta.json decodes, oldest first.
    static func all(in root: URL) -> [(MeetingFolder, MeetingMeta)] {
        list(in: root).compactMap { folder in folder.readMeta().map { (folder, $0) } }.sorted { $0.1.startedAt < $1.1.startedAt }
    }

    /// The index rows for `meta`'s meeting, from this folder's files as they are now.
    func rows(_ meta: MeetingMeta) -> MeetingRows {
        let notes = FileLayout.typedNotes(in: url)
        let updatedAt = (try? notes.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return MeetingRows(
            meeting: meta.record(folder: url),
            segments: readSegments().map { $0.record(meetingID: meta.id) },
            note: (try? String(contentsOf: notes, encoding: .utf8)).map {
                NoteRecord(meetingId: meta.id.uuidString, body: $0, updatedAt: updatedAt ?? Date())
            },
            enhanced: EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: url)))
    }

    func writeMeta(_ meta: MeetingMeta) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(meta).write(to: metaURL, options: .atomic)
    }

    func readMeta() -> MeetingMeta? {
        guard let data = try? Data(contentsOf: metaURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MeetingMeta.self, from: data)
    }

    /// One line per final, appended, so a kill loses at most the line being written.
    func append(_ segment: MeetingSegment) throws {
        let newline = UInt8(ascii: "\n")
        var line = try JSONEncoder().encode(segment)
        line.append(newline)
        if !FileManager.default.fileExists(atPath: segmentsURL.path) {
            try Data().write(to: segmentsURL)
        }
        let handle = try FileHandle(forUpdating: segmentsURL)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        // A kill mid-append leaves a line with no newline; end it, or this line joins it and is lost.
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1)?.first != newline { line.insert(newline, at: 0) }
        }
        try handle.write(contentsOf: line)
    }

    /// Replaces every line, as when a channel's transcript starts over in another language.
    func writeSegments(_ segments: [MeetingSegment]) throws {
        let encoder = JSONEncoder()
        let lines = try segments.map { try encoder.encode($0) + Data("\n".utf8) }
        try Data(lines.joined()).write(to: segmentsURL, options: .atomic)
    }

    /// Skips a line torn by a kill mid-write.
    func readSegments() -> [MeetingSegment] {
        guard let data = try? Data(contentsOf: segmentsURL) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(MeetingSegment.self, from: $0) }
    }

    func deleteAudio() {
        for channel in [Channel.me, .them] {
            try? FileManager.default.removeItem(at: audio(channel))
        }
    }
}
