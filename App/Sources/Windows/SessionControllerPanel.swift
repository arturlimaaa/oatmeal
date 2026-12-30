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

/// PRD 05 floating session controller: a non-activating panel that never takes key or main, so the
/// call app keeps focus while the meeting records. It sits top right and grows from that corner.
@MainActor
final class SessionControllerPanel: NSPanel {
    private let coordinator: MeetingCoordinator
    private let onOpenNote: () -> Void
    /// Told each time the panel shows or hides, so the workspace shows the notice while it is hidden.
    private let onVisible: (Bool) -> Void
    /// The meeting whose controller the user closed; it stays closed until the next meeting.
    private var dismissed: UUID?
    /// The meeting the current view was built for.
    private var opened: UUID?

    init(coordinator: MeetingCoordinator, onOpenNote: @escaping () -> Void, onVisible: @escaping (Bool) -> Void) {
        self.coordinator = coordinator
        self.onOpenNote = onOpenNote
        self.onVisible = onVisible
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 376, height: 248),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func stateChanged(_ state: MeetingState) {
        let meeting = coordinator.meta?.id
        switch SessionControllerPresence(state: state, showing: isVisible ? opened : nil, meeting: meeting, dismissed: dismissed) {
        case .open:
            // A fresh view per meeting, so it opens expanded.
            opened = meeting
            contentView = SessionFirstClickHostingView(rootView: SessionControllerView(
                coordinator: coordinator, levels: coordinator.levels, onOpenNote: onOpenNote,
                onClose: { [weak self] in self?.dismiss() }, onSize: { [weak self] in self?.place($0) }))
            orderFrontRegardless()
            onVisible(true)
        case .close:
            orderOut(nil)
            onVisible(false)
        case .keep:
            break
        }
    }

    private func dismiss() {
        dismissed = coordinator.meta?.id
        orderOut(nil)
        onVisible(false)
    }

    private func place(_ size: CGSize) {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        setFrame(NSRect(
            x: visible.maxX - size.width - OMSpacing.s4, y: visible.maxY - size.height - OMSpacing.s4,
            width: size.width, height: size.height), display: true)
    }
}

/// The EN | PT switch on the meeting prompt and the floating controller (owner decision 44). It never starts a meeting.
struct MeetingLanguageSwitch: View {
    @Binding var selection: DictationLanguage

    var body: some View {
        Picker("Meeting language", selection: $selection) {
            ForEach(DictationLanguage.allCases, id: \.self) { Text($0.rawValue.prefix(2).uppercased()).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("The language this meeting is transcribed in")
    }
}

/// The panel is never key, so the first click must press the button, not just focus the window.
private final class SessionFirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct SessionControllerView: View {
    @ObservedObject var coordinator: MeetingCoordinator
    @ObservedObject var levels: ChannelLevels
    let onOpenNote: () -> Void
    let onClose: () -> Void
    let onSize: (CGSize) -> Void
    @State private var collapsed = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if let content = SessionControllerContent(
                state: coordinator.state, notices: coordinator.notices,
                storageError: coordinator.storageError, systemAudioFault: coordinator.systemAudioFault) {
                if collapsed { collapsedRow(content) } else { expanded(content) }
            }
        }
        .frame(width: 376)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.om.card, in: RoundedRectangle(cornerRadius: OMRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: OMRadius.lg).strokeBorder(Color.om.line, lineWidth: OMHairlineWidth.standard))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
    }

    private func expanded(_ content: SessionControllerContent) -> some View {
        VStack(alignment: .leading, spacing: OMSpacing.s3) {
            HStack(alignment: .top, spacing: OMSpacing.s2) {
                VStack(alignment: .leading, spacing: OMSpacing.s1) {
                    OMEyebrow(content.eyebrow)
                    Text(coordinator.meta?.title ?? "Meeting")
                        .font(Font.om.sectionTitle)
                        .foregroundStyle(Color.om.ink)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                elapsed
                iconButton("chevron.up", label: "Collapse") { collapsed = true }
                iconButton("xmark", label: "Close", action: onClose)
            }
            if let message = content.message {
                Text(message)
                    .font(Font.om.body)
                    .foregroundStyle(Color.om.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(content.banners, id: \.self) { banner in
                Text(banner)
                    .font(Font.om.caption)
                    .foregroundStyle(Color.om.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(OMSpacing.s2)
                    .background(Color.om.ember.opacity(0.08), in: RoundedRectangle(cornerRadius: OMRadius.sm))
            }
            if !content.bannerActions.isEmpty {
                HStack(spacing: OMSpacing.s2) { ForEach(content.bannerActions, id: \.self, content: button) }
            }
            if coordinator.state.isCapturing {
                levelRow("Me", .me, tint: OatmealSpeakerColor.me)
                levelRow("Them", .them, tint: OatmealSpeakerColor.them)
            }
            Spacer(minLength: 0)
            HStack(spacing: OMSpacing.s2) {
                if coordinator.state.isCapturing { MeetingLanguageSwitch(selection: language) }
                Spacer()
                ForEach(content.actions, id: \.self, content: button)
            }
        }
        .padding(OMSpacing.s4)
        .frame(minHeight: 248, alignment: .top)
    }

    /// A switch transcribes the audio so far again in the new language.
    private var language: Binding<DictationLanguage> {
        Binding(
            get: { coordinator.meta.flatMap { DictationLanguage(rawValue: $0.locale) } ?? .englishUS },
            set: { coordinator.switchLanguage(to: $0.locale) })
    }

    /// PRD 05: collapsed shows the dot, the timer and Stop; the chevron brings the rest back.
    private func collapsedRow(_ content: SessionControllerContent) -> some View {
        HStack(spacing: OMSpacing.s2) {
            if coordinator.state.isCapturing { OMRecDot() }
            elapsed
            Spacer(minLength: 0)
            if content.actions.contains(.stop) { button(.stop) }
            iconButton("chevron.down", label: "Expand") { collapsed = false }
        }
        .padding(.horizontal, OMSpacing.s4)
        .padding(.vertical, OMSpacing.s2)
    }

    private var elapsed: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(coordinator.meta.map { SessionControllerContent.elapsed(from: $0.startedAt, to: $0.endedAt ?? context.date) } ?? "")
                .font(Font.om.meta)
                .monospacedDigit()
                .foregroundStyle(Color.om.ink2)
                .padding(.horizontal, OMSpacing.s2)
                .padding(.vertical, 2)
                .background(Color.om.paper2, in: Capsule())
        }
    }

    /// Re-reads the level ten times a second, so a channel that stops delivering falls flat.
    private func levelRow(_ label: String, _ channel: Channel, tint: Color) -> some View {
        HStack(spacing: OMSpacing.s3) {
            Text(label)
                .font(Font.om.eyebrow)
                .foregroundStyle(tint)
                .frame(width: 40, alignment: .leading)
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                WaveformView(level: levels.level(channel, at: context.date), processing: false, meterTint: tint)
            }
            .accessibilityLabel("\(label) level")
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func button(_ action: SessionControllerContent.Action) -> some View {
        switch action {
        case .stop: OMButton(action.title, variant: .destructive) { Task { await coordinator.stop(.manual) } }
        case .openNote: OMButton(action.title, action: onOpenNote)
        case .retry: OMButton(action.title) { Task { await coordinator.retry() } }
        case .openSystemSettings: OMButton(action.title) { openURL(SystemAudioFault.settingsURL) }
        case .retrySystemAudio: OMButton(action.title) { coordinator.rebuildSystemAudio() }
        }
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Font.om.symbol(11, weight: .semibold))
                .foregroundStyle(Color.om.ink3)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
