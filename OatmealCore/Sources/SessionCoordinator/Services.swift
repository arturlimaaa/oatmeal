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

/// Transcription seam. Cloud and on-device providers both conform; tests use fakes.
public protocol TranscriptionServicing: Sendable {
    /// Returns (rawTranscript, cleanedTranscript). Throws TranscriptionError.
    ///
    /// Cleanup is the provider's own business. A provider that does none
    /// returns the same string for both, which is the on-device case.
    func transcribe(audioURL: URL, durationSeconds: Double, context: DictationContext) async throws -> TranscriptionResult
}

/// Which transcriber the user picked. On-device is the default. Cloud sends
/// audio to Google, so the user has to choose it.
public enum TranscriptionProviderID: String, Sendable, CaseIterable {
    case gemini
    case local

    /// Where audio goes under this choice, phrased as the state the user is IN.
    /// Shown at the point of choosing rather than in Settings, because it is the
    /// consequence of the choice rather than a detail of it.
    public var note: String {
        switch self {
        case .local: return "Audio never leaves your Mac"
        case .gemini: return "Audio is sent to Google for transcription"
        }
    }

    /// Only the cloud path authenticates. The menu bar used to nudge every
    /// keyless user toward Gemini, and withheld the capture-graph prewarm from
    /// them, which cost an on-device user their first words.
    public func requiresAPIKey(hasKey: Bool) -> Bool {
        self == .gemini && !hasKey
    }
}

/// How much rewriting the transcriber is asked to do. Lives here rather than on
/// a client type so a provider can read it without importing the other provider.
///
/// VERIFIED 2026-08-20 against the live Gemini API: `verbatim` produces output
/// byte-identical to sending no transcription_config at all, so it is the
/// server default and the field is omitted entirely for it.
public enum TranscriptionMode: String, Sendable, CaseIterable {
    /// Exactly what was said, punctuated.
    case verbatim
    /// The model removes fillers, collapses self-corrections ("at 1pm —
    /// actually, no, 2pm"), formats spoken lists and adds paragraph breaks.
    case smart
}

public struct TranscriptionResult: Equatable, Sendable {
    public var rawTranscript: String
    public var cleanedTranscript: String
    public var modelID: String
    /// Which provider produced this. Recorded on every row so local and cloud
    /// output stay comparable after the fact.
    public var providerID: TranscriptionProviderID
    /// Mean per-token confidence, when the decoder exposes one. Logged before
    /// anything reads it: the distribution is what would justify a threshold.
    public var meanConfidence: Double?

    public init(
        rawTranscript: String,
        cleanedTranscript: String,
        modelID: String,
        providerID: TranscriptionProviderID,
        meanConfidence: Double? = nil
    ) {
        self.rawTranscript = rawTranscript
        self.cleanedTranscript = cleanedTranscript
        self.modelID = modelID
        self.providerID = providerID
        self.meanConfidence = meanConfidence
    }
}

public enum TranscriptionError: Error, Equatable, Sendable {
    case offline
    case network(String)
    /// Permanent request failure (400) — retrying is pointless.
    case badRequest(String)
    /// 401 — the key itself was rejected.
    case auth
    /// 403/404 — key is fine but this model is gated, renamed, or unknown.
    /// Distinct from .auth: "fix your key" is the WRONG advice here.
    case modelUnavailable(model: String, detail: String?)
    /// 429 that is a real daily/hard quota.
    case rateLimitedDaily
    /// 429 per-minute throttle — clears on its own; retryable.
    case rateLimitedTransient
    case timeout
    case emptyTranscript
    case safetyBlocked
    /// The on-device model for the locale is not installed. Never answered by cloud.
    case speechModelNotInstalled
    /// This Mac or this locale cannot run the on-device engine.
    case speechLocaleUnsupported
}

/// Snapshot of where the user was dictating, captured at hotkey-down.
public struct DictationContext: Equatable, Sendable {
    public var targetAppBundleID: String?
    public var targetAppName: String?
    public var targetPID: pid_t?
    /// The language this dictation runs in, fixed at key-down. Nil leaves the
    /// transcriber's own default, as for rows recorded before languages existed.
    public var locale: Locale?

    public init(
        targetAppBundleID: String? = nil, targetAppName: String? = nil, targetPID: pid_t? = nil,
        locale: Locale? = nil
    ) {
        self.targetAppBundleID = targetAppBundleID
        self.targetAppName = targetAppName
        self.targetPID = targetPID
        self.locale = locale
    }
}

/// Insertion seam. M4 provides the AX/paste ladder; tests use fakes.
public protocol TextInserting {
    @MainActor func insert(_ text: String, context: DictationContext) async -> InsertionOutcome
}

public enum InsertionOutcome: Equatable, Sendable {
    case inserted
    case frontmostChanged
    case fellBackToClipboard
    /// Secure input active — text stays in History only, never on the clipboard.
    case blockedSecureField
}
