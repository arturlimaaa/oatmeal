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

/// Everything one enhancement sends. It holds only text, times and a language tag,
/// with no audio field, so audio cannot reach a provider.
public struct EnhancementInput: Decodable, Equatable, Sendable {
    public struct Segment: Decodable, Equatable, Sendable {
        public let channel: Channel
        /// Meeting-relative seconds.
        public let startSeconds: Double
        public let endSeconds: Double
        public let text: String

        public init(channel: Channel, startSeconds: Double, endSeconds: Double, text: String) {
            self.channel = channel
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
            self.text = text
        }
    }

    /// Attendee display names only. Emails are never sent.
    public struct Event: Decodable, Equatable, Sendable {
        public let title: String
        public let attendees: [String]

        public init(title: String, attendees: [String]) {
            self.title = title
            self.attendees = attendees
        }
    }

    /// BCP 47, such as "pt-BR".
    public let language: String
    public let event: Event?
    public let typedNotes: String
    /// Final segments only.
    public let segments: [Segment]

    public init(language: String, event: Event?, typedNotes: String, segments: [Segment]) {
        self.language = language
        self.event = event
        self.typedNotes = typedNotes
        self.segments = segments
    }
}

/// The model's reply to prompt version 3. Decoding is strict, so a value of this type is never a patched-up guess.
public struct EnhancedNoteV3: Equatable, Sendable {
    public struct Decision: Equatable, Sendable {
        public let text: String
        /// The transcript line or typed-notes excerpt the model cited, checked against what it was sent;
        /// nil when it cited nothing that checks out.
        public let source: NoteBlock.Source?

        public init(text: String, source: NoteBlock.Source? = nil) {
            self.text = text
            self.source = source
        }
    }

    public struct ActionItem: Equatable, Sendable {
        public let text: String
        public let owner: String?
        /// As `Decision.source`.
        public let source: NoteBlock.Source?

        public init(text: String, owner: String?, source: NoteBlock.Source? = nil) {
            self.text = text
            self.owner = owner
            self.source = source
        }
    }

    public let title: String
    public let summary: [String]
    public let decisions: [Decision]
    public let actionItems: [ActionItem]
    public let openQuestions: [String]

