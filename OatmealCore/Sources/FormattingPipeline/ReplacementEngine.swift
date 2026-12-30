// Copyright 2026 Google LLC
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
// Modified by Artur Lima for Oatmeal, 2026.

import Foundation

/// Deterministic post-model replacement layer (§3.7): the dictionary's guarantee.
/// The cleanup prompt *suggests* spellings to the model; this layer *enforces* the
/// explicit wrong→right rules afterward. Longest-match-first, word-boundary,
/// case-preserving (ALL-CAPS / Title / lower propagation).
public enum ReplacementEngine {
    public struct Rule: Codable, Equatable, Sendable {
        public var wrong: String
        public var right: String

        public init(wrong: String, right: String) {
            self.wrong = wrong
            self.right = right
        }
    }

    public static func apply(_ rules: [Rule], to text: String) -> String {
        guard !rules.isEmpty else { return text }
        var result = text
        // Longest wrong-form first so "gemini api" wins over "gemini".
        for rule in rules.sorted(by: { $0.wrong.count > $1.wrong.count }) {
            guard !rule.wrong.isEmpty else { continue }
            // Lookarounds instead of \b: word boundaries silently never match when
            // the wrong form starts/ends with punctuation ("e.g.", "c++") (audit L21).
            let pattern = "(?<![\\w])\(NSRegularExpression.escapedPattern(for: rule.wrong))(?![\\w])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for match in matches {
                guard let range = Range(match.range, in: result) else { continue }
                let original = String(result[range])
                result.replaceSubrange(range, with: propagateCase(from: original, to: rule.right, wrong: rule.wrong))
            }
        }
        return result
    }


    /// Repairs dictionary terms the on-device recogniser almost got right.
    ///
    /// `SpeechTranscriber` ignores `contextualStrings`, so a term cannot be
    /// biased into the recogniser the way the cloud path spells it through the
    /// cleanup prompt. Near-misses are repaired afterwards instead:
    /// "Kubernates" → "Kubernetes", "speech analyzer" → "SpeechAnalyzer".
    ///
    /// Near-misses only. A term the recogniser loses outright ("kubectl" heard
    /// as "Quebec to") sits past any edit distance that stays safe on ordinary
    /// prose, and needs an explicit wrong→right rule.
    public static func applyVocabulary(_ terms: [String], to text: String) -> String {
        let candidates = terms.map { (term: $0, key: normalized($0)) }.filter { !$0.key.isEmpty }
        guard !candidates.isEmpty else { return text }
        let words = wordRanges(in: text)
        guard !words.isEmpty else { return text }

        var replacements: [(range: Range<String.Index>, term: String)] = []
        var consumed = Set<Int>()
        // Widest window first, so "speech analyzer" wins over "speech" alone.
        for size in stride(from: maximumWindowWords, through: 1, by: -1) {
            for start in words.indices.dropLast(size - 1) where !consumed.contains(start) {
                let window = start..<(start + size)
                guard window.allSatisfy({ !consumed.contains($0) }) else { continue }
                let span = words[start].lowerBound..<words[start + size - 1].upperBound
                guard let term = bestMatch(for: normalized(String(text[span])), among: candidates) else { continue }
                replacements.append((span, term))
                consumed.formUnion(window)
            }
        }

        var result = ""
        var cursor = text.startIndex
        for replacement in replacements.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            result += text[cursor..<replacement.range.lowerBound] + replacement.term
            cursor = replacement.range.upperBound
        }
        return result + text[cursor...]
    }

    /// Calibration knobs. A shorter term or a looser budget starts rewriting
    /// ordinary English: at length 6 and budget 1, "clause" becomes "Claude".
    private static let minimumFuzzyTermLength = 8
    private static let maximumWindowWords = 3

    /// The closest term within its edit budget, or nil. Terms below the fuzzy
    /// length floor get a budget of zero, which still repairs casing and spacing
    /// ("GRPC" → "gRPC") because those normalize to distance zero.
    private static func bestMatch(for key: String, among candidates: [(term: String, key: String)]) -> String? {
        var best: (term: String, distance: Int)?
        for candidate in candidates {
            let budget = candidate.key.count >= minimumFuzzyTermLength ? max(1, candidate.key.count / 6) : 0
            guard abs(key.count - candidate.key.count) <= budget else { continue }
            let distance = editDistance(key, candidate.key)
            guard distance <= budget, distance < best?.distance ?? Int.max else { continue }
            best = (candidate.term, distance)
        }
        return best?.term
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func wordRanges(in text: String) -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}]+") else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    /// ponytail: plain Levenshtein over windows x terms. A dictation utterance is
    /// short and the dictionary caps at 100, so the quadratic never shows.
    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1]
                    ? previous[j - 1]
                    : Swift.min(previous[j - 1], previous[j], current[j - 1]) + 1
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// "KUBERNETES"→"GRPC" stays caps; "Kubernetes"→"GRPC"… follows the rule's
    /// canonical casing unless the match was ALL-CAPS or the rule carries
    /// EXPLICIT casing. A rule is explicitly cased when its right side contains
    /// uppercase (gRPC, iPhone) — or when its WRONG side does ("NPM"→"npm" is a
    /// deliberate lowercase rule; ALL-CAPS propagation would silently undo it).
    static func propagateCase(from original: String, to replacement: String, wrong: String = "") -> String {
        let hasExplicitCasing = replacement.dropFirst().contains(where: { $0.isUppercase })
            || replacement.first?.isUppercase == true
            || wrong.contains(where: { $0.isUppercase })
            || (!wrong.isEmpty && wrong.lowercased() == replacement.lowercased())
        if hasExplicitCasing {
            return replacement // dictionary term carries its own casing (gRPC, iPhone)
        }
        if original == original.uppercased(), original.count > 1 {
            return replacement.uppercased()
        }
        if original.first?.isUppercase == true {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }
}
