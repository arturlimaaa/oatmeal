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

/// PRD 06 oracle: search latency over its fixture queries against 200 meetings of
/// 500 segments. A measurement, not a gate; PRD 06 proposes a 50 ms p95 ceiling.
final class SearchBenchTests: XCTestCase {
    private static let queries = [
        "budget", "orcamento", "orçamento", "orçam", "reuniao", "decisao lancamento", "cafe", "slack", "xyzzy",
    ]
    /// One line in 20 holds a fixture word, so a common query matches 5,000 segments.
    private static let lines = [
        "We need to cut the budget by ten percent", "Precisamos revisar o orçamento",
        "A reunião com o time de vendas foi ontem", "Decisão: lançamento em março",
        "Vamos tomar um café amanhã", "Ship the release notes before the standup",
    ] + (1...14).map { "Filler sentence number \($0) about the quarterly roadmap and hiring plans" }

    func testSearchLatencyOverOneHundredThousandSegments() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OATMEAL_BENCH"] == "1", "set OATMEAL_BENCH=1 to run the bake-off")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SearchBench-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        for meeting in 0..<200 {
            var meta = MeetingMeta(id: UUID(), startedAt: Date(), title: "Meeting \(meeting)", locale: "en-US", keepAudio: false)
            meta.record(.done)
            try store.upsertMeeting(meta.record(folder: root))
            try store.replaceSegments(of: meta.id.uuidString, with: (0..<500).map { index in
                MeetingSegment(
                    channel: index.isMultiple(of: 2) ? .me : .them, start: Double(index) * 3, end: Double(index) * 3 + 2.5,
                    text: Self.lines[(meeting * 500 + index) % Self.lines.count], engineID: .appleSpeech, confidence: nil
                ).record(meetingID: meta.id)
            })
        }
        let clock = ContinuousClock()
        var samples: [Double] = []

        for _ in 0..<20 {
            for query in Self.queries {
                samples.append(clock.measure { _ = store.search(query) } / .milliseconds(1))
            }
        }

        let sorted = samples.sorted()
        let p50 = sorted[sorted.count / 2], p95 = sorted[Int((0.95 * Double(sorted.count)).rounded(.up)) - 1]
        print(String(format: "search over 100000 segments: p50 %.1f ms, p95 %.1f ms, %d samples", p50, p95, samples.count))
        XCTAssertEqual(store.search("budget").count, 50, "a common word fills the 50-hit cap")
    }
}
