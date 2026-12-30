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

public extension Notification.Name {
    /// Posted after any SettingsStore write and after Keychain API-key writes,
    /// with `object` = the key ("showIdleIndicator", "apiKey", …). Runtime
    /// surfaces that render a setting (pill, status line, hotkey engine) observe
    /// this so toggles take effect the moment they're flipped — never "on the
    /// next unrelated transition". (gateTrips bookkeeping is exempt: nothing
    /// renders it.)
    static let gtSettingDidChange = Notification.Name("com.arturlimaaa.oatmeal.setting-changed")

    /// Posted when the gate auto-disables the opt-in tone pass (3 trips in 24h)
    /// so the app can tell the user instead of silently dropping it. Native smart
    /// transcription is unaffected — the user loses an extra, not their words.
    static let gtSmartFormattingAutoDegraded = Notification.Name("com.arturlimaaa.oatmeal.auto-degraded")
}

/// UserDefaults-backed settings (M3 minimal; the Settings UI lands at M7).
/// Endpoint + model IDs are overridable because preview models get renamed.
/// The dictation engines Settings offers. Apple and Parakeet run on this Mac; cloud sends audio.
public enum DictationEngineChoice: String, CaseIterable, Sendable {
    case apple, parakeet, cloud

    /// Each engine is offered only where it works; the current one always stays listed.
    /// Parakeet only from a model already on disk, so picking it never starts a download.
    public static func offered(current: Self, appleAvailable: Bool, parakeetOnDisk: Bool) -> [Self] {
        allCases.filter { choice in
            guard choice != current else { return true }
            switch choice {
            case .apple: return appleAvailable
            case .parakeet: return parakeetOnDisk
            case .cloud: return true
            }
        }
    }

    public var label: String {
        switch self {
        case .apple: "Apple, on this Mac"
        case .parakeet: "Parakeet, on this Mac"
        case .cloud: "Cloud (Gemini), sends audio"
        }
    }
}

public struct SettingsStore: Sendable {
    static let defaults = UserDefaults.standard

    public init() {}

