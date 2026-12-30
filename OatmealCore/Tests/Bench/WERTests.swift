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

/// PRD 01 section 6 normalization: one rule set for reference and hypothesis.
final class WERTests: XCTestCase {
    private let en = Locale(identifier: "en_US")
    private let pt = Locale(identifier: "pt_BR")

    func testSpelledEnglishNumbersBecomeDigits() {
        XCTAssertEqual(
            normalizedWords("Twenty one, twenty-one and one hundred and five, four hundred", locale: en),
            ["21", "21", "and", "105", "400"])
    }

    func testSpelledPortugueseNumbersBecomeDigits() {
        XCTAssertEqual(
            normalizedWords("Vinte e um, duas e vinte e cinco mil", locale: pt),
            ["21", "2", "e", "25000"])
    }

    /// ICU's lenient parse reads "forty five" as 4005, so a span must format back to itself.
    func testWordsThatOnlyParseLenientlyStayAsSeparateNumbers() {
        XCTAssertEqual(normalizedWords("one two three, first", locale: en), ["1", "2", "3", "first"])
    }

    func testMoneyMatchesAcrossNotations() {
        let cases = [("R$25.000", pt), ("25 mil reais", pt), ("vinte e cinco mil reais", pt), ("$1,200", en), ("1200 dollars", en)]

        XCTAssertEqual(
            cases.map { normalizedWords($0.0, locale: $0.1) },
            [["25000", "reais"], ["25000", "reais"], ["25000", "reais"], ["1200", "dollars"], ["1200", "dollars"]])
    }

    func testGroupingSeparatorsDropAndDecimalSeparatorsStay() {
        XCTAssertEqual(
            [normalizedWords("1,040,000 and 3.5.", locale: en), normalizedWords("40.000 e 3,5.", locale: pt)],
            [["1040000", "and", "3.5"], ["40000", "e", "3,5"]])
    }

    func testPercentSignReadsAsAWord() {
        XCTAssertEqual(
            [normalizedWords("45%", locale: en), normalizedWords("45 %", locale: pt)],
            [["45", "percent"], ["45", "por", "cento"]])
    }

    func testAccentsAreKeptAndCaseIsFolded() {
        XCTAssertEqual(normalizedWords("Está É e cafe\u{301}", locale: pt), ["está", "é", "e", "café"])
    }

    func testPunctuationIsStrippedAndHyphensSplitWords() {
        XCTAssertEqual(
            normalizedWords("Well-known, (end). \"Quoted\"! “Curly” — dash", locale: en),
            ["well", "known", "end", "quoted", "curly", "dash"])
    }

    func testApostropheInsideAWordIsKept() {
        XCTAssertEqual(
            normalizedWords("Don’t say 'captain's' twice", locale: en), ["don't", "say", "captain's", "twice"])
    }

    func testFillersAreDropped() {
        XCTAssertEqual(
            [normalizedWords("Um, so uh yes", locale: en), normalizedWords("Hum, é... bom, tipo, isso é um", locale: pt)],
            [["so", "yes"], ["bom", "isso", "é", "1"]])
    }

    func testWERCountsSubstitutionsDeletionsAndInsertions() {
        XCTAssertEqual(score(reference: "the cat sat down", hypothesis: "the dog sat down now", locale: en).wer, 0.5)
    }

    /// Per-file WER would average 1.0 and 0.0 to 0.5.
    func testCorpusWERIsTotalEditsOverTotalReferenceWords() {
        let total = score(reference: "hello", hypothesis: "yellow", locale: en)
            + score(reference: "the cat sat on the mat by the door", hypothesis: "the cat sat on the mat by the door", locale: en)

        XCTAssertEqual(total.wer, 0.1)
    }

    func testNumberErrorsCountReferenceDigitsMissingFromTheHypothesis() {
        let s = score(
            reference: "O orçamento foi de 25 mil reais na sala 3.",
            hypothesis: "O orçamento foi de 5.000 reais na sala três", locale: pt)

        XCTAssertEqual([s.numbers, s.numberErrors], [2, 1])
    }

    func testTermErrorsCountMidSentenceCapitalizedWordsMissingFromTheHypothesis() {
        let s = score(
            reference: "We moved PostgreSQL to Kubernetes. Then I left.",
            hypothesis: "we moved postgres to kubernetes then i left", locale: en)

        XCTAssertEqual([s.terms, s.termErrors], [2, 1])
    }
}
