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

/// Words under PRD 01 section 6: NFC, lowercase, punctuation stripped, number
/// words as digits, fillers dropped. Accents stay, because "é" and "e" differ.
func normalizedWords(_ text: String, locale: Locale) -> [String] {
    let pt = locale.language.languageCode == .portuguese
    func sub(_ s: String, _ pattern: String, _ template: String) -> String {
        s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
    var s = text.precomposedStringWithCanonicalMapping.lowercased(with: locale).replacingOccurrences(of: "’", with: "'")
    if pt { s = sub(sub(s, #"(?<!\p{L})é(\.\.\.|…)"#, " "), #",\s*tipo\s*,"#, ",") }
    let amount = #"(\d(?:[\d.,]*\d)?)"#
    s = sub(s, #"r\$\s?"# + amount, "$1 reais")
    s = sub(s, #"\$\s?"# + amount, "$1 dollars")
    s = sub(s, #"(\d)\s?%"#, pt ? "$1 por cento" : "$1 percent")
    s = sub(s, pt ? #"(?<=\d)\.(?=\d{3}(?!\d))"# : #"(?<=\d),(?=\d{3}(?!\d))"#, "")
    s = sub(s, #"(?<!\p{L})'|'(?!\p{L})"#, " ")
    s = sub(s, #"[^\p{L}\p{N}\s'.,]"#, " ")
    s = sub(s, #"(?<!\d)[.,]|[.,](?!\d)"#, " ")
    let fillers: Set = pt ? ["hum"] : ["uh", "um", "hum"]
    return digits(s.split(whereSeparator: \.isWhitespace).map(String.init), locale: locale)
        .filter { !fillers.contains($0) }
}

/// Spelled-out numbers, and a digit followed by a scale word, become one digit token.
private func digits(_ words: [String], locale: Locale) -> [String] {
    let spell = NumberFormatter()
    spell.locale = locale
    spell.numberStyle = .spellOut
    let pt = locale.language.languageCode == .portuguese
    let scales = pt
        ? ["mil": 1_000, "milhão": 1_000_000, "milhões": 1_000_000, "bilhão": 1_000_000_000, "bilhões": 1_000_000_000]
        : ["thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000]
    // ICU formats only the masculine forms, so the feminine ones are listed.
    let feminine = pt ? ["uma": 1, "duas": 2] : [:]
    func canonical(_ s: String) -> String {
        s.replacingOccurrences(of: "-", with: " ").split(separator: " ").filter { $0 != "and" }.joined(separator: " ")
    }
    // ICU's lenient parse reads "forty five" as 4005, so a parse counts only if it formats back to the same words.
    func value(_ phrase: String) -> Int? {
        guard let n = spell.number(from: phrase)?.intValue, let back = spell.string(from: n as NSNumber),
              canonical(back) == canonical(phrase) else { return nil }
        return n
    }
    func single(_ word: String) -> Int? { value(word) ?? feminine[word] }
    func span(_ words: ArraySlice<String>) -> Int? {
        // A trailing "and" would vanish in `canonical`, swallowing the word.
        guard let first = words.first, single(first) != nil, words.last != "and" else { return nil }
        if words.count == 1 { return single(first) }
        // "twenty one" formats as "twenty-one"
        let phrase = zip(words, words.dropFirst().map(Optional.some) + [nil]).map { word, next in
            guard let next, let tens = single(word), let unit = single(next),
                  tens % 10 == 0, (20...90).contains(tens), (1...9).contains(unit) else { return word + " " }
            return word + "-"
        }.joined()
        return value(String(phrase.dropLast()))
    }
    var out: [String] = []
    var i = 0
    while i < words.count {
        if let n = Int(words[i]), i + 1 < words.count, let scale = scales[words[i + 1]] {
            out.append(String(n * scale))
            i += 2
            continue
        }
        let longest = stride(from: min(words.count, i + 10), to: i, by: -1).lazy
            .compactMap { end in span(words[i..<end]).map { (value: $0, end: end) } }.first
        out.append(longest.map { String($0.value) } ?? words[i])
        i = longest?.end ?? i + 1
    }
    return out
}

/// Word edits against the reference, plus how many of its digit-written
/// numbers and mid-sentence capitalized words (names, products, jargon) the
/// hypothesis lacks.
struct Score: Equatable, Encodable {
    var words = 0, edits = 0, numbers = 0, numberErrors = 0, terms = 0, termErrors = 0
    var wer: Double { words == 0 ? 0 : Double(edits) / Double(words) }

    /// Corpus totals: WER is total edits over total reference words, not a mean of per-file WER.
    static func + (a: Score, b: Score) -> Score {
        Score(
            words: a.words + b.words, edits: a.edits + b.edits, numbers: a.numbers + b.numbers,
            numberErrors: a.numberErrors + b.numberErrors, terms: a.terms + b.terms,
            termErrors: a.termErrors + b.termErrors)
    }

    private enum CodingKeys: String, CodingKey { case words, edits, wer, numbers, numberErrors, terms, termErrors }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(words, forKey: .words)
        try c.encode(edits, forKey: .edits)
        try c.encode((wer * 10_000).rounded() / 10_000, forKey: .wer)
        try c.encode(numbers, forKey: .numbers)
        try c.encode(numberErrors, forKey: .numberErrors)
        try c.encode(terms, forKey: .terms)
        try c.encode(termErrors, forKey: .termErrors)
    }
}

func score(reference: String, hypothesis: String, locale: Locale) -> Score {
    let ref = normalizedWords(reference, locale: locale)
    let hyp = normalizedWords(hypothesis, locale: locale)
    let raw = reference.split(whereSeparator: \.isWhitespace).map(String.init)
    let bare = { (w: String) in w.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
    let hasDigit = { (w: String) in w.contains { $0.isASCII && $0.isNumber } }
    let numbers = raw.indices.filter { hasDigit(raw[$0]) }.flatMap { i in
        // A pair that normalizes to one token is a number and its scale word, as in "25 mil".
        let pair = i + 1 < raw.count ? normalizedWords(raw[i] + " " + raw[i + 1], locale: locale) : []
        return (pair.count == 1 ? pair : normalizedWords(raw[i], locale: locale)).filter(hasDigit)
    }
    let terms = raw.indices.dropFirst().filter { i in
        let word = bare(raw[i])
        let previous = raw[i - 1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]"))
        return word.count > 1 && word.first?.isUppercase == true && !".!?:".contains(previous.last ?? " ")
    }.flatMap { normalizedWords(bare(raw[$0]), locale: locale) }
    return Score(
        words: ref.count, edits: editDistance(ref, hyp), numbers: numbers.count,
        numberErrors: missing(numbers, from: hyp), terms: terms.count, termErrors: missing(terms, from: hyp))
}

private func missing(_ expected: [String], from words: [String]) -> Int {
    var pool = Dictionary(words.map { ($0, 1) }, uniquingKeysWith: +)
    return expected.filter { word in
        guard let left = pool[word], left > 0 else { return true }
        pool[word] = left - 1
        return false
    }.count
}

private func editDistance(_ a: [String], _ b: [String]) -> Int {
    var row = Array(0...b.count)
    for i in a.indices {
        var diagonal = row[0]
        row[0] = i + 1
        for j in b.indices {
            let above = row[j + 1]
            row[j + 1] = min(above + 1, row[j] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
            diagonal = above
        }
    }
    return row[b.count]
}