    static func set(_ value: Any?, forKey key: String) {
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .gtSettingDidChange, object: key)
    }

    /// Single source of truth for endpoint-override validity — the Settings UI
    /// warning and the effective config MUST use the same predicate, or one of
    /// them lies about which endpoint is in use.
    public static func usableEndpointURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            return nil
        }
        return url
    }

    /// True once the user finished onboarding — a deliberate "I'll add it later"
    /// must not re-trap them in the wizard every launch.
    public var hasCompletedOnboarding: Bool {
        Self.defaults.bool(forKey: "hasCompletedOnboarding")
    }

    public func setHasCompletedOnboarding(_ done: Bool) {
        Self.set(done, forKey: "hasCompletedOnboarding")
    }

    public var geminiConfig: GeminiConfig {
        var config = GeminiConfig()
        if let url = Self.usableEndpointURL(Self.defaults.string(forKey: "endpointOverride")) {
            config.endpoint = url
        }
        if let model = Self.defaults.string(forKey: "transcribeModelOverride"), !model.isEmpty {
            config.transcribeModel = model
        }
        if let model = Self.defaults.string(forKey: "cleanupModelOverride"), !model.isEmpty {
            config.cleanupModel = model
        }
        return config
    }

    /// Double-tap the dictation key to lock hands-free. OFF by default: firm taps
    /// routinely exceed the hold threshold, misreading tap-tap as hold→finalize
    /// (dogfood). The timing-free gesture is Space-while-holding.
    public var doubleTapLockEnabled: Bool {
        Self.defaults.object(forKey: "doubleTapLock") as? Bool ?? false
    }

    public func setDoubleTapLock(_ enabled: Bool) {
        Self.set(enabled, forKey: "doubleTapLock")
    }

    /// Show the resting dot at the bottom of the screen when idle. Off = the pill
    /// only appears while dictating.
    public var showIdleIndicator: Bool {
        Self.defaults.object(forKey: "showIdleIndicator") as? Bool ?? true
    }

    public func setShowIdleIndicator(_ show: Bool) {
        Self.set(show, forKey: "showIdleIndicator")
    }

    public var soundsEnabled: Bool {
        Self.defaults.object(forKey: "soundsEnabled") as? Bool ?? true
    }

    public func setSoundsEnabled(_ enabled: Bool) {
        Self.set(enabled, forKey: "soundsEnabled")
    }

    /// Right ⌥ leaves fn free for input-source switching. fn is also a key the
    /// tap cannot really own: its short-press action is handled below the tap,
    /// at the IOHID layer (see FnUsageAdvisor).
    public var hotkeyKey: HotkeyKey {
        (Self.defaults.string(forKey: "hotkeyKey")).flatMap(HotkeyKey.init(rawValue:)) ?? .rightOption
    }

    /// Until the user picks one, follows the system's preferred languages.
    public var dictationLanguage: DictationLanguage {
        Self.defaults.string(forKey: "dictationLanguage").flatMap(DictationLanguage.init(rawValue:))
            ?? .firstLaunch(preferredLanguages: Locale.preferredLanguages)
    }

    public func setDictationLanguage(_ language: DictationLanguage) {
        Self.set(language.rawValue, forKey: "dictationLanguage")
    }

    /// The language of the last meeting the user started or switched, else the primary dictation language.
    /// The Mac's own languages never decide it (owner decision 44).
    public var meetingLanguage: DictationLanguage {
        Self.defaults.string(forKey: "meetingLanguage").flatMap(DictationLanguage.init(rawValue:)) ?? dictationLanguage
    }

    public func setMeetingLanguage(_ language: DictationLanguage) {
        Self.set(language.rawValue, forKey: "meetingLanguage")
    }

    /// The optional key that dictates in the other language. Off by default,
    /// and never the primary key: one key cannot mean two languages.
    public var secondHotkeyKey: HotkeyKey? {
        guard let key = Self.defaults.string(forKey: "secondHotkeyKey").flatMap(HotkeyKey.init(rawValue:)),
              key != hotkeyKey
        else { return nil }
        return key
    }

    public func setSecondHotkeyKey(_ key: HotkeyKey?) {
        Self.set(key?.rawValue, forKey: "secondHotkeyKey")
    }

    public func language(for role: HotkeyRole) -> DictationLanguage {
        role == .primary ? dictationLanguage : dictationLanguage.other
    }

    // MARK: - Transcription provider

    /// Which transcriber runs. The user picks this; nothing switches it
    /// automatically, so the answer to "did my audio leave the machine?" is
    /// whatever they last chose. On-device is the default, and an unreadable value
    /// falls back to it: the cloud engine sends audio, so it is an explicit opt-in.
    public var transcriptionProvider: TranscriptionProviderID {
        Self.defaults.string(forKey: "transcriptionProvider")
            .flatMap(TranscriptionProviderID.init(rawValue:)) ?? .local
    }

    public func setTranscriptionProvider(_ id: TranscriptionProviderID) {
        Self.set(id.rawValue, forKey: "transcriptionProvider")
    }

    /// Settings › Dictation › Engine. Cloud is the provider; the on-device engine is
    /// remembered apart, so leaving cloud returns to the last one picked.
    public var dictationEngine: DictationEngineChoice {
        if transcriptionProvider == .gemini { return .cloud }
        return Self.defaults.string(forKey: "onDeviceEngine") == DictationEngineChoice.parakeet.rawValue ? .parakeet : .apple
    }

    public func setDictationEngine(_ choice: DictationEngineChoice) {
        if choice != .cloud {
            Self.set(choice.rawValue, forKey: "onDeviceEngine")
        }
        setTranscriptionProvider(choice == .cloud ? .gemini : .local)
    }

    // MARK: - Microphone

    /// Settings › Dictation › Microphone. Unset or unreadable means the system default.
    public var inputChoice: InputChoice {
        Self.defaults.data(forKey: "inputChoice")
            .flatMap { try? JSONDecoder().decode(InputChoice.self, from: $0) } ?? .systemDefault
    }

    public func setInputChoice(_ choice: InputChoice) {
        Self.set(try? JSONEncoder().encode(choice), forKey: "inputChoice")
    }

    // MARK: - Diagnostics

    /// Settings › General › Diagnostics log. Off by default.
    public var diagnosticsLogEnabled: Bool {
        Self.defaults.bool(forKey: "diagnosticsLog")
    }

    public func setDiagnosticsLogEnabled(_ enabled: Bool) {
        Self.set(enabled, forKey: "diagnosticsLog")
    }

    // MARK: - Formatting policy

    /// How a dictation gets formatted. Two independent flags rather than a
    /// three-valued enum, because all four combinations are meaningful — in
    /// particular (nativeSmart: false, cleanupPass: true) is the exact pipeline
    /// that shipped before native smart existed, and that is the configuration you
    /// want reachable if smart mode ever regresses server-side.
    public struct FormattingPolicy: Equatable, Sendable {
        public var nativeSmart: Bool
        public var cleanupPass: Bool

        public init(nativeSmart: Bool, cleanupPass: Bool) {
            self.nativeSmart = nativeSmart
            self.cleanupPass = cleanupPass
        }

        public var mode: TranscriptionMode { nativeSmart ? .smart : .verbatim }
        /// The gate only has a real reference to compare against when a second
        /// model actually rewrote the text.
        public var runsValidationGate: Bool { cleanupPass }
    }

    public var formattingPolicy: FormattingPolicy {
        FormattingPolicy(
            nativeSmart: Self.defaults.object(forKey: "smartTranscription") as? Bool ?? true,
            cleanupPass: Self.defaults.object(forKey: "smartCleanupPass") as? Bool ?? false
        )
    }

    /// Native `mode: "smart"` — the default transcription path.
    public var smartTranscriptionEnabled: Bool {
        Self.defaults.object(forKey: "smartTranscription") as? Bool ?? true
    }

    public func setSmartTranscription(_ enabled: Bool) {
        Self.set(enabled, forKey: "smartTranscription")
    }

    /// The opt-in second pass through the cleanup model — this is what carries
    /// per-app tone. Off by default: it costs a round trip and sends the
    /// transcript text a second time.
    public var smartCleanupPassEnabled: Bool {
        Self.defaults.object(forKey: "smartCleanupPass") as? Bool ?? false
    }

    public func setSmartCleanupPass(_ enabled: Bool) {
        if enabled {
            // A deliberate re-enable is a clean slate. This moved here with the
            // gate counter: auto-degrade now switches THIS flag off, so leaving
            // the clear on setSmartFormatting would resurrect the bug where one
            // stale trip inside the old 24h window instantly re-degrades.
            Self.defaults.removeObject(forKey: "gateTrips")
        }
        Self.set(enabled, forKey: "smartCleanupPass")
    }

    /// Escape hatch back to the pre-native-smart transport.
    ///
    /// `/v1beta/interactions` is days old. For the cost of one settings row, a
    /// server-side regression in smart mode becomes something a user can switch
    /// off rather than something that needs a hotfix release. Smart formatting is
    /// unavailable on the legacy endpoint (`mode` returns an empty transcript
    /// there), so this necessarily means verbatim + the optional tone pass.
    /// Remove once native smart has a clean dogfood run.
    public var usesLegacyTranscribeEndpoint: Bool {
        Self.defaults.bool(forKey: "legacyTranscribeEndpoint")
    }

    public func setLegacyTranscribeEndpoint(_ enabled: Bool) {
        Self.set(enabled, forKey: "legacyTranscribeEndpoint")
    }

    public func setHotkeyKey(_ key: HotkeyKey) {
        Self.set(key.rawValue, forKey: "hotkeyKey")
    }

    /// Experimental: judge speech RELATIVE to the room instead of against fixed
    /// thresholds that assume a quiet one, and (once probed) let macOS suppress
    /// background voices. Off by default until dogfood data earns the flip.
    ///
    /// One key gates every behaviour in the noise work, so there is exactly one
    /// thing to turn on, one thing to turn off, and one thing to flip when the
    /// numbers are in. The measurements it would act on are recorded either way —
    /// `NoiseFloorEstimator` runs unconditionally.
    public var experimentalNoiseHandling: Bool {
        Self.defaults.bool(forKey: "experimentalNoiseHandling")
    }

    public func setExperimentalNoiseHandling(_ enabled: Bool) {
        Self.set(enabled, forKey: "experimentalNoiseHandling")
    }

    // Raw override values for the Settings UI — panes must not duplicate the
    // defaults keys (a rename would silently desync display from effect).
    public var endpointOverride: String? { Self.defaults.string(forKey: "endpointOverride") }
    public var transcribeModelOverride: String? { Self.defaults.string(forKey: "transcribeModelOverride") }
    public var cleanupModelOverride: String? { Self.defaults.string(forKey: "cleanupModelOverride") }

    public func setEndpointOverride(_ raw: String?) {
        Self.set(raw, forKey: "endpointOverride")
    }

    public func setTranscribeModelOverride(_ raw: String?) {
        Self.set(raw, forKey: "transcribeModelOverride")
    }

    public func setCleanupModelOverride(_ raw: String?) {
        Self.set(raw, forKey: "cleanupModelOverride")
    }

    /// Days to keep audio files (transcripts are kept until deleted). 0 = forever.
    public var audioRetentionDays: Int {
        Self.defaults.object(forKey: "audioRetentionDays") as? Int ?? 7
    }

    public func setAudioRetentionDays(_ days: Int) {
        Self.set(days, forKey: "audioRetentionDays")
    }

    /// Keep a meeting's me.caf and them.caf after it reaches done. Off by default,
    /// as Granola keeps none (PRD 02 R13). A failed meeting keeps its audio regardless.
    public var keepMeetingAudio: Bool {
        Self.defaults.bool(forKey: "keepMeetingAudio")
    }

    public func setKeepMeetingAudio(_ keep: Bool) {
        Self.set(keep, forKey: "keepMeetingAudio")
    }

    /// The system audio probe has run once, in onboarding or at a meeting start (architecture 5.7).
    public var systemAudioProbed: Bool {
        Self.defaults.bool(forKey: "systemAudioProbed")
    }

    public func setSystemAudioProbed() {
        Self.set(true, forKey: "systemAudioProbed")
    }

    /// Meeting detection's switches (PRD 04 R10), stored as JSON. Unset or unreadable means the defaults.
    public var detectionSettings: DetectionSettings {
        Self.defaults.data(forKey: "detectionSettings")
            .flatMap { try? JSONDecoder().decode(DetectionSettings.self, from: $0) } ?? DetectionSettings()
    }

    public func setDetectionSettings(_ settings: DetectionSettings) {
        Self.set(try? JSONEncoder().encode(settings), forKey: "detectionSettings")
    }

    /// Auto-degrade bookkeeping (F11): ≥3 gate trips in 24h ⇒ verbatim by default.
    public func recordGateTrip(now: Date = Date()) -> Int {
        var trips = (Self.defaults.array(forKey: "gateTrips") as? [Date]) ?? []
        trips = trips.filter { now.timeIntervalSince($0) < 86_400 }
        trips.append(now)
        Self.defaults.set(trips, forKey: "gateTrips")
        return trips.count
    }
}
