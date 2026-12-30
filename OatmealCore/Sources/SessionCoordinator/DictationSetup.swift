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

/// Where an incomplete setup gets finished.
public enum SetupDestination: Equatable, Sendable {
    /// Grants the permissions. It has no key step (PRD 05, Onboarding).
    case onboarding
    /// Settings › Advanced, which holds the Gemini key field.
    case apiKeySettings
}

/// What dictation still lacks at launch. The app reads the live permission, key
/// and settings state into this, so the rules are testable without the app.
public struct DictationSetup: Equatable, Sendable {
    public var accessibility: Bool
    public var microphone: Bool
    public var provider: TranscriptionProviderID
    public var hasKey: Bool
    public var completedOnboarding: Bool

    public init(accessibility: Bool, microphone: Bool, provider: TranscriptionProviderID, hasKey: Bool, completedOnboarding: Bool) {
        self.accessibility = accessibility
        self.microphone = microphone
        self.provider = provider
        self.hasKey = hasKey
        self.completedOnboarding = completedOnboarding
    }

    /// Only the cloud engine needs a key; the on-device default never does.
    private var needsKey: Bool { provider.requiresAPIKey(hasKey: hasKey) }

    /// Where launch sends this user, or nil when no window needs to open. Once the
    /// user has finished onboarding, a missing key no longer opens Settings at every
    /// launch; the menu bar carries the key nudge.
    public var launchDestination: SetupDestination? {
        if !accessibility || !microphone { return .onboarding }
        return needsKey && !completedOnboarding ? .apiKeySettings : nil
    }

    /// The menu bar line naming the first missing step, or nil when dictation can run.
    public var missingStep: String? {
        if !accessibility { return "Grant Accessibility to enable the dictation key" }
        if !microphone { return "Microphone access needed" }
        return needsKey ? "Add your Gemini API key in Settings → Advanced" : nil
    }

    /// The menu bar line while dictation rests.
    public func restingStatus(hotkey: HotkeyKey) -> String {
        missingStep ?? "Ready. Hold \(hotkey.displayName) to dictate."
    }
}
