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

import AVFoundation
import Foundation

/// Batch transcription over the streaming protocol: reads a recording in
/// chunks, feeds one stream unpaced and joins the finals.
///
///   CAF → engine → ReplacementEngine → inserted text.
///
/// Used only for on-device engines, so nothing leaves the machine. There is no
/// cleanup stage, so `rawTranscript` and `cleanedTranscript` differ only by the
/// Dictionary: the wrong→right rules, which are a hard guarantee on every path,
/// then a fuzzy pass that repairs terms the recogniser almost got right.
public struct FileTranscriber: TranscriptionServicing {
    private let engine: any TranscriptionEngine
    /// Used when the recording does not say which language it is in.
    private let locale: Locale
    private let replacementRules: @Sendable () -> [ReplacementEngine.Rule]
    private let vocabulary: @Sendable () -> [String]
    /// Starts the missing model's install. The app passes its one installer, which de-duplicates.
    private let install: @Sendable (Locale) -> Void

    public init(
        engine: any TranscriptionEngine,
        locale: Locale,
        replacementRules: @escaping @Sendable () -> [ReplacementEngine.Rule] = {
            DictionaryStore().replacementRules()
        },
        vocabulary: @escaping @Sendable () -> [String] = { DictionaryStore().vocabulary() },
        install: (@Sendable (Locale) -> Void)? = nil
    ) {
        self.engine = engine
        self.locale = locale
        self.replacementRules = replacementRules
        self.vocabulary = vocabulary
        self.install = install ?? { [engine] in Self.installInBackground(engine, $0) }
    }

    public func transcribe(
        audioURL: URL, durationSeconds: Double, context: DictationContext
    ) async throws -> TranscriptionResult {
        let started = ContinuousClock.now
        let locale = context.locale ?? self.locale
        let stream: any TranscriptionStream
        do {
            stream = try await engine.start(locale: locale, partials: false)
        } catch TranscriptionError.speechModelNotInstalled {
            install(locale)
            throw TranscriptionError.speechModelNotInstalled
        }

        let finals = Task {
            try await stream.segments.reduce(into: [Segment]()) { if $1.isFinal { $0.append($1) } }
        }
        do {
            let file = try AVAudioFile(forReading: audioURL)
            let chunk = AVAudioFrameCount(file.processingFormat.sampleRate)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            while file.framePosition < file.length {
                try file.read(into: buffer)
                stream.feed(buffer)
            }
            try await stream.finish()
        } catch {
            stream.cancel()
            throw error
        }
        let segments = try await finals.value
        Log.transcription.info(
            "on-device decode \(started.duration(to: .now).milliseconds)ms for \(String(format: "%.1f", durationSeconds))s audio")

        let raw = segments.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            // The coordinator classifies silence vs dropped-transcript by energy.
            throw TranscriptionError.emptyTranscript
        }
        let confidences = segments.compactMap(\.confidence)
        return TranscriptionResult(
            rawTranscript: raw,
            cleanedTranscript: ReplacementEngine.applyVocabulary(
                vocabulary(), to: ReplacementEngine.apply(replacementRules(), to: raw)),
            modelID: "\(engine.id.rawValue)/\(locale.identifier)",
            providerID: .local,
            meanConfidence: confidences.isEmpty ? nil : confidences.reduce(0, +) / Double(confidences.count))
    }

    /// The user chose on-device, so fetch its model rather than answer with
    /// cloud (architecture doc section 9). This decode still fails, visibly.
    /// For callers without the app's installer, which shows progress and de-duplicates.
    private static func installInBackground(_ engine: any TranscriptionEngine, _ locale: Locale) {
        Task {
            do {
                try await engine.prepare(for: locale) { _ in }
                Log.transcription.info("speech model installed for \(locale.identifier, privacy: .public)")
            } catch {
                Log.transcription.error("speech model install failed: \(error)")
            }
        }
    }
}

private extension Duration {
    var milliseconds: Int { Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000) }
}
