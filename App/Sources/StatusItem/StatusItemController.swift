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

import AppKit
import CoreAudio
import OatmealCore

/// Owns the NSStatusItem. Plain NSStatusItem (not MenuBarExtra) so the menu stays an NSMenu.
/// Template-only rendering (menu bar convention; macOS shows its own mic dot).
final class StatusItemController: NSObject {
    enum VisualState {
        case idle
        case listening
        case processing
        case attention // permission missing / key invalid
    }

    private let statusItem: NSStatusItem
    private let onPasteLast: () -> Void
    private let onOpenSettings: () -> Void
    private let onStartHandsFree: () -> Void
    private let onOpenAbout: () -> Void
    private let onToggleMeeting: () -> Void
    private let onPauseDetection: () -> Void
    private let onOpenOatmeal: () -> Void
    /// The meeting's status line, or nil to show dictation's (`MenuStatusLine`).
    private let meetingStatus: () -> String?
    private let settings = SettingsStore()
    private let menu = NSMenu()
    private let microphoneMenu = NSMenu()
    private var state: VisualState = .idle
    private var meetingState: MeetingState = .idle
    private var inMeeting: Bool { meetingState.isCapturing }
    private var dictationStatus = "Starting up…"

    init(
        onPasteLast: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onStartHandsFree: @escaping () -> Void,
        onOpenAbout: @escaping () -> Void,
        onToggleMeeting: @escaping () -> Void,
        onPauseDetection: @escaping () -> Void,
        onOpenOatmeal: @escaping () -> Void,
        meetingStatus: @escaping () -> String?
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.onPasteLast = onPasteLast
        self.onOpenSettings = onOpenSettings
        self.onStartHandsFree = onStartHandsFree
        self.onOpenAbout = onOpenAbout
        self.onToggleMeeting = onToggleMeeting
        self.onPauseDetection = onPauseDetection
        self.onOpenOatmeal = onOpenOatmeal
        self.meetingStatus = meetingStatus
        super.init()

        refreshIcon()
        statusItem.button?.toolTip = "Oatmeal"
        // Refreshes the status line each time the menu opens, so a meeting's clock is current.
        menu.delegate = self
        microphoneMenu.delegate = self
        refreshMenu()
        statusItem.menu = menu
    }

    func setState(_ newState: VisualState) {
        guard newState != state else { return }
        state = newState
        refreshIcon()
    }

    /// v2's template sprig. Dictation does not animate it, because the pill shows dictation.
    private func refreshIcon() {
        let dimmed = state == .attention
        let meeting = inMeeting
        let sprig = NSImage(named: "Oatmeal_menubar")
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            sprig?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: dimmed ? 0.4 : 1)
            if meeting {
                // A template image keeps only alpha, so the fill color is irrelevant.
                NSColor.labelColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: 12, y: 0, width: 6, height: 6)).fill()
            }
            return true
        }
        image.isTemplate = true
        statusItem.button?.image = image
    }

    // MARK: - Menu

    func setStatusLine(_ text: String) {
        dictationStatus = text
        refreshMenu()
    }

    func setMeetingState(_ state: MeetingState) {
        meetingState = state
        refreshIcon()
        refreshMenu()
    }

    private func refreshMenu() {
        render(StatusMenu.main(dictationStatus: dictationStatus, meetingStatus: meetingStatus(), meeting: meetingState), into: menu)
    }

    /// Updates items in place while the separators hold, so an open menu and its open submenu stay put.
    private func render(_ entries: [StatusMenu.Entry], into menu: NSMenu) {
        if menu.items.map(\.isSeparatorItem) != entries.map({ $0 == .separator }) {
            menu.removeAllItems()
            entries.forEach { menu.addItem($0 == .separator ? .separator() : NSMenuItem()) }
        }
        for (menuItem, entry) in zip(menu.items, entries) {
            switch entry {
            case .separator:
                break
            case .submenu(let title):
                menuItem.title = title
                if menuItem.submenu == nil { menuItem.submenu = microphoneMenu }
            case .item(let item):
                menuItem.title = item.title
                menuItem.keyEquivalent = item.key
                menuItem.state = item.checked ? .on : .off
                menuItem.representedObject = item.command
                menuItem.target = self
                // A nil action is how an auto-enabled menu disables an item.
                menuItem.action = item.command.map(selector)
            }
        }
    }

    private func selector(_ command: StatusMenu.Command) -> Selector {
        switch command {
        case .meeting: #selector(toggleMeeting)
        case .handsFree: #selector(startHandsFree)
        case .pasteLast: #selector(pasteLastTranscript)
        case .pauseDetection: #selector(pauseDetection)
        case .openOatmeal: #selector(openOatmeal)
        case .settings: #selector(openSettings)
        case .about: #selector(openAbout)
        case .quit: #selector(quit)
        case .chooseInput: #selector(chooseInput(_:))
        }
    }

    @objc private func openOatmeal() {
        onOpenOatmeal()
    }

    @objc private func openSettings() {
        onOpenSettings()
    }

    @objc private func startHandsFree() {
        onStartHandsFree()
    }

    @objc private func pasteLastTranscript() {
        onPasteLast()
    }

    @objc private func openAbout() {
        onOpenAbout()
    }

    @objc private func toggleMeeting() {
        onToggleMeeting()
    }

    @objc private func pauseDetection() {
        onPauseDetection()
    }

    @objc private func quit() {
        if let ask = StatusMenu.quitConfirmation(meetingState) {
            let alert = NSAlert()
            alert.messageText = ask.title
            alert.informativeText = ask.message
            alert.addButton(withTitle: ask.confirm)
            alert.addButton(withTitle: ask.cancel)
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        NSApp.terminate(nil)
    }

    @objc private func chooseInput(_ sender: NSMenuItem) {
        guard case .chooseInput(let choice, let device)? = sender.representedObject as? StatusMenu.Command else { return }
        settings.setInputChoice(choice)
        if let device { AudioInputDevices.setDefault(id: device) }
    }
}

extension StatusItemController: NSMenuDelegate {
    /// The main menu refreshes its status line; the Microphone submenu is refilled each open,
    /// because devices come and go and the checkmark must be live.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === microphoneMenu else { return refreshMenu() }
        render(StatusMenu.microphone(
            choice: settings.inputChoice, devices: AudioInputDevices.list(), inUse: AudioInputDevices.currentDefaultName()),
            into: menu)
    }
}
