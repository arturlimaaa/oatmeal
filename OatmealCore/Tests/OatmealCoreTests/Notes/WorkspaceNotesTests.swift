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

/// The main window's notes column for any meeting, not only the one just recorded.
final class WorkspaceNotesTests: XCTestCase {
    /// A stored meeting yields the request the stop path builds from a live one.
    func testRequestFromAStoredMeetingCarriesItsLanguageEventSegmentsAndLength() {
        let start = Date(timeIntervalSince1970: 1_792_767_600)
        let meeting = MeetingRecord(
            id: "m", folder: "/tmp/m", startedAt: start, endedAt: start.addingTimeInterval(600), status: "done",
            title: "Planejamento", locale: "pt-BR", origin: "calendar", meStatus: "ok", themStatus: "ok", keepAudio: false,
            calendarTitle: "Planejamento", calendarAttendees: ["Ana", "Bruno"])
        let segments = [
            SegmentRecord(meetingId: "m", channel: "me", startSeconds: 1, endSeconds: 4, text: "Oi", engineID: "appleSpeech", confidence: nil),
            SegmentRecord(meetingId: "m", channel: "them", startSeconds: 5, endSeconds: 700, text: "Tchau", engineID: "appleSpeech", confidence: nil),
        ]

        let request = MeetingNotes.Request(meeting: meeting, segments: segments)

        XCTAssertEqual(request, MeetingNotes.Request(
            language: "pt-BR", event: EnhancementInput.Event(title: "Planejamento", attendees: ["Ana", "Bruno"]),
            segments: [
                EnhancementInput.Segment(channel: .me, startSeconds: 1, endSeconds: 4, text: "Oi"),
                EnhancementInput.Segment(channel: .them, startSeconds: 5, endSeconds: 700, text: "Tchau"),
            ],
            duration: 700))
    }

    /// A meeting reopened during "Writing notes…" gets the same notes, still enhancing, so Enhance
    /// stays off; an instance made elsewhere, like the stop path's, is returned for its meeting too.
    @MainActor
    func testReopenedMeetingSharesItsNotesWhileEnhancing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkspaceNotes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let id = UUID()
        try store.upsertMeeting(MeetingMeta(id: id, startedAt: Date(), title: "T", locale: "en-US", keepAudio: false).record(folder: root))
        let server = try FakeHTTPServer(reply: .hold(status: 500, body: "{}"))
        defer { server.stop() }
        let cache = MeetingNotesCache { meetingID, folder in
            MeetingNotes(
                meetingID: meetingID, folder: folder, store: store, provider: { .openAI },
                makeClient: { try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: server.url) })
        }
        let other = MeetingNotes(meetingID: UUID(), folder: root, store: store, makeClient: { _ in throw CancellationError() })
        cache.adopt(other)
        let first = cache.notes(for: id, folder: root)
        let enhancing = Task {
            await first.enhance(MeetingNotes.Request(
                language: "en-US", event: nil,
                segments: [EnhancementInput.Segment(channel: .me, startSeconds: 0, endSeconds: 1, text: "hi")], duration: 1))
        }
        try await eventually { server.requests.count == 1 }

        let reopened = cache.notes(for: id, folder: root)

        XCTAssertEqual(
            [reopened === first, reopened.status == .enhancing(.openAI), cache.notes(for: other.meetingID, folder: root) === other],
            [true, true, true])
        server.release()
        await enhancing.value
    }

    /// Show request for any meeting (PRD 03 R10): the request Enhance notes would send, built
    /// from the stored rows, with the key redacted.
    @MainActor
    func testRequestPreviewForAStoredMeetingRedactsTheKey() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkspaceNotes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let start = Date(timeIntervalSince1970: 1_792_767_600)
        let meeting = MeetingRecord(
            id: "m", folder: root.path, startedAt: start, endedAt: start.addingTimeInterval(60), status: "done",
            title: "T", locale: "pt-BR", origin: "manual", meStatus: "ok", themStatus: "ok", keepAudio: false)
        let segments = [SegmentRecord(meetingId: "m", channel: "them", startSeconds: 5, endSeconds: 9, text: "Tchau", engineID: "appleSpeech", confidence: nil)]
        let notes = MeetingNotes(
            meetingID: UUID(), folder: root, store: store, provider: { .openAI },
            makeClient: { try $0.makeClient(apiKey: "sk-secret", modelOverride: nil, baseURL: URL(string: "http://127.0.0.1:9")!) })

        let preview = try notes.requestPreview(for: MeetingNotes.Request(meeting: meeting, segments: segments))

        XCTAssertEqual([preview.contains("<redacted>"), preview.contains("sk-secret"), preview.contains("Tchau")], [true, false, true])
    }

    /// Copy note: the title, the sections in the note's order, then the typed notes.
    func testMarkdownPutsTheTitleSectionsAndTypedNotesInOrder() {
        let blocks = [
            NoteBlock(section: .title, text: "Planejamento", author: .ai),
            NoteBlock(section: .summary, text: "Revisamos o orçamento.", author: .ai),
            NoteBlock(section: .actionItems, text: "Ana: enviar a planilha", author: .user),
            NoteBlock(section: .decisions, text: "Lançamento em março", author: .ai),
        ]

        XCTAssertEqual(NoteBlock.markdown(blocks, typedNotes: "ligar para o Bruno\n"), """
            # Planejamento

            ## Summary
            - Revisamos o orçamento.

            ## Decisions
            - Lançamento em março

            ## Action items
            - Ana: enviar a planilha

            ## Your notes
            ligar para o Bruno
            """)
    }

    /// PRD 03 R12: only a note that left transcript lines out says how much, and a line starting exactly at
    /// `coveredUntil` is one it left out.
    func testCoverageNoticeOnlyWhenALineStartsAtOrAfterTheCut() {
        let start = Date(timeIntervalSince1970: 1_792_767_600)
        let meeting = MeetingRecord(
            id: "m", folder: "/tmp/m", startedAt: start, endedAt: start.addingTimeInterval(4_510), status: "done",
            title: "T", locale: "en-US", origin: "manual", meStatus: "ok", themStatus: "ok", keepAudio: false)
        let note = EnhancedNoteRecord(
            meetingId: "m", promptTemplateVersion: "2", providerID: "ollama", model: "m", createdAt: start,
            inputTokens: nil, outputTokens: nil, coveredUntil: 754, blocks: [NoteBlock(section: .title, text: "T", author: .ai)])
        let segment = { (start: Double, end: Double) in
            SegmentRecord(meetingId: "m", channel: "me", startSeconds: start, endSeconds: end, text: "x", engineID: "appleSpeech", confidence: nil)
        }

        XCTAssertEqual(
            [note.coverageNotice(meeting: meeting, segments: [segment(10, 700), segment(754, 760)]),
             note.coverageNotice(meeting: meeting, segments: [segment(10, 700), segment(740, 753.9)])],
            ["Enhanced from 00:00 to 12:34 of 75:10.", nil])
    }

    func testMarkdownWithoutAnEnhancedNoteIsTheTypedNotes() {
        XCTAssertEqual([NoteBlock.markdown([], typedNotes: " ligar para o Bruno \n"), NoteBlock.markdown([], typedNotes: "")], ["ligar para o Bruno", ""])
    }
}
