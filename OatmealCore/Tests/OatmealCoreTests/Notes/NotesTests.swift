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

/// Prompt goldens, recorded-response parsing and the enhancement pipeline (PRD 03).
final class NotesTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Notes
        .deletingLastPathComponent() // OatmealCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // OatmealCore
        .deletingLastPathComponent() // repository root
        .appendingPathComponent("fixtures/notes")

    static func input(_ name: String) throws -> EnhancementInput {
        try JSONDecoder().decode(EnhancementInput.self, from: Data(contentsOf: fixtures.appendingPathComponent("\(name).json")))
    }

    static let enStandupNote = EnhancedNoteV3(
        title: "Daily standup: billing migration and 2.4 timing",
        summary: [
            "Bruno finished the billing migration script, but it is blocked on the Stripe webhook secret for staging.",
            "Priya is still working on the onboarding emails and is out on Friday.",
            "The 2.4 release date is not set; it depends on the migration landing.",
        ],
        decisions: [
            .init(text: "Do not announce a 2.4 release date yet."),
            .init(text: "Ship 2.4 only after the migration runs clean on staging."),
        ],
        actionItems: [
            .init(text: "Send Bruno the Stripe webhook secret for staging after the call.", owner: nil),
            .init(text: "Cover the support rotation on Friday.", owner: "Bruno"),
            .init(text: "Rotate the staging keys before 5 pm.", owner: nil),
        ],
        openQuestions: ["When will 2.4 ship? Next Wednesday is possible but not promised."]
    )

    static let ptbrPlanningNote = EnhancedNoteV3(
        title: "Planejamento do quarto trimestre",
        summary: [
            "O marketing propôs um orçamento de R$ 40 mil para a campanha de fim de ano.",
            "O lançamento ainda pode ficar em novembro ou dezembro.",
        ],
        decisions: [.init(text: "Orçamento de R$ 40 mil aprovado para a campanha de fim de ano.")],
        actionItems: [
            .init(text: "Fechar o contrato com a gráfica até sexta-feira.", owner: "Joao"),
            .init(text: "Revisar o cronograma e enviar para todos na segunda-feira.", owner: nil),
        ],
        openQuestions: ["O lançamento fica em novembro ou dezembro? Depende da resposta do fornecedor de vídeo."]
    )

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "enhancementProvider")
    }

    // MARK: - Prompt (R3, R6, R11)

    /// Any change to the prompt text or schema fails here. A changed golden needs a new prompt version (R11).
    func testRenderedPromptMatchesGolden() throws {
        for name in ["en-standup", "ptbr-planning"] {
            let prompt = NoteEnhancementPromptV3.render(try Self.input(name), budgetTokens: Provider.openAI.tokenBudget).prompt
            let rendered = "=== system ===\n\(prompt.system)\n=== user ===\n\(prompt.user)\n=== schema ===\n\(prompt.schema)\n"
            let goldenURL = Self.fixtures.appendingPathComponent("\(name).v\(NoteEnhancementPromptV3.version).golden.txt")
            guard let golden = try? String(contentsOf: goldenURL, encoding: .utf8) else {
                try rendered.write(to: goldenURL, atomically: true, encoding: .utf8)
                return XCTFail("recorded missing golden \(goldenURL.lastPathComponent); review it and re-run")
            }
            XCTAssertEqual(rendered, golden, name)
        }
    }

    func testPromptCarriesTypedNotesVerbatim() throws {
        let input = try Self.input("en-standup")

        let prompt = NoteEnhancementPromptV3.render(input, budgetTokens: Provider.openAI.tokenBudget).prompt

        XCTAssertTrue(prompt.user.contains("\n\(input.typedNotes)\n"))
    }

    // MARK: - Long transcripts (R12)

    func testOverBudgetTruncatesAndRecordsCoverage() throws {
        let input = try Self.input("en-standup")
        let kept = EnhancementInput(language: input.language, event: input.event, typedNotes: input.typedNotes,
                                    segments: Array(input.segments.prefix(6)))
        let keptPrompt = NoteEnhancementPromptV3.render(kept, budgetTokens: .max).prompt
        let budget = Int((Double(keptPrompt.system.count + keptPrompt.user.count) / 4).rounded(.up))

        let rendered = NoteEnhancementPromptV3.render(input, budgetTokens: budget)

        XCTAssertEqual(rendered.prompt, keptPrompt)
        XCTAssertEqual(rendered.truncatedAt, input.segments[6].startSeconds)
    }

    func testTypedNotesSurviveABudgetTooSmallForAnySegment() throws {
        let input = try Self.input("en-standup")
        let noSegments = EnhancementInput(language: input.language, event: input.event, typedNotes: input.typedNotes, segments: [])

        let rendered = NoteEnhancementPromptV3.render(input, budgetTokens: 1)

        XCTAssertEqual(rendered.prompt, NoteEnhancementPromptV3.render(noSegments, budgetTokens: .max).prompt)
        XCTAssertEqual(rendered.truncatedAt, input.segments[0].startSeconds)
    }

    // MARK: - Parsing (R4)

    /// A citation names a transcript line by number; it becomes that line, or no source when it is out of range,
    /// zero, repeated, not a number or absent. A typed-notes excerpt counts only when it occurs exactly once in the
    /// typed notes, and a valid transcript citation wins over it. A reply with no citations parses as uncited items.
    func testParsesRecordedResponses() throws {
        let en = try Self.input("en-standup").segments.map(NoteBlock.Source.init)
        let pt = try Self.input("ptbr-planning").segments.map(NoteBlock.Source.init)
        let expected: [String: EnhancedNoteV3] = [
            "en-standup.json": Self.enStandupNote,
            "en-standup-fenced.txt": Self.enStandupNote,
            "en-standup-bad-sources.json": Self.enStandupNote,
            "en-standup-cited.json": EnhancedNoteV3(
                title: Self.enStandupNote.title, summary: Self.enStandupNote.summary,
                decisions: [
                    .init(text: "Do not announce a 2.4 release date yet.", source: en[7]),
                    .init(text: "Ship 2.4 only after the migration runs clean on staging.", source: en[7]),
                ],
                actionItems: [
                    .init(text: "Send Bruno the Stripe webhook secret for staging after the call.", owner: nil, source: en[2]),
                    .init(text: "Cover the support rotation on Friday.", owner: "Bruno", source: en[3]),
                    .init(text: "Rotate the staging keys before 5 pm.", owner: nil, source: en[9]),
                ],
                openQuestions: Self.enStandupNote.openQuestions),
            "en-standup-notes-cited.json": EnhancedNoteV3(
                title: Self.enStandupNote.title, summary: Self.enStandupNote.summary,
                decisions: [
                    .init(text: "Do not announce a 2.4 release date yet.", source: en[7]),
                    .init(text: "Ship 2.4 only after the migration runs clean on staging.", source: nil),
                ],
                actionItems: [
                    .init(text: "Send Bruno the Stripe webhook secret for staging after the call.", owner: nil,
                          source: .typedNotes(excerpt: "blocked on the Stripe webhook secret?")),
                    .init(text: "Cover the support rotation on Friday.", owner: "Bruno", source: nil),
                    .init(text: "Rotate the staging keys before 5 pm.", owner: nil,
                          source: .typedNotes(excerpt: "\"rotate staging keys\" before 5 pm")),
                ],
                openQuestions: Self.enStandupNote.openQuestions),
            "ptbr-planning.json": Self.ptbrPlanningNote,
            "ptbr-planning-notes-cited.json": EnhancedNoteV3(
                title: Self.ptbrPlanningNote.title, summary: Self.ptbrPlanningNote.summary,
                decisions: [.init(
                    text: "Orçamento de R$ 40 mil aprovado para a campanha de fim de ano.",
                    source: .typedNotes(excerpt: "orçamento Q4: R$ 40 mil?\nJoão"))],
                actionItems: [
                    .init(text: "Fechar o contrato com a gráfica até sexta-feira.", owner: "João",
                          source: .typedNotes(excerpt: "João -> contrato com a gráfica")),
                    .init(text: "Revisar o cronograma e enviar para todos na segunda-feira.", owner: nil, source: pt[6]),
                ],
                openQuestions: Self.ptbrPlanningNote.openQuestions),
            "ptbr-planning-cited.json": EnhancedNoteV3(
                title: Self.ptbrPlanningNote.title, summary: Self.ptbrPlanningNote.summary,
                decisions: [.init(text: "Orçamento de R$ 40 mil aprovado para a campanha de fim de ano.", source: pt[2])],
                actionItems: [
                    .init(text: "Fechar o contrato com a gráfica até sexta-feira.", owner: "João", source: pt[3]),
                    .init(text: "Revisar o cronograma e enviar para todos na segunda-feira.", owner: nil, source: pt[6]),
                ],
                openQuestions: Self.ptbrPlanningNote.openQuestions),
        ]
        let folder = Self.fixtures.appendingPathComponent("responses/valid")
        var parsed: [String: EnhancedNoteV3] = [:]
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let input = try Self.input(file.hasPrefix("en-standup") ? "en-standup" : "ptbr-planning")
            let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            parsed[file] = try EnhancedNoteV3.parse(text, input: input, sent: input.segments.count)
        }

        XCTAssertEqual(parsed, expected)
    }

    func testRejectsGarbage() throws {
        let folder = Self.fixtures.appendingPathComponent("responses/invalid")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let input = try Self.input("en-standup")
        var accepted: [String] = []
        for file in files {
            let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            do {
                _ = try EnhancedNoteV3.parse(text, input: input, sent: input.segments.count)
                accepted.append(file)
            } catch EnhancementError.invalidOutput {
                continue
            }
        }

        XCTAssertGreaterThanOrEqual(files.count, 11)
        XCTAssertEqual(accepted, [])
    }

    func testUnknownOwnerBecomesNil() throws {
        let reply = #"""
        {"title":"t","summary":["s"],"decisions":[],"openQuestions":[],
         "actionItems":[{"text":"Write the launch post.","owner":"Carla"},{"text":"Cover support.","owner":"bruno"},
                        {"text":"Send the secret.","owner":"PRIYA NAIR"}]}
        """#

        let input = try Self.input("en-standup")

        let note = try EnhancedNoteV3.parse(reply, input: input, sent: input.segments.count)

        XCTAssertEqual(note.actionItems, [
            .init(text: "Write the launch post.", owner: nil),
            .init(text: "Cover support.", owner: "bruno"),
            .init(text: "Send the secret.", owner: "PRIYA NAIR"),
        ])
    }

    /// The model saw only the lines the budget kept, so a number past them cites nothing.
    func testCitationPastTheSentTranscriptLeavesTheItemUncited() async throws {
        let input = try Self.input("en-standup")
        let kept = EnhancementInput(language: input.language, event: input.event, typedNotes: input.typedNotes,
                                    segments: Array(input.segments.prefix(6)))
        let keptPrompt = NoteEnhancementPromptV3.render(kept, budgetTokens: .max).prompt
        let budget = Int((Double(keptPrompt.system.count + keptPrompt.user.count) / 4).rounded(.up))
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: ProviderContractTests.chatEnvelope(#"""
            {"title":"t","summary":["s"],"actionItems":[],"openQuestions":[],
             "decisions":[{"text":"Hold the date.","sources":[6]},{"text":"Ship after staging.","sources":[8]}]}
            """#)))
        defer { server.stop() }
        let client = try Provider.openAI.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: server.url)

        let enhancement = try await Enhancer(client: client, budgetTokens: budget).enhance(input)

        XCTAssertEqual(enhancement.note.decisions, [
            .init(text: "Hold the date.", source: NoteBlock.Source(input.segments[5])), .init(text: "Ship after staging.", source: nil),
        ])
    }

    // MARK: - Enhancement through a provider (R5, R16)

    private func enhance(_ name: String, reply: String) async throws -> Enhancement {
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: ProviderContractTests.chatEnvelope(reply)))
        defer { server.stop() }
        let client = try Provider.openAI.makeClient(apiKey: "test-key", modelOverride: nil, baseURL: server.url)
        return try await Enhancer(client: client, budgetTokens: Provider.openAI.tokenBudget).enhance(Self.input(name))
    }

    func testFixtureMeetingYieldsEveryRequiredSection() async throws {
        let reply = try String(contentsOf: Self.fixtures.appendingPathComponent("responses/valid/en-standup.json"), encoding: .utf8)

        let enhancement = try await enhance("en-standup", reply: reply)

        XCTAssertEqual(enhancement, Enhancement(
            typedNotes: try Self.input("en-standup").typedNotes,
            note: Self.enStandupNote,
            usage: Usage(inputTokens: 812, outputTokens: 164),
            truncatedAt: nil
        ))
    }

    /// The model cannot rewrite or drop the typed notes: they come from the input, never from the reply.
    func testYourNotesSectionEqualsStoredText() async throws {
        let reply = #"""
        {"title":"t","summary":["s"],"decisions":[],"actionItems":[],"openQuestions":[],
         "yourNotes":"- billing migration is done","typedNotes":""}
        """#

        let enhancement = try await enhance("en-standup", reply: reply)

        XCTAssertEqual(enhancement.typedNotes, try Self.input("en-standup").typedNotes)
    }

    // MARK: - Keys and settings (R9, owner decision 18)

    func testEachProviderHasDistinctAccount() {
        let accounts = Dictionary(uniqueKeysWithValues: Provider.allCases.map { ($0, $0.keychainAccount?.rawValue) })

        XCTAssertEqual(accounts, [
            .openAI: "openai-api-key",
            .gemini: "gemini-api-key",
            .anthropic: "anthropic-api-key",
            .ollama: nil,
        ])
    }

    func testEnhancementProviderDefaultsToNone() {
        let settings = SettingsStore()
        UserDefaults.standard.removeObject(forKey: "enhancementProvider")
        let fresh = settings.enhancementProvider
        UserDefaults.standard.set("wingdings", forKey: "enhancementProvider")
        let unreadable = settings.enhancementProvider

        XCTAssertEqual([fresh, unreadable], [nil, nil])
    }

    func testEnhancementProviderRoundTrips() {
        let settings = SettingsStore()

        settings.setEnhancementProvider(.ollama)

        XCTAssertEqual(settings.enhancementProvider, .ollama)
    }
}