    /// Throws `invalidOutput` on prose, invalid JSON, a missing key, a wrong type, an empty summary or an empty
    /// string. `sent` is how many transcript lines the prompt carried. A line citation that is absent, outside them,
    /// or repeated leaves its item uncited, and so does a typed-notes excerpt that is not exactly once in the typed
    /// notes; a valid line wins over an excerpt. An owner the input never mentions becomes nil; the item stays.
    public static func parse(_ reply: String, input: EnhancementInput, sent: Int) throws -> EnhancedNoteV3 {
        let wire: Wire
        do {
            wire = try JSONDecoder().decode(Wire.self, from: Data(ValidationGate.stripArtifacts(reply).utf8))
        } catch let error as DecodingError {
            throw EnhancementError.invalidOutput(reason(error))
        }
        let known = ([input.typedNotes] + input.segments.map(\.text) + (input.event?.attendees ?? [])).joined(separator: "\n")
        let lines = Array(input.segments.prefix(sent))
        return EnhancedNoteV3(
            title: wire.title, summary: wire.summary,
            decisions: wire.decisions.map { Decision(text: $0.text, source: source($0, lines: lines, typedNotes: input.typedNotes)) },
            actionItems: wire.actionItems.map { item in
                ActionItem(
                    text: item.text,
                    owner: item.owner.flatMap { known.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) == nil ? nil : $0 },
                    source: source(item, lines: lines, typedNotes: input.typedNotes))
            },
            openQuestions: wire.openQuestions)
    }

    private static func source(_ item: Wire.Item, lines: [EnhancementInput.Segment], typedNotes: String) -> NoteBlock.Source? {
        cited(item.sources, in: lines).map(NoteBlock.Source.init) ?? quoted(item.notesExcerpt, in: typedNotes)
    }

    /// The typed notes' own text for an excerpt that occurs there exactly once, whitespace runs compared as one space.
    static func quoted(_ excerpt: String?, in typedNotes: String) -> NoteBlock.Source? {
        guard let excerpt, let range = NoteBlock.Source.onlyRange(of: excerpt, in: typedNotes) else { return nil }
        return .typedNotes(excerpt: String(typedNotes[range]))
    }

    /// The earliest line cited, when every number names a line that was sent and none repeats.
    /// ponytail: keeps one source per item; store them all if the workspace ever shows several.
    static func cited(_ numbers: [Int]?, in lines: [EnhancementInput.Segment]) -> EnhancementInput.Segment? {
        guard let numbers, let first = numbers.min(), Set(numbers).count == numbers.count,
              numbers.allSatisfy({ lines.indices.contains($0 - 1) }) else { return nil }
        return lines[first - 1]
    }

    private static func reason(_ error: DecodingError) -> String {
        switch error {
        case .dataCorrupted: "not JSON"
        case let .keyNotFound(key, _): "missing \(key.stringValue)"
        case let .typeMismatch(_, context), let .valueNotFound(_, context):
            "wrong type at \(context.codingPath.last?.stringValue ?? "top level")"
        @unknown default: "unreadable"
        }
    }

    /// The reply as sent, before citations are checked against the input.
    private struct Wire: Decodable {
        struct Item: Decodable {
            let text: String
            let owner: String?
            let sources: [Int]?
            let notesExcerpt: String?

            private enum CodingKeys: String, CodingKey { case text, owner, sources, notesExcerpt }

            init(from decoder: Decoder) throws {
                // A bare string is an item without a citation, the version 1 shape a model may still send.
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    (self.text, owner, sources, notesExcerpt) = (text, nil, nil, nil)
                    return
                }
                let container = try decoder.container(keyedBy: CodingKeys.self)
                text = try container.decode(String.self, forKey: .text)
                owner = try container.decodeIfPresent(String.self, forKey: .owner)
                // Citations that are not a list of numbers cost only the citation.
                sources = try? container.decodeIfPresent([Int].self, forKey: .sources)
                notesExcerpt = try? container.decodeIfPresent(String.self, forKey: .notesExcerpt)
            }
        }

        let title: String
        let summary: [String]
        let decisions: [Item]
        let actionItems: [Item]
        let openQuestions: [String]

        private enum CodingKeys: String, CodingKey { case title, summary, decisions, actionItems, openQuestions }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            title = try container.decode(String.self, forKey: .title)
            summary = try container.decode([String].self, forKey: .summary)
            decisions = try container.decode([Item].self, forKey: .decisions)
            actionItems = try container.decode([Item].self, forKey: .actionItems)
            openQuestions = try container.decode([String].self, forKey: .openQuestions)
            guard !summary.isEmpty else { throw EnhancementError.invalidOutput("empty summary") }
            let items = (decisions + actionItems).flatMap { [$0.text] + ($0.owner.map { [$0] } ?? []) }
            if ([title] + summary + openQuestions + items).contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                throw EnhancementError.invalidOutput("empty string")
            }
        }
    }
}

/// One enhancement, ready to store with the prompt version, provider and model.
public struct Enhancement: Equatable, Sendable {
    /// Always the input's typed notes, never model output, so the model cannot drop or rewrite them.
    public let typedNotes: String
    public let note: EnhancedNoteV3
    public let usage: Usage?
    /// Start of the first segment the budget left out; nil when the whole transcript was sent.
    public let truncatedAt: Double?
}

/// Renders the prompt, makes one provider call and parses the reply strictly.
public struct Enhancer: Sendable {
    let client: any LLMClient
    let budgetTokens: Int

    public init(client: any LLMClient, budgetTokens: Int) {
        self.client = client
        self.budgetTokens = budgetTokens
    }

    public func enhance(_ input: EnhancementInput) async throws -> Enhancement {
        let rendered = NoteEnhancementPromptV3.render(input, budgetTokens: budgetTokens)
        let completion = try await client.complete(rendered.prompt)
        return Enhancement(typedNotes: input.typedNotes, note: try EnhancedNoteV3.parse(completion.text, input: input, sent: rendered.sent),
                           usage: completion.usage, truncatedAt: rendered.truncatedAt)
    }
}
