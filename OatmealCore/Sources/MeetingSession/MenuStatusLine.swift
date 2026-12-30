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

import CoreAudio
import Foundation

/// The menu bar's status line while a meeting runs (PRD 05). Nil hands the line
/// back to dictation's own status.
public enum MenuStatusLine {
    public static func meeting(state: MeetingState, title: String?, startedAt: Date?, writingNotes: Bool, now: Date) -> String? {
        if state.isCapturing {
            let seconds = max(0, Int(now.timeIntervalSince(startedAt ?? now)))
            let elapsed = seconds >= 3600
                ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                : String(format: "%d:%02d", seconds / 60, seconds % 60)
            return "Recording “\(title ?? "Meeting")” · \(elapsed)"
        }
        return state == .finalizing || writingNotes ? "Writing notes…" : nil
    }
}

/// The status item's menu (PRD 05 "Menu bar item and menu"), in its order. The app renders it as an NSMenu.
public enum StatusMenu {
    public enum Command: Equatable, Sendable {
        /// Start Meeting and Stop Meeting.
        case meeting
        case handsFree, pasteLast, pauseDetection, openOatmeal, settings, about, quit
        /// Recorded as the Settings choice too, or reconnecting that mic would undo the pick.
        case chooseInput(InputChoice, moveDefaultTo: AudioDeviceID?)
    }

    public struct Item: Equatable, Sendable {
        public var title: String
        /// Nil disables the item.
        public var command: Command?
        public var key = ""
        public var checked = false
    }

    public enum Entry: Equatable, Sendable {
        case item(Item)
        /// The Microphone submenu, which `microphone(choice:devices:inUse:)` fills each time it opens.
        case submenu(String)
        case separator
    }

    /// The meeting's status line wins over dictation's while a meeting runs.
    public static func main(dictationStatus: String, meetingStatus: String?, meeting: MeetingState) -> [Entry] {
        [
            .item(Item(title: meetingStatus ?? dictationStatus)),
            .item(meetingItem(meeting)),
            .item(Item(title: "Start Hands-Free Dictation", command: .handsFree)),
            .item(Item(title: "Paste Last Transcript", command: .pasteLast)),
            .item(Item(title: "Pause Detection for 1 Hour", command: .pauseDetection)),
            .separator,
            .item(Item(title: "Open Oatmeal", command: .openOatmeal)),
            // Which mic Oatmeal hears through. A pick moves the system default input, like Control Center.
            .submenu("Microphone"),
            .separator,
            .item(Item(title: "Settings…", command: .settings, key: ",")),
            .item(Item(title: "About Oatmeal", command: .about)),
            .item(Item(title: "Quit Oatmeal", command: .quit, key: "q")),
        ]
    }

    private static func meetingItem(_ state: MeetingState) -> Item {
        switch state {
        case .armed, .recording: Item(title: "Stop Meeting", command: .meeting)
        case .finalizing: Item(title: "Finishing Meeting…")
        case .idle, .done, .failed: Item(title: "Start Meeting", command: .meeting)
        }
    }

    /// The check marks the kept choice; System default names the mic macOS is using.
    public static func microphone(choice: InputChoice, devices: [AudioInputDevices.Device], inUse: String?) -> [Entry] {
        let systemDefault = Item(
            title: "System default\(inUse.map { " (\($0))" } ?? "")",
            command: .chooseInput(.systemDefault, moveDefaultTo: nil), checked: choice == .systemDefault)
        let none = devices.isEmpty ? [Item(title: "No microphones found")] : []
        let picks = devices.map { device in
            let checked = if case .device(device.uid, _) = choice { true } else { false }
            return Item(title: device.name, command: .chooseInput(.device(uid: device.uid, name: device.name), moveDefaultTo: device.id),
                        checked: checked)
        }
        return ([systemDefault] + none + picks).map(Entry.item)
            + [.separator, .item(Item(title: "A pick switches your Mac's input for every app, and Oatmeal keeps it"))]
    }
}

extension StatusMenu {
    /// Quit Oatmeal's alert (PRD 05). Its Stop and Quit quits through the quit stop, which saves the meeting (PRD 02 R14).
    public struct QuitConfirmation: Equatable, Sendable {
        public let title = "Quit Oatmeal?"
        public let message = "The meeting stops and is saved."
        public let confirm = "Stop and Quit"
        public let cancel = "Cancel"
    }

    /// Asks only while a meeting captures, exactly when `MeetingCoordinator.stopForQuit` has a meeting to stop; nil quits at once.
    public static func quitConfirmation(_ meeting: MeetingState) -> QuitConfirmation? {
        meeting.isCapturing ? QuitConfirmation() : nil
    }
}
