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

/// Typed-notes citations on decisions and action items: from the provider's reply, through a saved
/// meeting folder and the index rebuilt from it, to the range the workspace selects in "Your notes".
@MainActor
final class TypedNotesCitationTests: XCTestCase {
    private let meetingID = UUID()
    private var root: URL!
    private var folder: URL!
    private var store: HistoryStore!
    /// A closed local port until a test starts a fake server, so no path can reach a real provider.
    private var serverURL = URL(string: "http://127.0.0.1:9")!

    private var meetingsRoot: URL { root.appendingPathComponent("meetings", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TypedNotesCitation-\(UUID().uuidString)", isDirectory: true)
        folder = meetingsRoot.appendingPathComponent(meetingID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Saves a finished meeting with this transcript and these typed notes the way the app does, then indexes it.
    private func save(_ fixture: String) async throws -> EnhancementInput {
        let input = try NotesTests.input(fixture)
        var meta = MeetingMeta(
            id: meetingID, startedAt: Date(timeIntervalSince1970: 1_792_000_000), title: "Meeting", locale: input.language,
            keepAudio: false)
        meta.record(.done)
        let saved = MeetingFolder(url: folder)
        try saved.writeMeta(meta)
        for segment in input.segments {
            try saved.append(MeetingSegment(
                channel: segment.channel, start: segment.startSeconds, end: segment.endSeconds, text: segment.text,
                engineID: .appleSpeech, confidence: nil))
        }
        try Data(input.typedNotes.utf8).write(to: FileLayout.typedNotes(in: folder))
        store = try await rebuiltIndex(at: root.appendingPathComponent("history.sqlite"))
        return input
    }

    /// The index as launch builds it from the meeting folders.
    private func rebuiltIndex(at url: URL) async throws -> HistoryStore {
        let store = try HistoryStore(databaseURL: url)
        await MeetingCoordinator(
            store: store, engine: ScriptedEngine(), locale: { Locale(identifier: "en-US") },
            microphone: { TestAudioSource() }, systemAudio: nil, meetingsRoot: meetingsRoot, keepAudio: { false }
        ).recoverInterruptedMeetings()
        return store
    }

    private func notes() -> MeetingNotes {
        MeetingNotes(
            meetingID: meetingID, folder: folder, store: store, provider: { .openAI },
            makeClient: { [unowned self] in try $0.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: serverURL) },
            now: { Date(timeIntervalSince1970: 1_792_000_000) })
    }

    /// One enhancement of the saved meeting, as the workspace requests it from the stored rows, answered with `reply`.
    private func enhanced(_ reply: String) async throws -> MeetingNotes {
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: ProviderContractTests.chatEnvelope(reply)))
        defer { server.stop() }
        serverURL = server.url
        let id = meetingID.uuidString
        let notes = notes()
        await notes.enhance(MeetingNotes.Request(
            meeting: try XCTUnwrap(store.meetingRecord(id: id)), segments: try store.segmentRecords(of: id)))
        _ = try XCTUnwrap(notes.enhanced)
        return notes
    }

    private func response(_ name: String) throws -> String {
        try String(contentsOf: NotesTests.fixtures.appendingPathComponent("responses/valid/\(name)"), encoding: .utf8)
    }

    /// What the workspace selects for each block: the typed text a typed-notes source resolves to, else nil.
    private func selections(_ notes: MeetingNotes) -> [String?] {
        (notes.enhanced?.blocks ?? []).map { block in
            block.source?.excerptRange(in: notes.typedNotes).map { String(notes.typedNotes[$0]) }
        }
    }

    // MARK: Citing

    /// Blocks: title, three summary lines, two decisions (4, 5), three action items (6, 7, 8), one open question.
    func testExactExcerptBecomesAYourNotesSourceThatSelectsItsText() async throws {
        let input = try await save("en-standup")

        let notes = try await enhanced(response("en-standup-notes-cited.json"))

        XCTAssertEqual(selections(notes), [
            nil, nil, nil, nil, nil, nil, "blocked on the Stripe webhook secret?", nil, "\"rotate staging keys\" before 5 pm", nil,
        ])
        XCTAssertEqual(try String(contentsOf: FileLayout.typedNotes(in: folder), encoding: .utf8), input.typedNotes)
    }

    func testPortugueseExcerptAcrossALineBreakSelectsItsText() async throws {
        _ = try await save("ptbr-planning")

        let notes = try await enhanced(response("ptbr-planning-notes-cited.json"))

        XCTAssertEqual(selections(notes), [nil, nil, nil, "orçamento Q4: R$ 40 mil?\nJoão", "João -> contrato com a gráfica", nil, nil])
    }

