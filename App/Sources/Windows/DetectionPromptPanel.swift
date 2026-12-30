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

/// PRD 04 prompt window: a floating, non-activating panel that never becomes key,
/// so typing stays in the call app (R9). M4 draws it plain at v2's 340x184; M5 restyles it.
final class DetectionPromptPanel: NSPanel {
    /// Gets the language the switch shows.
    private let onStart: (DictationLanguage) -> Void
    private let onDismiss: () -> Void

    init(onStart: @escaping (DictationLanguage) -> Void, onDismiss: @escaping () -> Void) {
        self.onStart = onStart
        self.onDismiss = onDismiss
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 184),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // The one dark surface in the app (PRD 05).
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ card: PromptCard, source: String) {
        contentView = FirstClickHostingView(rootView: DetectionPromptView(
            card: card, source: source, onStart: onStart, onDismiss: onDismiss))
        if let visible = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: visible.maxX - frame.width - OMSpacing.s4, y: visible.maxY - frame.height - OMSpacing.s4))
        }
        orderFrontRegardless()
        // PRD 05: VoiceOver hears the prompt, because a non-activating panel is hard to reach.
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: "\(card.headline). \(card.title) · \(source)",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}

/// The panel is never key, so the first click must press the button, not just focus the window.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct DetectionPromptView: View {
    let card: PromptCard
    let source: String
    let onStart: (DictationLanguage) -> Void
    let onDismiss: () -> Void
    /// The last started meeting's language until changed here; only Start keeps the choice.
    @State private var language = SettingsStore().meetingLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: OMSpacing.s2) {
            HStack(spacing: OMSpacing.s2) {
                OatLeafMark(size: 14)
                OMEyebrow("Oatmeal")
            }
            Text(card.headline)
                .font(Font.om.sectionTitle)
                .foregroundStyle(Color.om.ink)
            Text("\(Text(card.title).fontWeight(.medium)) · \(source)")
                .font(Font.om.body)
                .foregroundStyle(Color.om.ink2)
                .lineLimit(2)
            Spacer(minLength: 0)
            OMHairline()
            HStack(spacing: OMSpacing.s2) {
                MeetingLanguageSwitch(selection: $language)
                Spacer()
                OMButton("Not now", action: onDismiss)
                OMButton("Start Oatmeal", variant: .primary) { onStart(language) }
            }
        }
        .padding(OMSpacing.s4)
        .frame(width: 340, height: 184, alignment: .topLeading)
        .background(Color.om.paper, in: RoundedRectangle(cornerRadius: OMRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: OMRadius.lg).strokeBorder(Color.om.line, lineWidth: OMHairlineWidth.standard))
    }
}
