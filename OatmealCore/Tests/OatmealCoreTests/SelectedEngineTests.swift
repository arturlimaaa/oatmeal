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

/// Settings › Dictation › Engine (PRD 05): Parakeet runs only from a model already on disk.
final class SelectedEngineTests: XCTestCase {
    /// Records which engine was asked to start or prepare.
    final class RecordingEngine: TranscriptionEngine, @unchecked Sendable {
        let id: EngineID
        private let lock = NSLock()
        private var _calls: [String] = []
        var calls: [String] { lock.withLock { _calls } }

        init(_ id: EngineID) { self.id = id }

        func assetStatus(for locale: Locale) async -> AssetStatus { .ready }

        func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
            lock.withLock { _calls.append("prepare") }
        }

        func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
            lock.withLock { _calls.append("start") }
            throw TranscriptionError.speechModelNotInstalled
        }
    }

    private let locale = Locale(identifier: "en-US")

    private func run(useParakeet: Bool) async -> (apple: [String], parakeet: [String], id: EngineID) {
        let apple = RecordingEngine(.appleSpeech)
        let parakeet = RecordingEngine(.parakeet)
        let engine = SelectedEngine(apple: apple, parakeet: parakeet, useParakeet: { useParakeet })
        _ = try? await engine.start(locale: locale, partials: false)
        try? await engine.prepare(for: locale) { _ in }
        return (apple.calls, parakeet.calls, engine.id)
    }

    func testAppleRunsWhenParakeetIsNotInUse() async {
        let result = await run(useParakeet: false)

        XCTAssertEqual([result.apple, result.parakeet], [["start", "prepare"], []])
    }

    /// Choosing Parakeet must never start its 470 MB download, so `prepare` stays with Apple.
    func testParakeetStartsButNeverPrepares() async {
        let result = await run(useParakeet: true)

        XCTAssertEqual([result.apple, result.parakeet], [["prepare"], ["start"]])
    }

    func testIdNamesTheEngineThatRuns() async {
        let apple = await run(useParakeet: false).id
        let parakeet = await run(useParakeet: true).id

        XCTAssertEqual([apple, parakeet], [.appleSpeech, .parakeet])
    }
}
