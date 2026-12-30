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

/// Only the cloud engine needs a key, so only it may send a keyless user to onboarding or to Settings for one.
final class DictationSetupTests: XCTestCase {
    private func setup(
        accessibility: Bool = true, microphone: Bool = true, provider: TranscriptionProviderID,
        hasKey: Bool = false, completedOnboarding: Bool = false
    ) -> DictationSetup {
        DictationSetup(accessibility: accessibility, microphone: microphone, provider: provider,
                       hasKey: hasKey, completedOnboarding: completedOnboarding)
    }

    func testKeylessOnDeviceUserWithPermissionsIsSentNowhere() {
        XCTAssertNil(setup(provider: .local).launchDestination)
    }

    func testKeylessOnDeviceUserIsNeverAskedForAKey() {
        XCTAssertNil(setup(provider: .local).missingStep)
    }

    func testKeylessCloudUserIsAskedForAKey() {
        XCTAssertEqual(setup(provider: .gemini).missingStep, "Add your Gemini API key in Settings → Advanced")
    }

    /// Onboarding has no key step (PRD 05, Onboarding), so the key field in Settings is where a missing key gets fixed.
    func testKeylessCloudUserIsSentToTheKeyFieldUntilTheyFinishOnboardingOnce() {
        let destinations = [false, true].map { setup(provider: .gemini, completedOnboarding: $0).launchDestination }
        XCTAssertEqual(destinations, [.apiKeySettings, nil])
    }

    func testCloudUserWithAKeyNeedsNothing() {
        let cloud = setup(provider: .gemini, hasKey: true)
        XCTAssertEqual([cloud.launchDestination == nil, cloud.missingStep == nil], [true, true])
    }

    func testMissingPermissionsAreNamedFirstWhateverTheEngine() {
        let steps = [
            setup(accessibility: false, microphone: false, provider: .local).missingStep,
            setup(microphone: false, provider: .gemini).missingStep,
        ]
        XCTAssertEqual(steps, ["Grant Accessibility to enable the dictation key", "Microphone access needed"])
    }

    func testMissingPermissionAlwaysOpensOnboardingEvenWithoutAKey() {
        let destinations = [
            setup(accessibility: false, provider: .local, completedOnboarding: true).launchDestination,
            setup(microphone: false, provider: .gemini, hasKey: true, completedOnboarding: true).launchDestination,
            setup(microphone: false, provider: .gemini).launchDestination,
        ]
        XCTAssertEqual(destinations, [.onboarding, .onboarding, .onboarding])
    }

    func testRestingStatusNamesTheFirstMissingStepOrSaysReady() {
        let lines = [
            setup(microphone: false, provider: .gemini, hasKey: true),
            setup(provider: .gemini),
            setup(provider: .local),
        ].map { $0.restingStatus(hotkey: .rightOption) }
        XCTAssertEqual(lines, [
            "Microphone access needed",
            "Add your Gemini API key in Settings → Advanced",
            "Ready. Hold Right ⌥ to dictate.",
        ])
    }
}
