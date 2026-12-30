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

/// PRD 01 R6 and R7: one language setting, and an optional second key that
/// dictates in the other language.
final class DictationLanguageTests: XCTestCase {
    private let settings = SettingsStore()

    override func tearDown() {
        for key in ["dictationLanguage", "secondHotkeyKey", "hotkeyKey"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// PRD README owner decision 7.
    func testFirstLaunchPicksTheFirstPreferredLanguageOatmealDictates() {
        let picks = [["fr-FR", "pt-BR", "en-US"], ["en-GB", "fr-FR"], []]
            .map(DictationLanguage.firstLaunch(preferredLanguages:))

        XCTAssertEqual(picks, [.portugueseBR, .englishUS, .englishUS])
    }

    func testEachKeyDictatesItsOwnLanguage() {
        settings.setDictationLanguage(.portugueseBR)

        let languages = [HotkeyRole.primary, .secondary].map(settings.language(for:))

        XCTAssertEqual(languages, [.portugueseBR, .englishUS])
    }

    func testSecondKeyIsOffByDefault() {
        XCTAssertNil(settings.secondHotkeyKey)
    }

    /// One key cannot mean two languages.
    func testSecondKeyCannotBeThePrimaryKey() {
        settings.setHotkeyKey(.rightOption)

        settings.setSecondHotkeyKey(.rightOption)

        XCTAssertNil(settings.secondHotkeyKey)
    }

    func testLanguageSettersPostTheirKeys() {
        var posted: [String] = []
        let observer = NotificationCenter.default.addObserver(
            forName: .gtSettingDidChange, object: nil, queue: nil
        ) { posted.append($0.object as? String ?? "") }
        defer { NotificationCenter.default.removeObserver(observer) }

        settings.setDictationLanguage(.englishUS)
        settings.setSecondHotkeyKey(.f5)

        XCTAssertEqual(posted, ["dictationLanguage", "secondHotkeyKey"])
    }
}
