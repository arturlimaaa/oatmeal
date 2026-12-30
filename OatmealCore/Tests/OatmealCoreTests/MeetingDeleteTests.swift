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

import Combine
import XCTest
@testable import OatmealCore

/// Delete meeting on the coordinator's own meeting: nothing may bring the row back afterwards.
@MainActor
final class MeetingDeleteTests: XCTestCase {
    private static let reply = #"""
    {"title":"Budget review","summary":["Cut ten percent."],"decisions":[],"actionItems":[],"openQuestions":[]}
    """#

    /// Retry on the deleted failed meeting finds nothing to resume: the coordinator never reaches
    /// done, where the app sends the transcript to the provider, and no row comes back.
    func testDeletingTheCurrentFailedMeetingLeavesNothingForRetry() async throws {
        let engine = ScriptedEngine()
        engine.startError = TranscriptionError.speechModelNotInstalled
        let h = try MeetingHarness(engine: engine)
        defer { h.cleanUp() }
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let id = try XCTUnwrap(h.coordinator.meta?.id)
        let folder = try h.folder
        engine.startError = nil
        var states: [MeetingState] = []
        let watch = h.coordinator.$state.dropFirst().sink { states.append($0) }

        try h.coordinator.deleteMeeting(id)
        await h.coordinator.retry()
        watch.cancel()

        XCTAssertEqual(
            Gone(
                states: states, meta: h.coordinator.meta?.id, row: try h.store.meetingRecord(id: id.uuidString)?.id,
                folder: FileManager.default.fileExists(atPath: folder.url.path)),
            Gone(states: [.idle], meta: nil, row: nil, folder: false))
    }

    /// An enhancement answering after the delete is discarded: no enhanced note, and the model's
    /// title does not re-insert the meeting row.
    func testEnhancementFinishingAfterDeleteWritesNothing() async throws {
        let h = try MeetingHarness()
        defer { h.cleanUp() }
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let id = try XCTUnwrap(h.coordinator.meta?.id)
        let folder = try XCTUnwrap(h.coordinator.folderURL)
        let server = try FakeHTTPServer(reply: .hold(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        defer { server.stop() }
        let notes = MeetingNotes(
            meetingID: id, folder: folder, store: h.store, provider: { .openAI },
            makeClient: { try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: server.url) })
        var titles: [String] = []
        notes.onEnhanced = { [coordinator = h.coordinator] note in
            titles.append(note.blocks.first?.text ?? "")
            coordinator.adoptEnhancedTitle(note.blocks.first?.text ?? "", meetingID: id, folder: folder)
        }
        let enhancing = Task {
            await notes.enhance(MeetingNotes.Request(
                language: "en-US", event: nil,
                segments: [EnhancementInput.Segment(channel: .me, startSeconds: 0, endSeconds: 2, text: "Cut ten percent")],
                duration: 2))
        }
        try await eventually { server.requests.count == 1 }

        try h.coordinator.deleteMeeting(id)
        server.release()
        await enhancing.value

        XCTAssertEqual(
            Discarded(
                row: try h.store.meetingRecord(id: id.uuidString)?.id,
                enhancedRow: try h.store.enhancedNoteRecord(meetingID: id.uuidString)?.meetingId,
                enhanced: notes.enhanced?.meetingId, titles: titles),
            Discarded(row: nil, enhancedRow: nil, enhanced: nil, titles: []))
    }

    /// A meeting recording or finalizing refuses Delete meeting and keeps its meta, row and run to done.
    func testDeletingTheCurrentMeetingWhileRecordingOrFinalizingThrowsInProgress() async throws {
        let engine = ScriptedEngine()
        let (gate, release) = AsyncStream<Void>.makeStream()
        engine.finishHold = Task { for await _ in gate {} }
        let h = try MeetingHarness(engine: engine)
        defer { h.cleanUp() }
        await h.coordinator.start()
        let id = try XCTUnwrap(h.coordinator.meta?.id)

        let whileRecording = deletionError(h, id)
        let stopping = Task { await h.coordinator.stop(.manual) }
        try await eventually { h.coordinator.state == .finalizing }
        let whileFinalizing = deletionError(h, id)
        let meta = h.coordinator.meta?.id
        let row = try h.store.meetingRecord(id: id.uuidString)?.id
        release.finish()
        await stopping.value

        XCTAssertEqual(
            Kept(
                recording: whileRecording, finalizing: whileFinalizing, meta: meta, row: row,
                state: h.coordinator.state),
            Kept(recording: .inProgress, finalizing: .inProgress, meta: id, row: id.uuidString, state: .done))
    }

    private func deletionError(_ h: MeetingHarness, _ id: UUID) -> MeetingDeletionError? {
        do {
            try h.coordinator.deleteMeeting(id)
            return nil
        } catch {
            return error as? MeetingDeletionError
        }
    }

    private struct Kept: Equatable {
        var recording: MeetingDeletionError?
        var finalizing: MeetingDeletionError?
        var meta: UUID?
        var row: String?
        var state: MeetingState
    }

    private struct Gone: Equatable {
        var states: [MeetingState]
        var meta: UUID?
        var row: String?
        var folder: Bool
    }

    private struct Discarded: Equatable {
        var row: String?
        var enhancedRow: String?
        var enhanced: String?
        var titles: [String]
    }
}
