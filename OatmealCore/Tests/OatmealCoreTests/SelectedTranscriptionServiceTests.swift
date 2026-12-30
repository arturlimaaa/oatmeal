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

import os
import XCTest
@testable import OatmealCore

final class SelectedTranscriptionServiceTests: XCTestCase {
    private struct Stub: TranscriptionServicing {
        let id: TranscriptionProviderID
        func transcribe(audioURL: URL, durationSeconds: Double, context: DictationContext) async throws -> TranscriptionResult {
            TranscriptionResult(rawTranscript: "r", cleanedTranscript: "c", modelID: "m", providerID: id)
        }
    }

    /// An on-device engine that cannot run yet, as on a Mac without the locale's model.
    private struct NotReadyEngine: TranscriptionEngine {
        let error: TranscriptionError
        var onPrepare: @Sendable (Locale) -> Void = { _ in }
        var id: EngineID { .appleSpeech }
        func assetStatus(for locale: Locale) async -> AssetStatus {
            error == .speechModelNotInstalled ? .needsDownload : .unsupportedLocale
        }
        func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
            onPrepare(locale)
        }
        func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream { throw error }
    }

    private func transcribe(
        selection: TranscriptionProviderID,
        local: TranscriptionServicing = Stub(id: .local)
    ) async -> Result<TranscriptionProviderID, TranscriptionError> {
        let service = SelectedTranscriptionService(
            cloud: Stub(id: .gemini), local: local, selection: { selection })
        do {
            return .success(try await service
                .transcribe(audioURL: URL(fileURLWithPath: "/dev/null"),
                            durationSeconds: 1, context: DictationContext())
                .providerID)
        } catch {
            // A foreign error still fails the comparison, with its description.
            return .failure(error as? TranscriptionError ?? .badRequest("unexpected \(error)"))
        }
    }

    private func onDevice(_ engine: NotReadyEngine) -> FileTranscriber {
        FileTranscriber(engine: engine, locale: Locale(identifier: "en-US"))
    }

    func testLocalSelectionUsesTheOnDeviceProvider() async {
        let used = await transcribe(selection: .local)
        XCTAssertEqual(used, .success(.local))
    }

    func testCloudSelectionUsesGemini() async {
        let used = await transcribe(selection: .gemini)
        XCTAssertEqual(used, .success(.gemini))
    }

    /// Cloud runs only when the user selected it: architecture doc section 9
    /// and PRD README owner decision 2. Audio must not reach Gemini because a
    /// key happens to be stored.
    func testMissingOnDeviceModelFailsInsteadOfUsingCloud() async {
        let used = await transcribe(
            selection: .local, local: onDevice(NotReadyEngine(error: .speechModelNotInstalled)))
        XCTAssertEqual(used, .failure(.speechModelNotInstalled))
    }

    func testUnsupportedOnDeviceLocaleFailsInsteadOfUsingCloud() async {
        let used = await transcribe(
            selection: .local, local: onDevice(NotReadyEngine(error: .speechLocaleUnsupported)))
        XCTAssertEqual(used, .failure(.speechLocaleUnsupported))
    }

    func testMissingOnDeviceModelStartsTheInstall() async {
        let installing = expectation(description: "install started")
        let engine = NotReadyEngine(
            error: .speechModelNotInstalled, onPrepare: { _ in installing.fulfill() })

        _ = await transcribe(selection: .local, local: onDevice(engine))

        await fulfillment(of: [installing], timeout: 2)
    }

    /// The note is a claim about where audio goes. Wrong text here is a privacy
    /// bug, not a copy bug.
    func testNoteStatesWhereAudioActuallyGoes() {
        let notes = [
            TranscriptionProviderID.local.note,
            TranscriptionProviderID.gemini.note,
        ]

        XCTAssertEqual(notes, [
            "Audio never leaves your Mac",
            "Audio is sent to Google for transcription",
        ])
    }

    func testSelectionIsReadPerCallNotCached() async throws {
        let selection = OSAllocatedUnfairLock(initialState: TranscriptionProviderID.gemini)
        let service = SelectedTranscriptionService(
            cloud: Stub(id: .gemini), local: Stub(id: .local),
            selection: { selection.withLock { $0 } })
        func run() async throws -> TranscriptionProviderID {
            try await service.transcribe(audioURL: URL(fileURLWithPath: "/dev/null"),
                                         durationSeconds: 1, context: DictationContext()).providerID
        }

        let first = try await run()
        selection.withLock { $0 = .local }
        let second = try await run()

        XCTAssertEqual([first, second], [.gemini, .local])
    }

    // MARK: - Key requirement

    func testCloudNeedsAKeyAndOnDeviceDoesNot() {
        let needs = TranscriptionProviderID.allCases.map { $0.requiresAPIKey(hasKey: false) }
        XCTAssertEqual(needs, [true, false])
    }

    func testCloudWithAKeyNeedsNothing() {
        XCTAssertFalse(TranscriptionProviderID.gemini.requiresAPIKey(hasKey: true))
    }

}
