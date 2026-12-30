#!/bin/sh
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

# Renders the onboarding steps, the pill states and the Settings panes offscreen to PNGs for
# the PRD 05 R9 side-by-side review, and fails if any render is blank. It shows no window,
# never launches Oatmeal, and only reads permission status.
# Usage: scripts/gate.sh scripts/render-screens.sh <out-dir>
set -eu
cd "$(dirname "$0")/.."
mkdir -p "${1:?usage: scripts/render-screens.sh <out-dir>}"
out=$(cd "$1" && pwd)
pkg=build/render-screens
mkdir -p "$pkg/Sources"
for f in Windows/OnboardingWindow.swift HUD/WaveformView.swift HUD/PillView.swift HUD/PillModel.swift \
    Windows/SettingsWindow.swift Windows/HistoryWindow.swift Windows/DictionaryView.swift Windows/AIProvidersPane.swift; do
  ln -sf "$(pwd)/App/Sources/$f" "$pkg/Sources/$(basename "$f")"
done
cat > "$pkg/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "render-screens",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../../OatmealCore")],
    targets: [
        .executableTarget(
            name: "render-screens",
            dependencies: [.product(name: "OatmealCore", package: "OatmealCore")],
            path: "Sources",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
SWIFT
cat > "$pkg/Sources/Stubs.swift" <<'SWIFT'
import Foundation

// The app declares these in DetectionPromptController.swift and AppDelegate.swift, which this build leaves out.
extension Notification.Name {
    static let requestCalendarAccess = Notification.Name("render.request-calendar-access")
    static let calendarAccessChanged = Notification.Name("render.calendar-access-changed")
}

extension Bundle {
    var buildNumber: String { "0" }
}
SWIFT
cat > "$pkg/Sources/main.swift" <<'SWIFT'
import AppKit
import AVFoundation
import DesignSystem
import OatmealCore
import SwiftUI

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

/// Writes the view to <name>.png and reports whether it drew more than two colors.
@MainActor func render(_ view: NSView, _ name: String) -> Bool {
    view.layoutSubtreeIfNeeded()
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
    var colors = Set<String>()
    for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
        for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
            colors.insert(rep.colorAt(x: x, y: y)?.description ?? "")
        }
    }
    print("\(name).png \(Int(view.bounds.width))x\(Int(view.bounds.height)) \(colors.count) colors")
    return colors.count > 2
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    NSApp.appearance = NSAppearance(named: .aqua)
    FontLoader.registerBundledFonts()
    var blank: [String] = []

    let onboarding = OnboardingWindowController(onFinished: {}, onClosed: {})
    let content = onboarding.window!.contentView!
    pump(0.5)
    if !render(content, "onboarding-0-welcome") { blank.append("onboarding-0-welcome") }
    // A granted mic screen starts a real level meter, so it renders only while access is not granted.
    let micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    let steps = [(1, "microphone"), (2, "accessibility"), (3, "calendar"), (4, "systemaudio"), (5, "globe"), (6, "howto"), (7, "tryit"), (8, "done")]
    for (index, name) in steps where !(index == 1 && micGranted) {
        NotificationCenter.default.post(name: .onboardingJumpToScreen, object: index)
        pump(0.8)
        if !render(content, "onboarding-\(index)-\(name)") { blank.append(name) }
    }

    let model = PillModel()
    let pill = NSHostingView(rootView: PillView(model: model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 96), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = pill
    // Liquid Glass draws nothing offscreen, so the error chip, whose text sits inside tinted glass, renders blank and is left out.
    let states: [(String, () -> Void)] = [
        ("idle", { model.state = .idleDot }),
        ("listening", { model.level = 0.6; model.state = .listening(locked: false) }),
        ("locked", { model.elapsed = 75; model.state = .listening(locked: true) }),
        ("processing", { model.state = .processing }),
        ("slow", { model.slow = true }),
        ("success", { model.slow = false; model.state = .success(words: 42) }),
    ]
    for (name, apply) in states {
        apply()
        pump(0.8)
        if !render(pill, "pill-\(name)") { blank.append("pill-\(name)") }
    }

    // The window shows the sidebar; each pane renders alone with the window's detail modifiers.
    let speechModels = SpeechModelInstaller(engine: AppleSpeechEngine())
    let settings = MainWindowController(store: nil, speechModels: speechModels, onRetry: { _ in }, onDeleteAllHistory: {})
    pump(0.5)
    if !render(settings.window!.contentView!, "settings-window") { blank.append("settings-window") }
    let history = try! HistoryStore(databaseURL: FileManager.default.temporaryDirectory
        .appendingPathComponent("render-screens-\(UUID().uuidString).sqlite"))
    // AI Providers and Advanced read the Keychain, which can raise an access prompt, so they are left out.
    let panes: [(String, AnyView)] = [
        ("dictations", AnyView(HistoryPane(store: history, onRetry: { _ in }))),
        ("dictionary", AnyView(DictionaryView())),
        ("general", AnyView(GeneralPane())),
        ("dictation", AnyView(DictationPane(speechModels: speechModels))),
        ("meetings", AnyView(MeetingsPane())),
        ("privacy", AnyView(PrivacyPane(onDeleteAllHistory: {}))),
        ("about", AnyView(AboutPane())),
    ]
    for (name, pane) in panes {
        let host = NSHostingView(rootView: pane
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .font(Font.om.body)
            .tint(Color.om.ring)
            .frame(width: 670, height: 580)
            .background(Color.om.paper))
        let paneWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 670, height: 580), styleMask: [.borderless], backing: .buffered, defer: false)
        paneWindow.contentView = host
        pump(0.5)
        if !render(host, "settings-\(name)") { blank.append("settings-\(name)") }
    }

    guard blank.isEmpty else {
        print("FAIL: blank renders: \(blank)")
        exit(1)
    }
    print("PASS: renders in \(out.path)")
}
SWIFT
# A failed build must fail the check, or a stale binary renders the old screens and passes.
if ! env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.bareRepository GIT_CONFIG_VALUE_0=all \
    swift build --package-path "$pkg" > "$pkg/build.log" 2>&1; then
  grep -E 'error:' "$pkg/build.log" >&2 || tail -20 "$pkg/build.log" >&2
  echo "render-screens: build failed" >&2
  exit 1
fi
perl -e 'alarm 120; exec @ARGV or die "render-screens: cannot run $ARGV[0]: $!\n"' "$pkg/.build/debug/render-screens" "$out"
