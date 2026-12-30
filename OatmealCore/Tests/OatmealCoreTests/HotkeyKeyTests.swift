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

final class HotkeyKeyTests: XCTestCase {
    /// A wrong keycode makes the dictation key silently do nothing, and a key
    /// misfiled as a modifier is watched on the wrong event type entirely.
    func testEveryKeyReportsItsCodeAndEventKind() {
        let table = HotkeyKey.allCases.map { [$0.rawValue, "\($0.keyCode)", "\($0.isModifier)"] }

        XCTAssertEqual(table, [
            ["f5", "96", "false"],
            ["fn", "63", "true"],
            ["rightCommand", "54", "true"],
            ["rightOption", "61", "true"],
            ["rightControl", "62", "true"],
        ])
    }

    /// Right ⌥ leaves fn free for input switching. fn is also unownable: its
    /// short press is handled below the event tap.
    func testRightOptionIsTheDefaultDictationKey() {
        UserDefaults.standard.removeObject(forKey: "hotkeyKey")

        XCTAssertEqual(SettingsStore().hotkeyKey, .rightOption)
    }
}
