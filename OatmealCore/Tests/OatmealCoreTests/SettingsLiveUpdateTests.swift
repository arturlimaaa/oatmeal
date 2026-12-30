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

import XCTest
@testable import OatmealCore

/// The settings live-audit contract: every write announces itself, so runtime
/// surfaces can re-render the moment a toggle flips (dogfood: "I turned the
/// resting indicator on and off and it didn't work").
final class SettingsLiveUpdateTests: XCTestCase {
    private let settings = SettingsStore()

    override func tearDown() {
        for key in ["showIdleIndicator", "soundsEnabled", "doubleTapLock", "gateTrips",
                    "experimentalNoiseHandling", "smartTranscription", "smartCleanupPass",
                    "legacyTranscribeEndpoint", "transcriptionProvider", "detectionSettings",
                    "inputChoice", "onDeviceEngine", "diagnosticsLog"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func expectChange(forKey key: String, during action: () -> Void) {
        let posted = expectation(description: "gtSettingDidChange(\(key))")
        let observer = NotificationCenter.default.addObserver(
            forName: .gtSettingDidChange, object: nil, queue: nil
        ) { note in
            if note.object as? String == key {
                posted.fulfill()
            }
        }
        action()
        wait(for: [posted], timeout: 1)
        NotificationCenter.default.removeObserver(observer)
    }

    func testEverySetterPostsItsKey() {
        expectChange(forKey: "showIdleIndicator") { settings.setShowIdleIndicator(false) }
        expectChange(forKey: "soundsEnabled") { settings.setSoundsEnabled(false) }
        expectChange(forKey: "smartTranscription") { settings.setSmartTranscription(false) }
        expectChange(forKey: "smartCleanupPass") { settings.setSmartCleanupPass(false) }
        expectChange(forKey: "legacyTranscribeEndpoint") { settings.setLegacyTranscribeEndpoint(true) }
        expectChange(forKey: "doubleTapLock") { settings.setDoubleTapLock(true) }
        expectChange(forKey: "hotkeyKey") { settings.setHotkeyKey(.fn) }
        expectChange(forKey: "audioRetentionDays") { settings.setAudioRetentionDays(7) }
        expectChange(forKey: "experimentalNoiseHandling") { settings.setExperimentalNoiseHandling(true) }
        expectChange(forKey: "transcriptionProvider") { settings.setTranscriptionProvider(.local) }
        expectChange(forKey: "detectionSettings") { settings.setDetectionSettings(DetectionSettings()) }
        expectChange(forKey: "inputChoice") { settings.setInputChoice(.systemDefault) }
        expectChange(forKey: "onDeviceEngine") { settings.setDictationEngine(.apple) }
        expectChange(forKey: "diagnosticsLog") { settings.setDiagnosticsLogEnabled(false) }
    }

    /// "System default" until the user picks a mic; an unreadable value falls back to it.
    func testInputChoiceRoundTripAndDefault() {
        UserDefaults.standard.set("not json", forKey: "inputChoice")
        let unreadable = settings.inputChoice
        settings.setInputChoice(.device(uid: "AA-BB-CC:input", name: "AirPods Pro"))

        XCTAssertEqual([unreadable, settings.inputChoice], [.systemDefault, .device(uid: "AA-BB-CC:input", name: "AirPods Pro")])
    }

    /// Leaving cloud through the provider keeps whichever on-device engine was picked.
    func testDictationEngineMapsOntoTheProviderAndKeepsTheOnDeviceChoice() {
        UserDefaults.standard.removeObject(forKey: "transcriptionProvider")
        UserDefaults.standard.removeObject(forKey: "onDeviceEngine")
        let fresh = settings.dictationEngine
        settings.setDictationEngine(.parakeet)
        let parakeet = settings.dictationEngine
        settings.setDictationEngine(.cloud)
        let cloud = (settings.dictationEngine, settings.transcriptionProvider)
        settings.setTranscriptionProvider(.local)
        let backOnDevice = settings.dictationEngine

        XCTAssertEqual([fresh, parakeet, cloud.0, backOnDevice], [.apple, .parakeet, .cloud, .parakeet])
        XCTAssertEqual(cloud.1, .gemini)
    }

    /// Settings › Dictation › Engine: Parakeet is listed only with its model on disk, unless it is the pick.
    func testEnginePickerListsEachEngineOnlyWhereItWorks() {
        let lists = [
            DictationEngineChoice.offered(current: .apple, appleAvailable: true, parakeetOnDisk: false),
            DictationEngineChoice.offered(current: .apple, appleAvailable: true, parakeetOnDisk: true),
            DictationEngineChoice.offered(current: .parakeet, appleAvailable: true, parakeetOnDisk: false),
            DictationEngineChoice.offered(current: .cloud, appleAvailable: false, parakeetOnDisk: false),
            DictationEngineChoice.offered(current: .apple, appleAvailable: false, parakeetOnDisk: false),
        ].map { $0.map(\.label) }

        XCTAssertEqual(lists, [
            ["Apple, on this Mac", "Cloud (Gemini), sends audio"],
            ["Apple, on this Mac", "Parakeet, on this Mac", "Cloud (Gemini), sends audio"],
            ["Apple, on this Mac", "Parakeet, on this Mac", "Cloud (Gemini), sends audio"],
            ["Cloud (Gemini), sends audio"],
            ["Apple, on this Mac", "Cloud (Gemini), sends audio"],
        ])
    }

    func testDiagnosticsLogIsOffByDefault() {
        UserDefaults.standard.removeObject(forKey: "diagnosticsLog")

        XCTAssertFalse(settings.diagnosticsLogEnabled)
    }

    /// Settings › Meetings writes what detection reads (PRD 04 R10); unset or unreadable means the defaults.
    func testDetectionSettingsRoundTripAndDefault() {
        UserDefaults.standard.set("not json", forKey: "detectionSettings")
        let unreadable = settings.detectionSettings
        var changed = DetectionSettings()
        changed.calendar = false
        changed.leadTimeSec = .fiveMinutes
        changed.disabledApps = [.zoom, .browsers]
        settings.setDetectionSettings(changed)

        XCTAssertEqual([unreadable, settings.detectionSettings], [DetectionSettings(), changed])
    }

    /// On-device is the default because the cloud engine sends audio, so it is
    /// an explicit opt-in. An unreadable stored value must fall back to that
    /// default rather than strand the user with no transcriber at all.
    func testTranscriptionProviderDefaultsToOnDevice() {
        UserDefaults.standard.removeObject(forKey: "transcriptionProvider")
        let fresh = settings.transcriptionProvider
        UserDefaults.standard.set("wingdings", forKey: "transcriptionProvider")
        let unreadable = settings.transcriptionProvider

        XCTAssertEqual([fresh, unreadable], [.local, .local])
    }

    func testTranscriptionProviderRoundTrips() {
        settings.setTranscriptionProvider(.local)
        XCTAssertEqual(settings.transcriptionProvider, .local)
    }

    func testManualReEnableClearsGateTrips() {
        // Three trips inside the window = degraded.
        _ = settings.recordGateTrip()
        _ = settings.recordGateTrip()
        XCTAssertEqual(settings.recordGateTrip(), 3)
        // The user deliberately re-enables the tone pass: the slate must be clean,
        // or a single further trip instantly re-degrades and their choice loses.
        // (This clear moved from setSmartFormatting when auto-degrade re-pointed
        // at the opt-in pass — if it had not moved, this test would still pass on
        // the old key while the real behaviour silently regressed.)
        settings.setSmartCleanupPass(true)
        XCTAssertEqual(settings.recordGateTrip(), 1)
    }
}

final class DictionaryImportTests: XCTestCase {
    private let store = DictionaryStore()

    override func setUp() {
        UserDefaults.standard.removeObject(forKey: "dictionaryEntries")
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "dictionaryEntries")
    }

    func testHeaderRowIsDropped() {
        XCTAssertEqual(store.importCSV("term,misspelling\nKubernetes,cooper netties"), 1)
        XCTAssertEqual(store.entries().map(\.term), ["Kubernetes"])
    }

    func testHeaderlessFirstRowStartingWithTermIsKept() {
        // "terminal" hasPrefix("term") — the old sniff ate this real entry.
        XCTAssertEqual(store.importCSV("terminal,termie\nKubernetes,"), 2)
        XCTAssertEqual(store.entries().map(\.term), ["terminal", "Kubernetes"])
    }

    func testImportDedupesAgainstExistingAndItself() {
        _ = store.add(term: "Gemini")
        let count = store.importCSV("gemini,\nGemini,\nVeo,\nveo,")
        XCTAssertEqual(count, 1)
        XCTAssertEqual(store.entries().map(\.term), ["Gemini", "Veo"])
    }

    func testSpellingsPrioritizeStarred() {
        for i in 0..<12 {
            _ = store.add(term: "term\(i)", misspelling: "wrong\(i)")
        }
        // Star the OLDEST entry — insertion order would leave it last.
        let oldest = store.entries().first!
        store.toggleStar(id: oldest.id)
        let spellings = store.spellings()
        XCTAssertEqual(spellings.count, 10)
        XCTAssertEqual(spellings.first?.right, oldest.term,
                       "starred entries must lead the prompt's spelling hints")
    }
}
