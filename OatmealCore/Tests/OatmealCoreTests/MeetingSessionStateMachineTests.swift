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

final class MeetingSessionStateMachineTests: XCTestCase {
    private let states: [(String, MeetingState)] = [
        ("idle", .idle), ("armed", .armed), ("recording", .recording), ("finalizing", .finalizing),
        ("done", .done), ("failedStart", .failed(.couldNotStart("x"))),
        ("failedTranscription", .failed(.transcription("x"))), ("failedInterrupted", .failed(.interrupted)),
    ]
    private let events: [(String, MeetingEvent)] = [
        ("start", .start), ("meOpened", .meOpened), ("startFailed", .startFailed("no mic")),
        ("stop", .stop(.manual)), ("finalized", .finalized(unfinished: [:])),
        ("finalizedWithGap", .finalized(unfinished: [.them: "engine failed"])), ("retry", .retry),
        ("resumeAfterCrash", .resumeAfterCrash), ("abandonAfterCrash", .abandonAfterCrash), ("deleted", .deleted),
    ]

    func testOnlyTheDiagramTransitionsApply() {
        let applied = states.flatMap { state in
            events.compactMap { event in
                MeetingStateMachine.next(state.1, on: event.1).map { "\(state.0) + \(event.0) -> \(name(of: $0))" }
            }
        }

        XCTAssertEqual(applied, [
            "idle + start -> armed",
            "armed + meOpened -> recording",
            "armed + startFailed -> failedStart",
            "armed + stop -> finalizing",
            "armed + resumeAfterCrash -> finalizing",
            "armed + abandonAfterCrash -> failedInterrupted",
            "recording + stop -> finalizing",
            "recording + resumeAfterCrash -> finalizing",
            "recording + abandonAfterCrash -> failedInterrupted",
            "finalizing + finalized -> done",
            "finalizing + finalizedWithGap -> failedTranscription",
            "finalizing + resumeAfterCrash -> finalizing",
            "finalizing + abandonAfterCrash -> failedInterrupted",
            "done + start -> armed",
            "done + deleted -> idle",
            "failedStart + start -> armed",
            "failedStart + deleted -> idle",
            "failedTranscription + start -> armed",
            "failedTranscription + retry -> finalizing",
            "failedTranscription + deleted -> idle",
            "failedInterrupted + start -> armed",
            "failedInterrupted + retry -> finalizing",
            "failedInterrupted + deleted -> idle",
        ])
    }

    func testEveryStopReasonFinalizesARecording() {
        let next = StopReason.allCases.map { MeetingStateMachine.next(.recording, on: .stop($0)) }

        XCTAssertEqual(next, Array(repeating: .finalizing, count: StopReason.allCases.count))
    }

    func testDoneIsNeverReachedWithAChannelLeftUnfinished() {
        let next = MeetingStateMachine.next(.finalizing, on: .finalized(unfinished: [.them: "engine failed", .me: "no model"]))

        XCTAssertEqual(next, .failed(.transcription("Me: no model; Them: engine failed")))
    }

    func testFailedStartCarriesTheReason() {
        let next = MeetingStateMachine.next(.armed, on: .startFailed("The microphone delivered no audio."))

        XCTAssertEqual(next, .failed(.couldNotStart("The microphone delivered no audio.")))
    }

    private func name(of state: MeetingState) -> String {
        switch state {
        case .idle: return "idle"
        case .armed: return "armed"
        case .recording: return "recording"
        case .finalizing: return "finalizing"
        case .done: return "done"
        case .failed(.couldNotStart): return "failedStart"
        case .failed(.transcription): return "failedTranscription"
        case .failed(.interrupted): return "failedInterrupted"
        }
    }
}

final class ChannelClockTests: XCTestCase {
    func testContinuousAudioKeepsOneAnchor() {
        var clock = ChannelClock()

        for i in 0..<10 { _ = clock.advance(frames: 1_600, sampleRate: 16_000, capturedAt: 2.0 + Double(i) / 10) }

        XCTAssertEqual(clock.anchors, [ClockAnchor(stream: 0, meeting: 2.0)])
    }

    /// A rebuild drops audio; frame counting alone would put later words too early.
    func testDroppedAudioStartsAnAnchorSoLaterAudioKeepsItsTime() {
        var clock = ChannelClock()
        for i in 0..<3 { _ = clock.advance(frames: 4_000, sampleRate: 16_000, capturedAt: Double(i) / 4) }

        let anchored = clock.advance(frames: 4_000, sampleRate: 16_000, capturedAt: 1.75)

        XCTAssertEqual(
            [anchored ? 1 : 0, clock.meetingTime(1.0), clock.streamTime(2.0), clock.meetingTime(0.5)],
            [1, 2.0, 1.0, 0.5])
    }
}

final class MeetingTranscriptTests: XCTestCase {
    private func segment(_ channel: Channel, _ start: Double, _ end: Double, _ text: String) -> MeetingSegment {
        MeetingSegment(channel: channel, start: start, end: end, text: text, engineID: .appleSpeech, confidence: nil)
    }

    func testFinalsOrderByStartWithMeFirstOnTies() {
        var transcript = MeetingTranscript()

        transcript.addFinal(segment(.them, 1, 2, "them at one"))
        transcript.addFinal(segment(.me, 1, 2, "me at one"))
        transcript.addFinal(segment(.me, 0.5, 1, "me first"))

        XCTAssertEqual(transcript.finals.map(\.text), ["me first", "me at one", "them at one"])
    }

    func testVolatileIsReplacedInPlaceAndClearedByItsFinal() {
        var transcript = MeetingTranscript()
        transcript.setVolatile(segment(.me, 0, 1, "hel"))
        transcript.setVolatile(segment(.me, 0, 1.5, "hello the"))
        transcript.setVolatile(segment(.them, 0.2, 1, "yes"))

        transcript.addFinal(segment(.me, 0, 1.6, "hello there"))

        XCTAssertEqual(transcript.rows.map { "\($0.isFinal ? "final" : "volatile"): \($0.segment.text)" },
                       ["final: hello there", "volatile: yes"])
    }
}

final class MeetingMigrationTests: XCTestCase {
    func testMigrationCreatesTheMeetingTables() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingMigration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))

        let columns = try store.queue.read { db in
            try ["meeting", "segment", "note", "enhanced_note"].map { table in
                try db.columns(in: table).map(\.name).joined(separator: ",")
            }
        }

        XCTAssertEqual(columns, [
            "id,folder,startedAt,endedAt,status,title,locale,origin,meStatus,themStatus,keepAudio,errorCode,errorMessage,"
                + "calendarEventID,calendarTitle,calendarStart,calendarEnd,calendarAttendees",
            "id,meetingId,channel,startSeconds,endSeconds,text,engineID,confidence",
            "id,meetingId,body,updatedAt",
            "id,meetingId,promptTemplateVersion,providerID,model,createdAt,inputTokens,outputTokens,coveredUntil,blocks,plainText",
        ])
    }

    func testDeletingAMeetingDeletesItsSegments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingMigration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let meta = MeetingMeta(id: UUID(), startedAt: Date(), title: "t", locale: "en-US", keepAudio: false)
        try store.upsertMeeting(meta.record(folder: root))
        try store.insertSegment(SegmentRecord(
            meetingId: meta.id.uuidString, channel: "me", startSeconds: 0, endSeconds: 1, text: "hi", engineID: "appleSpeech"))

        try store.deleteMeetings(notIn: [])

        XCTAssertEqual(try store.segmentRecords(of: meta.id.uuidString), [])
    }
}
