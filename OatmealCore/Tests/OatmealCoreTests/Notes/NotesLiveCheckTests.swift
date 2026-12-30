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

import NaturalLanguage
import XCTest
@testable import OatmealCore

/// A live call to one real provider through the shipping clients. Opt-in, so the suite never needs a key:
///
///   OATMEAL_NOTES_API_KEY=... scripts/notes-live-check.sh <openAI|gemini|anthropic|ollama> [model]
final class NotesLiveCheckTests: XCTestCase {
    func testEnhancesBothFixtureMeetings() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["OATMEAL_NOTES_LIVE"] != nil, "live notes check not opted in")
        let provider = try XCTUnwrap(Provider(rawValue: env["OATMEAL_NOTES_LIVE"]!), "unknown provider")
        // The one test meant to reach the provider; it runs only through scripts/notes-live-check.sh.
        let client = try provider.makeClient(
            apiKey: env["OATMEAL_NOTES_API_KEY"], modelOverride: env["OATMEAL_NOTES_MODEL"], baseURL: provider.baseURL)

        for name in ["en-standup", "ptbr-planning"] {
            let input = try NotesTests.input(name)
            let rendered = NoteEnhancementPromptV3.render(input, budgetTokens: provider.tokenBudget)
            let start = Date()
            let completion = try await client.complete(rendered.prompt)
            let latency = Date().timeIntervalSince(start)
            let note = try EnhancedNoteV3.parse(completion.text, input: input, sent: rendered.sent)
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(note.summary.joined(separator: " "))
            let language = recognizer.dominantLanguage?.rawValue ?? "unknown"

            print("""
            ==== \(name) via \(provider.rawValue) (\(client.model))
            latency: \(String(format: "%.1f", latency)) s
            tokens: \(completion.usage.map { "\($0.inputTokens) in, \($0.outputTokens) out" } ?? "not reported")
            dominant language of summary: \(language)
            title: \(note.title)
            summary: \(note.summary)
            decisions: \(note.decisions.map { "\($0.text) [\(cited($0.source))]" })
            action items: \(note.actionItems.map { "\($0.text) [\($0.owner ?? "no owner"), \(cited($0.source))]" })
            open questions: \(note.openQuestions)
            raw reply (save to fixtures/notes/responses/valid/ to record it):
            \(completion.text)
            """)
            XCTAssertEqual(language, String(input.language.prefix(2)), name)
        }
    }

    private func cited(_ source: NoteBlock.Source?) -> String {
        switch source {
        case let .transcript(_, startSeconds, _, _)?: "cites \(startSeconds) s"
        case let .typedNotes(excerpt)?: "cites your notes: \(excerpt)"
        case nil: "uncited"
        }
    }
}
