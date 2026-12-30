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

/// What the note workspace shows (PRD 05 Note workspace): the notes column's status line, what Enhance notes does,
/// and the transcript column. Where a provider is involved, the status comes from `MeetingNotes` and a local fake server.
@MainActor
final class WorkspaceContentTests: XCTestCase {
    private var root: URL!
    private var store: HistoryStore!
    private let id = UUID()
    /// A closed local port until a test starts a fake server, so no path can reach a real provider.
    private var serverURL = URL(string: "http://127.0.0.1:9")!

    private static let request = MeetingNotes.Request(
        language: "en-US", event: nil,
        segments: [EnhancementInput.Segment(channel: .me, startSeconds: 0, endSeconds: 2, text: "We ship on Friday.")], duration: 2)

    private static let reply =
        #"{"title":"Standup","summary":["Shipping Friday."],"decisions":["Ship on Friday."],"actionItems":[],"openQuestions":[]}"#

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkspaceContent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        try store.upsertMeeting(MeetingMeta(id: id, startedAt: Date(), title: "Standup", locale: "en-US", keepAudio: false).record(folder: root))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func notes(provider: Provider? = .openAI, model: String? = nil) -> MeetingNotes {
        MeetingNotes(
            meetingID: id, folder: root, store: store, provider: { provider },
            makeClient: { [unowned self] in try $0.makeClient(apiKey: "test-key", modelOverride: model, baseURL: serverURL) })
    }

    private func enhance(_ notes: MeetingNotes, status: Int = 200, body: String) async throws {
        let server = try FakeHTTPServer(reply: .respond(status: status, body: body))
        defer { server.stop() }
        serverURL = server.url
        await notes.enhance(Self.request)
    }

    // MARK: Notes column status line

    func testEachStatusHasItsLineStyleAndAction() {
        let statuses: [MeetingNotes.Status] = [
            .idle, .enhancing(.openAI), .failed("The provider rejected the API key."), .noProvider, .nothingToEnhance,
        ]

        let lines = statuses.map(NotesStatusLine.init(status:))

        XCTAssertEqual(lines, [
            nil,
            NotesStatusLine(text: "Writing notes…", style: .writing, action: nil),
            NotesStatusLine(
                text: "Couldn't write notes: The provider rejected the API key. Your notes and transcript are saved.",
                style: .failure, action: .retry),
            NotesStatusLine(text: "Enhanced notes need an AI provider.", style: .plain, action: .openSettings),
            NotesStatusLine(text: "Nothing was said or typed, so there is nothing to enhance.", style: .plain, action: nil),
        ])
    }

    func testActionsHaveTheirButtonTitles() {
        XCTAssertEqual([NotesStatusLine.Action.retry, .openSettings].map(\.title), ["Retry", "Open Settings"])
    }

    /// Queue item 59: a model the key cannot use is named in the line, with the provider's own detail.
    func testAModelTheKeyCannotUseIsNamedInTheFailureLine() async throws {
        let notes = notes(model: "no-such-model")

        try await enhance(notes, status: 404, body: #"{"error":{"message":"The model `no-such-model` does not exist."}}"#)

        XCTAssertEqual(NotesStatusLine(status: notes.status), NotesStatusLine(
            text: "Couldn't write notes: The model no-such-model is not available to this key. The model `no-such-model` does not exist. "
                + "Your notes and transcript are saved.",
            style: .failure, action: .retry))
    }

    /// Queue item 85.
    func testNoProviderOffersSettings() async {
        let notes = notes(provider: nil)

        await notes.enhance(Self.request)

        XCTAssertEqual(
            NotesStatusLine(status: notes.status),
            NotesStatusLine(text: "Enhanced notes need an AI provider.", style: .plain, action: .openSettings))
    }

    // MARK: Enhance notes

    private struct Shown: Equatable {
        var line: NotesStatusLine?
        var enhance: MeetingNotes.EnhanceAction
    }

    /// Queue item 86: "Writing notes…" with a spinner, and Enhance notes is off until the provider answers.
    func testWhileWritingNotesTheLineSpinsAndEnhanceIsOff() async throws {
        let server = try FakeHTTPServer(reply: .hold(status: 500, body: "{}"))
        defer { server.stop() }
        serverURL = server.url
        let notes = notes()
        let enhancing = Task { await notes.enhance(Self.request) }
        try await eventually { server.requests.count == 1 }

        let shown = Shown(line: NotesStatusLine(status: notes.status), enhance: notes.enhanceAction(live: false))

        XCTAssertEqual(shown, Shown(line: NotesStatusLine(text: "Writing notes…", style: .writing, action: nil), enhance: .disabled))
        server.release()
        await enhancing.value
    }

    /// Queue item 57: Enhance runs at once unless it would replace the user's work, and never while the meeting is live.
    func testEnhanceAsksFirstOnlyWhenItWouldReplaceAnEdit() async throws {
        let notes = notes()
        let unenhanced = notes.enhanceAction(live: false)
        try await enhance(notes, body: ProviderContractTests.chatEnvelope(Self.reply))
        let untouched = notes.enhanceAction(live: false)
        let live = notes.enhanceAction(live: true)

        notes.edit(blockAt: 1, to: "Shipping Friday, after staging.")

        XCTAssertEqual([unenhanced, untouched, live, notes.enhanceAction(live: false)], [.run, .run, .disabled, .confirm])
    }

    func testReenhanceConfirmationCopy() {
        let copy = [
            MeetingNotes.ReenhanceConfirmation.title, MeetingNotes.ReenhanceConfirmation.message, MeetingNotes.ReenhanceConfirmation.button,
        ]

        XCTAssertEqual(copy, [
            "Re-enhance replaces your edits and review choices.",
            "Edited, accepted and dismissed items give way to new ones that need review. Your typed notes stay as they are.",
            "Re-enhance",
        ])
    }

    // MARK: Transcript column

    /// Owner decision 43: a live meeting with no lines yet shows the empty copy, not only the live tail.
    func testTheEmptyCopyShowsUntilTheFirstLineEvenWhileLive() {
        let empty = TranscriptColumnState.empty(
            title: "No transcript yet.", detail: "Once audio is captured, Oatmeal transcribes locally and lines appear here.")

        let states = [(false, true), (false, false), (true, true), (true, false)].map(TranscriptColumnState.init(hasLines:live:))

        XCTAssertEqual(states, [empty, empty, .lines(tail: "transcribing locally…"), .lines(tail: nil)])
    }
}
