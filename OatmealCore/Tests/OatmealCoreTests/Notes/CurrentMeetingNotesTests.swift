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

/// The current meeting's notes, wired to a coordinator as `MeetingController` wires them, against a local fake provider.
@MainActor
final class CurrentMeetingNotesTests: XCTestCase {
    private var engine: ScriptedEngine!
    private var harness: MeetingHarness!
    private var servers: [FakeHTTPServer] = []

    private static let reply = #"""
    {"title":"Budget review","summary":["The budget comes first."],"decisions":["Priya owns the invoice."],
     "actionItems":[{"text":"Send the invoice to Marcus before Friday","owner":"Priya"}],"openQuestions":["Is Friday firm?"]}
    """#

    override func setUp() async throws {
        engine = ScriptedEngine()
        harness = try MeetingHarness(engine: engine)
    }

    override func tearDown() async throws {
        servers.forEach { $0.stop() }
        harness.cleanUp()
    }

    private func serve() throws -> FakeHTTPServer {
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: ProviderContractTests.chatEnvelope(Self.reply)))
        servers.append(server)
        return server
    }

    /// As `MeetingController` builds it, with the provider at `server`, or none.
    private func currentNotes(server: FakeHTTPServer, provider: Provider? = .openAI) -> CurrentMeetingNotes {
        let store = harness.store
        let clock = harness.clock
        return CurrentMeetingNotes(
            store: store, meetings: harness.coordinator.currentMeetingChanges, done: harness.coordinator.meetingsDone,
            make: {
                MeetingNotes(
                    meetingID: $0, folder: $1, store: store, provider: { provider },
                    makeClient: { try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: server.url) },
                    now: { clock.now })
            },
            adoptTitle: harness.coordinator.adoptEnhancedTitle)
    }

    private func savedNotes(_ id: UUID, in folder: URL) throws -> [EnhancedNoteRecord?] {
        [try harness.store.enhancedNoteRecord(meetingID: id.uuidString), EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: folder))]
    }

    /// PRD 03 R1, R2 and owner decision 20: the notes a click opens, typed into at once, get the one enhancement after stop,
    /// built from the stored transcript and the typed line, and the model's title reaches meta.json and the row.
    func testStopEnhancesTheNotesTheClickOpenedOnceFromTheStoredTranscriptAndTypedNotes() async throws {
        let server = try serve()
        let current = currentNotes(server: server)
        let id = try XCTUnwrap(harness.coordinator.startMeeting())
        current.follow(harness.coordinator.currentMeeting)
        let opened = try XCTUnwrap(current.notes)
        opened.setTypedNotes("- ask about the budget")
        try await eventually { self.harness.coordinator.state == .recording && !self.engine.streams.isEmpty }
        engine.streams[0].yield("My first point is about the budget.", from: 0.1, to: 2.0)
        engine.streams[0].yield("Priya will send the invoice to Marcus before Friday.", from: 2.2, to: 5.0)
        try await eventually { self.harness.coordinator.transcript.finals.count == 2 }

        await harness.coordinator.stop(.manual)
        try await eventually { opened.enhanced != nil }

        let folder = try harness.folder
        let row = try XCTUnwrap(harness.store.meetingRecord(id: id.uuidString))
        let body = String(decoding: try XCTUnwrap(server.requests.first).body, as: UTF8.self)
        XCTAssertEqual(
            StopOutcome(
                requests: server.requests.count, sameNotes: current.notes === opened, request: opened.request,
                sentLines: opened.request?.segments.map(\.text) ?? [], sentTypedNotes: body.contains("- ask about the budget"),
                titles: [harness.coordinator.meta?.title, folder.readMeta()?.title, row.title],
                saved: try savedNotes(id, in: folder.url)),
            StopOutcome(
                requests: 1, sameNotes: true,
                request: MeetingNotes.Request(meeting: row, segments: try harness.store.segmentRecords(of: id.uuidString)),
                sentLines: ["My first point is about the budget.", "Priya will send the invoice to Marcus before Friday."],
                sentTypedNotes: true, titles: ["Budget review", "Budget review", "Budget review"],
                saved: [opened.enhanced, opened.enhanced]))
    }

    /// PRD 03 R2: with no provider the meeting still ends done, nothing is sent, and no enhanced note is written.
    func testWithoutAProviderTheStopSendsNothingAndWritesNoEnhancedNote() async throws {
        let server = try serve()
        let current = currentNotes(server: server, provider: nil)
        await harness.coordinator.start()
        let id = try XCTUnwrap(harness.coordinator.meta?.id)
        engine.streams[0].yield("Testing with no provider.", from: 0.1, to: 1.5)
        try await eventually { self.harness.coordinator.transcript.finals.count == 1 }

        await harness.coordinator.stop(.manual)
        try await eventually { current.notes?.status == .noProvider }

        XCTAssertEqual(
            NoProviderOutcome(state: harness.coordinator.state, requests: server.requests.count, saved: try savedNotes(id, in: try harness.folder.url)),
            NoProviderOutcome(state: .done, requests: 0, saved: [nil, nil]))
    }

    /// PRD 03 R1 and R2: a meeting killed while recording is finished at launch, then enhanced with its typed notes.
    func testRecoveringAnInterruptedMeetingEnhancesItWithItsTypedNotes() async throws {
        let server = try serve()
        let current = currentNotes(server: server)
        let id = UUID()
        let folder = MeetingFolder(url: try FileLayout.makeMeetingFolder(id: id, now: harness.clock.now, in: harness.meetingsRoot))
        var meta = MeetingMeta(id: id, startedAt: harness.clock.now, title: "Standup", locale: "en-US", keepAudio: false)
        meta.record(.recording)
        try folder.writeMeta(meta)
        try folder.append(MeetingSegment(
            channel: .me, start: 0.1, end: 1.6, text: "Testing the kill path.", engineID: .appleSpeech, confidence: nil))
        try Data("- kill test".utf8).write(to: FileLayout.typedNotes(in: folder.url))

        await harness.coordinator.recoverInterruptedMeetings()
        try await eventually { current.notes?.enhanced != nil }

        let body = String(decoding: try XCTUnwrap(server.requests.first).body, as: UTF8.self)
        XCTAssertEqual(
            RecoveryOutcome(
                typedNotesRow: try harness.store.noteRecord(meetingID: id.uuidString)?.body, requests: server.requests.count,
                sentLines: current.notes?.request?.segments.map(\.text) ?? [], sentTypedNotes: body.contains("- kill test"),
                saved: try savedNotes(id, in: folder.url)),
            RecoveryOutcome(
                typedNotesRow: "- kill test", requests: 1, sentLines: ["Testing the kill path."], sentTypedNotes: true,
                saved: [current.notes?.enhanced, current.notes?.enhanced]))
    }

    private struct StopOutcome: Equatable {
        var requests: Int
        var sameNotes: Bool
        var request: MeetingNotes.Request?
        var sentLines: [String]
        var sentTypedNotes: Bool
        var titles: [String?]
        var saved: [EnhancedNoteRecord?]
    }

    private struct NoProviderOutcome: Equatable {
        var state: MeetingState
        var requests: Int
        var saved: [EnhancedNoteRecord?]
    }

    private struct RecoveryOutcome: Equatable {
        var typedNotesRow: String?
        var requests: Int
        var sentLines: [String]
        var sentTypedNotes: Bool
        var saved: [EnhancedNoteRecord?]
    }
}
