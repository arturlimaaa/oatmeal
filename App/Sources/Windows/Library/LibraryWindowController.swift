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

import AppKit
import DesignSystem
import OatmealCore
import SwiftUI

/// The main window (PRD 05): meetings and dictations in one place. AppKit owns
/// the window, as it owns every other Oatmeal window; SwiftUI draws its content.
@MainActor
final class LibraryWindowController: NSWindowController, NSWindowDelegate {
    let model: LibraryModel

    init(
        store: HistoryStore, meetings: MeetingController, onRetry: @escaping (DictationRecord) -> Void,
        openSettings: @escaping () -> Void
    ) {
        model = LibraryModel(store: store, meetingController: meetings)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = "Oatmeal"
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(Color.om.paper)
        window.minSize = NSSize(width: 1120, height: 720)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: LibraryView(
            model: model, coordinator: meetings.coordinator, onRetry: onRetry, openSettings: openSettings))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Opens the window, pushing `meeting` over the list when given.
    func show(meeting: String? = nil) {
        model.reload()
        if let meeting {
            if model.section == .dictations { model.section = .meetings(.all) }
            model.openMeeting(id: meeting)
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.reload()
    }
}
