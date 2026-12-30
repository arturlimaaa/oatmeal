#!/bin/bash
# Copyright 2026 Artur Lima
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Builds the real App/Sources/TranscribeApp.swift against a stub AppDelegate, presses the
# main menu's ⌘, item, and passes only if it opens the app's Settings (stub) and no SwiftUI window.
# It runs a throwaway accessory process, never Oatmeal itself.
# Usage: scripts/gate.sh scripts/settings-shortcut-check.sh
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/Stub.swift" <<'SWIFT'
import AppKit

final class StubController {
    var opened = false
    func openSettings() { opened = true }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var dictationController: StubController? = StubController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.pressSettingsShortcut() }
    }

    private func pressSettingsShortcut() {
        guard let (menu, index) = NSApp.mainMenu.flatMap(Self.settingsItem) else {
            print("FAIL: the main menu has no ⌘, item"); exit(1)
        }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        menu.performActionForItem(at: index)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let opened = NSApp.windows.filter { $0.isVisible && !before.contains(ObjectIdentifier($0)) }
            let report = "pressed \"\(menu.title) > \(menu.items[index].title)\"; openSettings called: \(self.dictationController?.opened == true); windows opened: \(opened.map { "\"\($0.title)\" \(Int($0.frame.width))x\(Int($0.frame.height))" })"
            opened.forEach { $0.close() }
            let pass = self.dictationController?.opened == true && opened.isEmpty
            print("\(pass ? "PASS" : "FAIL"): \(report)")
            exit(pass ? 0 : 1)
        }
    }

    private static func settingsItem(in menu: NSMenu) -> (NSMenu, Int)? {
        for (index, item) in menu.items.enumerated() {
            if item.keyEquivalent == ",", item.keyEquivalentModifierMask == .command { return (menu, index) }
            if let hit = item.submenu.flatMap(settingsItem) { return hit }
        }
        return nil
    }
}
SWIFT
swiftc -parse-as-library App/Sources/TranscribeApp.swift "$tmp/Stub.swift" -o "$tmp/settings-shortcut-check"
perl -e 'alarm 30; exec @ARGV' "$tmp/settings-shortcut-check"