    /// Absent, paraphrased, repeated or blank: each leaves its item with no source, never a selection of other text.
    func testMissingOrRepeatedExcerptLeavesTheItemUncited() async throws {
        _ = try await save("en-standup")

        let notes = try await enhanced(#"""
            {"title":"t","summary":["s"],"openQuestions":[],"actionItems":[],
             "decisions":[{"text":"a","sources":[],"notesExcerpt":"rotate the keys"},
                          {"text":"b","sources":[],"notesExcerpt":"the"},
                          {"text":"c","sources":[],"notesExcerpt":"   "},
                          {"text":"d","sources":[],"notesExcerpt":null},
                          {"text":"e","sources":[]}]}
            """#)

        XCTAssertEqual(notes.enhanced?.blocks.map(\.source), [nil, nil, nil, nil, nil, nil, nil])
    }

    /// A model that rejoins a wrapped line still cites it: whitespace runs compare as one space, and the
    /// source keeps the notes' own two lines, which is the range the editor selects.
    func testWrappedLineJoinedWithASpaceSelectsTheTwoLineRange() async throws {
        _ = try await save("ptbr-planning")

        let notes = try await enhanced(#"""
            {"title":"t","summary":["s"],"openQuestions":[],"actionItems":[],
             "decisions":[{"text":"a","sources":[],"notesExcerpt":"R$ 40 mil? João -> contrato"}]}
            """#)

        XCTAssertEqual(
            [notes.enhanced?.blocks[2].source, selections(notes)[2].map { NoteBlock.Source.typedNotes(excerpt: $0) }],
            [.typedNotes(excerpt: "R$ 40 mil?\nJoão -> contrato"), .typedNotes(excerpt: "R$ 40 mil?\nJoão -> contrato")])
    }

    /// Collapsing whitespace forgives a doubled space or a tab, and nothing else: case and punctuation stay exact.
    func testCollapsedWhitespaceStillNeedsExactCaseAndPunctuation() async throws {
        _ = try await save("en-standup")

        let notes = try await enhanced(#"""
            {"title":"t","summary":["s"],"openQuestions":[],"actionItems":[],
             "decisions":[{"text":"a","sources":[],"notesExcerpt":"\"rotate  staging\tkeys\""},
                          {"text":"b","sources":[],"notesExcerpt":"Rotate staging keys"},
                          {"text":"c","sources":[],"notesExcerpt":"rotate staging keys before 5 pm"}]}
            """#)

        XCTAssertEqual(notes.enhanced?.blocks.map(\.source), [nil, nil, .typedNotes(excerpt: "\"rotate staging keys\""), nil, nil])
    }

    // MARK: Durability and staleness

    func testExcerptSourceSurvivesReopenAndQuarantineRebuild() async throws {
        _ = try await save("ptbr-planning")
        let first = try await enhanced(response("ptbr-planning-notes-cited.json"))
        let corrupt = root.appendingPathComponent("rebuilt.sqlite")
        try Data("not a database".utf8).write(to: corrupt)

        let reopened = notes()
        let rebuilt = try await rebuiltIndex(at: corrupt)

        let expected: [String?] = [nil, nil, nil, "orçamento Q4: R$ 40 mil?\nJoão", "João -> contrato com a gráfica", nil, nil]
        XCTAssertEqual(
            [selections(first), selections(reopened), try rebuilt.enhancedNoteRecord(meetingID: meetingID.uuidString)?.blocks.map { block in
                block.source?.excerptRange(in: reopened.typedNotes).map { String(reopened.typedNotes[$0]) }
            }],
            [expected, expected, expected])
    }

    /// Once the cited words are gone from the typed notes, or appear twice, the source cannot say where it points.
    func testEditedTypedNotesMakeTheExcerptUnavailableUntilItIsUniqueAgain() async throws {
        let input = try await save("ptbr-planning")
        let notes = try await enhanced(response("ptbr-planning-notes-cited.json"))
        let source = try XCTUnwrap(notes.enhanced?.blocks[4].source)
        var found: [Bool] = []

        for typed in [
            input.typedNotes.replacingOccurrences(of: "João -> contrato", with: "Ana -> contrato"),
            input.typedNotes + "\nJoão -> contrato com a gráfica",
            input.typedNotes,
        ] {
            notes.setTypedNotes(typed)
            found.append(source.excerptRange(in: notes.typedNotes) != nil)
        }

        XCTAssertEqual(found, [false, false, true])
    }

    // MARK: Typed notes stay exact

    /// Accepting a typed-notes item and copying the note keep the typed notes byte for byte, line breaks and pt-BR included.
    func testReviewAndCopyKeepTheTypedNotesExact() async throws {
        let input = try await save("ptbr-planning")
        let notes = try await enhanced(response("ptbr-planning-notes-cited.json"))

        notes.accept(blockAt: 4)

        XCTAssertEqual(notes.copyText, """
            # Planejamento do quarto trimestre

            ## Summary
            - O marketing propôs um orçamento de R$ 40 mil para a campanha de fim de ano.
            - O lançamento ainda pode ficar em novembro ou dezembro.

            ## Action items
            - João: Fechar o contrato com a gráfica até sexta-feira.

            ## Open questions
            - O lançamento fica em novembro ou dezembro? Depende da resposta do fornecedor de vídeo.

            ## Your notes
            \(input.typedNotes)
            """)
        XCTAssertEqual(try String(contentsOf: FileLayout.typedNotes(in: folder), encoding: .utf8), input.typedNotes)
    }
}
