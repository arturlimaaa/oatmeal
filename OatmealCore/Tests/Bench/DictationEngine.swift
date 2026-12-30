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

import AVFoundation
import Speech
@testable import OatmealCore

/// Bench-only row: `DictationTranscriber` through the Apple stream. It ships
/// nowhere, so it has no `EngineID` of its own and reports `.appleSpeech`.
struct DictationEngine: TranscriptionEngine {
    var id: EngineID { .appleSpeech }

    func assetStatus(for locale: Locale) async -> AssetStatus {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: locale) else { return .unsupportedLocale }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [Self.transcriber(locale, partials: false)])
        return format == nil ? .needsDownload : .ready
    }

    func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TranscriptionError.speechLocaleUnsupported
        }
        try await AssetInventory.reserve(locale: locale)
        try await AssetInventory.assetInstallationRequest(supporting: [Self.transcriber(locale, partials: false)])?
            .downloadAndInstall()
        progress(1)
    }

    func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TranscriptionError.speechLocaleUnsupported
        }
        let transcriber = Self.transcriber(locale, partials: partials)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriptionError.speechModelNotInstalled
        }
        _ = try? await AssetInventory.reserve(locale: locale)
        let analyzer = SpeechAnalyzer(
            modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        try await analyzer.prepareToAnalyze(in: format)
        let segments = transcriber.results.map {
            Segment(
                start: $0.range.start.seconds, end: $0.range.end.seconds, text: String($0.text.characters),
                isFinal: $0.isFinal, confidence: nil, engineID: .appleSpeech)
        }
        return try await AppleSpeechStream.start(analyzer, results: segments, format: format)
    }

    private static func transcriber(_ locale: Locale, partials: Bool) -> DictationTranscriber {
        DictationTranscriber(locale: locale, preset: partials ? .progressiveShortDictation : .shortDictation)
    }
}
