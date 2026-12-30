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
import ApplicationServices
import AVFoundation
import DesignSystem
import ServiceManagement
import SwiftUI
import OatmealCore

/// First-launch onboarding (PRD 05): welcome → mic → accessibility → calendar →
/// system audio → Globe key → how-to → try it → done. Brand pane on the left, one step on the right.
@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private var onClosed: (() -> Void)?

    convenience init(
        onFinished: @escaping () -> Void,
        onClosed: @escaping () -> Void,
        latestRecord: @escaping () -> DictationRecord? = { nil }
    ) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 600),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = ""
        window.titlebarAppearsTransparent = true
        // Pin the SwiftUI content to the design size — assigning an NSHostingView
        // whose fitting size is unbounded (Spacer + maxHeight: .infinity) resizes
        // the window to near screen height.
        window.contentView = NSHostingView(
            rootView: OnboardingFlow(onFinished: onFinished, latestRecord: latestRecord)
                .frame(width: 880, height: 600)
        )
        window.setContentSize(NSSize(width: 880, height: 600))
        window.center()
        // Setup sends people into System Settings twice (microphone, then
        // accessibility), and every trip steals focus. Oatmeal is an accessory app,
        // so it has no Dock icon and no Cmd-Tab entry — once this window fell
        // behind System Settings there was NO way back to it except finding the
        // menu bar icon, and users reported exactly that. Floating keeps it in
        // sight the whole time, which also means they watch the checkmark flip.
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        self.init(window: window)
        self.onClosed = onClosed
        window.delegate = self
    }

    /// Red-button close mid-flow must stop any live resources — the mic-test
    /// engine kept the mic (and the orange dot) alive forever.
    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.post(name: .onboardingWindowClosed, object: nil)
        onClosed?()
    }
}

extension Notification.Name {
    static let onboardingWindowClosed = Notification.Name("com.arturlimaaa.oatmeal.onboarding.closed")
    static let onboardingJumpToScreen = Notification.Name("com.arturlimaaa.oatmeal.onboarding.jump")
}

extension EnvironmentValues {
    /// The step the brand pane and the footer dashes count, 1 to 4.
    @Entry var onboardingPhase = 1
}

private struct OnboardingFlow: View {
    let onFinished: () -> Void
    var latestRecord: () -> DictationRecord? = { nil }

    /// Raw values are the oatmeal://onboarding/<n> deep-link indices.
    enum Screen: Int, CaseIterable {
        case welcome, microphone, accessibility, calendar, systemAudio, globeKey, howTo, tryIt, done

        var phase: Int {
            switch self {
            case .welcome: return 1
            case .microphone, .accessibility, .calendar, .systemAudio: return 2
            case .globeKey, .howTo, .tryIt: return 3
            case .done: return 4
            }
        }
    }

    @State private var screen: Screen = .welcome
    /// Where we came from, so Back honours screens that were skipped (the Globe
    /// step) instead of guessing with rawValue - 1.
    @State private var backStack: [Screen] = []

    var body: some View {
        HStack(spacing: 0) {
            BrandPane(phase: screen.phase)
            currentScreen
                .id(screen)
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                ))
                .padding(.horizontal, OMSpacing.s7)
                .padding(.top, OMSpacing.s8)
                .padding(.bottom, OMSpacing.s6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                .environment(\.onboardingPhase, screen.phase)
                .overlay(alignment: .topLeading) {
                    if !backStack.isEmpty {
                        Button(action: goBack) {
                            Label("Back", systemImage: "chevron.left")
                                .font(Font.om.button)
                                .foregroundStyle(Color.om.ink2)
                                .padding(.horizontal, OMSpacing.s3)
                                .padding(.vertical, OMSpacing.s1)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut("[", modifiers: .command)
                        .padding(.leading, OMSpacing.s4)
                        .padding(.top, OMSpacing.s3)
                        .transition(.opacity)
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.om.paper)
        .animation(OMMotion.expressiveDefaultSpatial, value: screen)
        // oatmeal://onboarding/<n> — deep-link to a screen (automation + UI checks).
        .onReceive(NotificationCenter.default.publisher(for: .onboardingJumpToScreen)) { note in
            if let index = note.object as? Int, let target = Screen(rawValue: index) {
                backStack.append(screen)
                screen = target
            }
        }
    }

    @ViewBuilder
    private var currentScreen: some View {
        switch screen {
        case .welcome: WelcomeScreen(onNext: { advance() })
        case .microphone: MicScreen(onNext: { advance() })
        case .accessibility: AccessibilityScreen(onNext: { advance() })
        case .calendar: CalendarScreen(onNext: { advance() })
        case .systemAudio: SystemAudioScreen(onNext: { advance() })
        case .globeKey: GlobeKeyScreen(onNext: { advance() })
        case .howTo: HowToScreen(onNext: { advance() })
        case .tryIt: TryItScreen(onNext: { advance() }, latestRecord: latestRecord)
        case .done: DoneScreen(onFinish: onFinished)
        }
    }

    private func advance() {
        var next = Screen(rawValue: screen.rawValue + 1) ?? .done
        // The Globe screen only matters when fn IS the dictation key and the
        // system still claims its short press (experience.md S5).
        if next == .globeKey,
           SettingsStore().hotkeyKey != .fn
            || !FnUsageAdvisor.currentGlobeKeyAction().conflictsWithFnHotkey {
            next = .howTo
        }
        backStack.append(screen)
        screen = next
    }

    private func goBack() {
        guard let previous = backStack.popLast() else { return }
        screen = previous
    }
}

// MARK: - Shared pieces

/// v2's left rail: the leaf, the bowl, and a two-line headline that changes per phase.
private struct BrandPane: View {
    let phase: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OatLeafMark(size: 24, tint: Color.om.ink)
                .padding(.top, OMSpacing.s8)
                .padding(.leading, OMSpacing.s7)
            Spacer()
            OatmealBowlMark(size: 220)
                .frame(maxWidth: .infinity)
            Spacer()
            Text("\(Text(lines.0).foregroundStyle(Color.om.ink))\n\(Text(lines.1).italic().foregroundStyle(Color.om.ink2))")
                .font(Font.om.title)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, OMSpacing.s7)
                .padding(.bottom, OMSpacing.s7)
        }
        .frame(maxWidth: 450, maxHeight: .infinity, alignment: .leading)
        .background(Color.om.paper2)
        .overlay(alignment: .trailing) { OMHairline(.vertical).ignoresSafeArea() }
    }

    private var lines: (String, String) {
        switch phase {
        case 1: return ("Welcome", "to Oatmeal.")
        case 2: return ("Four", "tiny asks.")
        case 3: return ("Hold a key.", "Say the thing.")
        default: return ("All set.", "Serve warm.")
        }
    }
}

private struct FooterAction {
    let title: String
    var enabled = true
    let action: () -> Void
}

/// One step: eyebrow, headline, body, the step's own controls, then the shared
/// footer with step dashes, "Skip for now" and the continue button.
private struct ScreenScaffold<Content: View>: View {
    let headline: String?
    let body_: String
    let primary: FooterAction
    let skip: (() -> Void)?
    let content: Content
    @Environment(\.onboardingPhase) private var phase

    init(
        _ headline: String?,
        _ body: String,
        primary: FooterAction,
        skip: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.headline = headline
        self.body_ = body
        self.primary = primary
        self.skip = skip
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OMEyebrow("Step \(phase) of 4")
            VStack(alignment: .leading, spacing: OMSpacing.s4) {
                if let headline {
                    Text(headline)
                        .font(Font.om.sectionTitle)
                        .foregroundStyle(Color.om.ink)
                }
                Text(body_)
                    .font(Font.om.body)
                    .foregroundStyle(Color.om.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
            .padding(.top, OMSpacing.s2)
            Spacer(minLength: OMSpacing.s4)
            OMHairline()
            HStack(spacing: OMSpacing.s2) {
                StepDashes(phase: phase)
                Spacer()
                if let skip {
                    OMButton("Skip for now", variant: .secondary, action: skip)
                }
                OMButton(variant: .primary, action: primary.action) {
                    HStack(spacing: OMSpacing.s1) {
                        Text(primary.title)
                        Image(systemName: "chevron.right").font(Font.om.symbol(9))
                    }
                }
                .disabled(!primary.enabled)
            }
            .padding(.top, OMSpacing.s4)
        }
    }
}

/// v2's 20x3 step bars: `ink` up to the current phase, `line2` after it.
private struct StepDashes: View {
    let phase: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...4, id: \.self) { index in
                Capsule()
                    .fill(index <= phase ? Color.om.ink : Color.om.line2)
                    .frame(width: 20, height: 3)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(phase) of 4")
    }
}

private struct PermissionCard: View {
    let icon: String
    let title: String
    let granted: Bool
    var actionTitle = "Grant"
    let action: () -> Void

    var body: some View {
        OMCard {
            HStack(spacing: OMSpacing.s3) {
                Image(systemName: icon)
                    .font(Font.om.symbol(18))
                    .foregroundStyle(granted ? Color.om.sage2 : Color.om.ink)
                    .frame(width: 28)
                Text(title)
                    .font(Font.om.body)
                    .foregroundStyle(Color.om.ink)
                Spacer()
                if granted {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.om.sage2)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    OMButton(actionTitle, variant: .secondary, action: action)
                }
            }
        }
        .animation(OMMotion.expressiveFastSpatial, value: granted)
    }
}

/// A live level meter on a card capsule, sized like the pill.
private struct MeterCapsule<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: 200, height: 48)
            .background(Capsule().fill(Color.om.card))
            .overlay(Capsule().strokeBorder(Color.om.line, lineWidth: OMHairlineWidth.standard))
    }
}

// MARK: - Screens

private struct WelcomeScreen: View {
    let onNext: () -> Void

    var body: some View {
        ScreenScaffold(
            nil,
            "Hold a key to dictate anywhere. When a call starts, Oatmeal offers to take notes. Speech is transcribed on this Mac.",
            primary: FooterAction(title: "Get started", action: onNext)
        ) {
            EmptyView()
        }
    }
}

private struct MicScreen: View {
    let onNext: () -> Void
    @State private var granted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var level: Float = 0
    @State private var meter: AudioCaptureEngine?
    @State private var heard = false
    @State private var advancing = false
    @State private var speechFrames = 0
    /// Users reported setup picking the wrong input with no way to change it —
    /// the menu bar has had a Microphone submenu all along, but onboarding, the
    /// one place you are actually watching a level meter, did not.
    @State private var inputs: [AudioInputDevices.Device] = []
    @State private var selectedInput: AudioDeviceID?
    /// Counts level callbacks, NOT their value. A live mic in a silent room still
    /// ticks (with level ~0); a device that delivers nothing never ticks at all,
    /// which is the only way to tell "quiet" from "dead" from up here.
    @State private var meterTicks = 0
    @State private var deadDevice = false
    @State private var deadCheck: Timer?
    /// Loudest thing heard since this device was selected. A Bluetooth headset on
    /// the HFP path can be live but so quiet it never reaches the "heard you"
    /// threshold — indistinguishable, from the user's side, from a dead mic,
    /// because the waveform idles either way.
    @State private var maxLevel: Float = 0
    @State private var settled = false
    /// macOS asks ONCE per install. After a denial the prompt never reappears,
    /// so the button must stop pretending and send the user to System Settings.
    @State private var denied = AVCaptureDevice.authorizationStatus(for: .audio) == .denied
        || AVCaptureDevice.authorizationStatus(for: .audio) == .restricted
    @State private var pollTimer: Timer?

    // "Can we listen?" read as surveillance (dogfood). This screen is a mic
    // CHECK, so it behaves like one: say hello, Oatmeal hears you, it moves on.
    private var headline: String {
        if granted { return "Say hello." }
        return denied ? "The mic is switched off." : "Turn on the mic."
    }
    private var sub: String {
        if heard { return "Heard you loud and clear." }
        if granted { return "Oatmeal is listening — this just checks your mic." }
        return denied
            ? "macOS only asks once. Turn Oatmeal on under Privacy & Security → Microphone, then come back."
            : "macOS asks once. Oatmeal only ever records while you're dictating."
    }

    var body: some View {
        // Speaking IS the continue gesture; Continue remains for silent rooms and
        // users who can't speak. Without the mic there is nothing to continue to.
        ScreenScaffold(headline, sub, primary: FooterAction(title: "Continue", enabled: granted, action: { advance() })) {
            VStack(alignment: .leading, spacing: OMSpacing.s4) {
                if granted {
                    MeterCapsule {
                        ZStack {
                            WaveformView(level: level, processing: false)
                                .opacity(heard ? 0 : 1)
                            if heard {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(Font.om.symbol(26))
                                    .foregroundStyle(Color.om.sage2)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                    }
                    .animation(OMMotion.expressiveDefaultSpatial, value: heard)
                    .animation(OMMotion.defaultEffects, value: maxLevel >= 0.06)
                    .onAppear(perform: startMeter)
                    .onDisappear(perform: stopMeter)
                    .onReceive(NotificationCenter.default.publisher(for: .onboardingWindowClosed)) { _ in
                        stopMeter() // window close bypasses onDisappear
                    }
                    // Always say what the mic is doing. The waveform breathes
                    // whether or not anything is arriving, so on its own it can
                    // never answer "is this working?".
                    if let status = micStatus {
                        Text(status.text)
                            .font(Font.om.caption)
                            .foregroundStyle(status.bad ? Color.om.ember : Color.om.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity)
                    }
                    if inputs.count > 1 {
                        Picker("", selection: Binding(
                            get: { selectedInput ?? AudioInputDevices.currentDefaultID() },
                            set: { newValue in
                                guard let newValue, newValue != selectedInput else { return }
                                selectedInput = newValue
                                // Moves the SYSTEM default, exactly like the menu
                                // bar picker and Control Center — Oatmeal always
                                // records from the default rather than pinning a
                                // device, which kills the tap on macOS 26.
                                AudioInputDevices.setDefault(id: newValue)
                                // Re-arm: the level meter is bound to whatever was
                                // open when it started, so a switch has to restart
                                // it or the user watches the OLD mic.
                                heard = false
                                speechFrames = 0
                                stopMeter()
                                startMeter()
                            }
                        )) {
                            ForEach(inputs) { device in
                                Text(device.name).tag(Optional(device.id))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 260)
                        .font(Font.om.caption)
                    }
                } else {
                    PermissionCard(
                        icon: "mic.fill",
                        title: "Microphone",
                        granted: granted,
                        actionTitle: denied ? "Open System Settings" : "Allow microphone"
                    ) {
                        if denied {
                            NSWorkspace.shared.open(URL(string:
                                "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                        } else {
                            AVCaptureDevice.requestAccess(for: .audio) { ok in
                                Task { @MainActor in
                                    granted = ok
                                    denied = !ok
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            inputs = AudioInputDevices.list()
            selectedInput = AudioInputDevices.currentDefaultID()
            // A grant made in System Settings after Don't Allow never calls back,
            // and Continue waits on it, so read the status again every second.
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                Task { @MainActor in
                    let status = AVCaptureDevice.authorizationStatus(for: .audio)
                    granted = status == .authorized
                    denied = status == .denied || status == .restricted
                }
            }
        }
        .onDisappear { pollTimer?.invalidate() }
        .onReceive(NotificationCenter.default.publisher(for: .onboardingWindowClosed)) { _ in
            pollTimer?.invalidate() // window close bypasses onDisappear
        }
        .onReceive(NotificationCenter.default.publisher(for: .defaultInputChanged).receive(on: RunLoop.main)) { _ in
            inputs = AudioInputDevices.list()
            selectedInput = AudioInputDevices.currentDefaultID()
        }
        .onChange(of: level) { _, value in
            // Sustained speech energy, not a door slam or chair scrape: ~150ms
            // above the speech threshold before it counts as "hello".
            guard !heard else { return }
            if value > 0.18 {
                speechFrames += 1
                if speechFrames >= 7 {
                    heard = true
                    advance(after: 0.9)
                }
            } else {
                speechFrames = max(0, speechFrames - 1)
            }
        }
    }

    private func advance(after delay: TimeInterval = 0) {
        guard !advancing else { return }
        advancing = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            stopMeter()
            onNext()
        }
    }
    /// What to tell the user about the input, in plain terms.
    private var micStatus: (text: String, bad: Bool)? {
        guard !heard else { return nil }
        let name = currentInputName ?? "this input"
        if deadDevice {
            return ("No sound is reaching Oatmeal from \(name). Pick a different input below.", true)
        }
        if maxLevel >= 0.06 {
            // Something is definitely arriving — say so, even before it is loud
            // enough to count as "hello".
            return ("Picking up sound from \(name) — keep going.", false)
        }
        if settled {
            return ("Barely hearing anything from \(name). Speak up, or pick a different input below.", true)
        }
        return ("Listening on \(name)…", false)
    }

    private var currentInputName: String? {
        let id = selectedInput ?? AudioInputDevices.currentDefaultID()
        return inputs.first { $0.id == id }?.name
    }

    private func startMeter() {
        meterTicks = 0
        deadDevice = false
        maxLevel = 0
        settled = false
        deadCheck?.invalidate()
        // Bluetooth inputs can take a second or two to negotiate before the first
        // buffer lands, so this waits well past the built-in mic's ~270ms.
        deadCheck = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: false) { _ in
            Task { @MainActor in
                if meterTicks == 0 { deadDevice = true }
                // Past this point "quiet" is a real observation, not just a mic
                // that has not warmed up yet.
                settled = true
                Log.ui.info("mic check on \(currentInputName ?? "?", privacy: .public): \(meterTicks) callbacks, peak \(maxLevel, format: .fixed(precision: 3))")
            }
        }
        let engine = AudioCaptureEngine()
        engine.onLevel = { value in
            Task { @MainActor in
                level = value
                meterTicks += 1
                maxLevel = max(maxLevel, value)
            }
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("onboarding-mic-test.caf")
        try? engine.start(writingTo: scratch)
        meter = engine
    }

    private func stopMeter() {
        // Fire-and-forget: the meter's audio is a scratch file nobody reads, and
        // the screen must never wait on teardown.
        if let engine = meter {
            Task.detached(priority: .utility) { _ = await engine.stop() }
        }
        meter = nil
        deadCheck?.invalidate()
        deadCheck = nil
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("onboarding-mic-test.caf"))
    }
}

private struct AccessibilityScreen: View {
    let onNext: () -> Void
    @State private var granted = AXIsProcessTrusted()
    @State private var pollTimer: Timer?
    @State private var slowGrant = false

    var body: some View {
        ScreenScaffold(
            "Let it type for you.",
            "macOS needs your OK before Oatmeal can place text at your cursor.",
            primary: FooterAction(title: "Continue", enabled: granted, action: onNext)
        ) {
            VStack(alignment: .leading, spacing: OMSpacing.s4) {
                PermissionCard(icon: "keyboard", title: "Accessibility", granted: granted) {
                    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    _ = AXIsProcessTrustedWithOptions(options)
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
                if slowGrant && !granted {
                    Text("Granted but not detected? A relaunch may be needed.")
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ink2)
                }
            }
        }
        .onAppear {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                Task { @MainActor in
                    let trusted = AXIsProcessTrusted()
                    if trusted, !granted {
                        // Wake the engine NOW — otherwise the Try-It screen two
                        // steps later is dead until relaunch (production pass 2).
                        NotificationCenter.default.post(name: .gtSettingDidChange, object: "accessibility")
                        // They are standing in System Settings right now. Bring
                        // the flow back so the next step is in front of them
                        // rather than behind whatever they were just using.
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    granted = trusted
                }
            }
            Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { _ in
                Task { @MainActor in slowGrant = true }
            }
        }
        .onDisappear {
            pollTimer?.invalidate()
        }
    }
}

private struct CalendarScreen: View {
    let onNext: () -> Void
    @State private var allowed = CalendarService.hasFullAccess
    @State private var undecided = CalendarService.accessUndecided

    var body: some View {
        ScreenScaffold(
            "See which meeting you're in.",
            "With calendar access, a call that starts near an event takes its title, and Oatmeal offers to start before events with 2 or more people.",
            primary: FooterAction(title: "Continue", enabled: allowed, action: onNext),
            skip: allowed ? nil : onNext
        ) {
            PermissionCard(
                icon: "calendar",
                title: "Calendar",
                granted: allowed,
                actionTitle: undecided ? "Allow calendar" : "Open System Settings"
            ) {
                if undecided {
                    // Detection owns the event store; asking through it means it sees events at once.
                    NotificationCenter.default.post(name: .requestCalendarAccess, object: nil)
                } else {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .calendarAccessChanged)) { _ in
            allowed = CalendarService.hasFullAccess
            undecided = CalendarService.accessUndecided
        }
    }
}

/// PRD 05 step 4: no API reads the system audio grant, so the button runs `SystemAudioProbe`, which also
/// raises the TCC prompt. The probe plays a short tone, so it runs only on this click.
private struct SystemAudioScreen: View {
    let onNext: () -> Void
    @State private var check = Check.notRun
    @Environment(\.openURL) private var openURL

    enum Check: Equatable {
        case notRun, listening, heard, nothingHeard
        case failed(String)
    }

    var body: some View {
        ScreenScaffold(
            "Hear the other side.",
            "In a meeting you start, Oatmeal records what your Mac plays, so the note has both sides. To check, it plays a short, quiet sound.",
            primary: FooterAction(title: "Continue", enabled: check == .heard, action: onNext),
            skip: check == .heard ? nil : onNext
        ) {
            VStack(alignment: .leading, spacing: OMSpacing.s3) {
                PermissionCard(
                    icon: "speaker.wave.2",
                    title: "System audio",
                    granted: check == .heard,
                    actionTitle: check == .notRun ? "Allow system audio" : "Try again",
                    action: probe
                )
                .disabled(check == .listening)
                result
            }
        }
    }

    @ViewBuilder private var result: some View {
        switch check {
        case .notRun:
            EmptyView()
        case .listening:
            caption("Listening…")
        case .heard:
            caption("Heard system audio")
        case .nothingHeard:
            caption("Nothing heard. Allow Oatmeal under System Settings > Privacy & Security > Screen & System Audio Recording.")
            OMButton("Open System Settings", variant: .secondary) { openURL(SystemAudioFault.settingsURL) }
        case .failed(let reason):
            caption("Oatmeal couldn't check system audio: \(reason).")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Font.om.caption)
            .foregroundStyle(Color.om.ink2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func probe() {
        check = .listening
        Task { @MainActor in
            do {
                check = try await SystemAudioProbe.run() == .granted ? .heard : .nothingHeard
                SettingsStore().setSystemAudioProbed()
            } catch {
                check = .failed(error.localizedDescription)
            }
        }
    }
}

private struct GlobeKeyScreen: View {
    let onNext: () -> Void
    @State private var fixed = !FnUsageAdvisor.currentGlobeKeyAction().conflictsWithFnHotkey
    @State private var pollTimer: Timer?

    var body: some View {
        ScreenScaffold(
            "Make the 🌐 key yours.",
            "macOS currently uses the Globe key for its own shortcut. One switch and it's your dictation key.",
            primary: FooterAction(title: "Continue", enabled: fixed, action: onNext),
            skip: fixed ? nil : onNext
        ) {
            VStack(alignment: .leading, spacing: OMSpacing.s4) {
                OMCard {
                    VStack(alignment: .leading, spacing: OMSpacing.s2) {
                        Text("In Keyboard settings, set:")
                            .font(Font.om.caption)
                            .foregroundStyle(Color.om.ink2)
                        Text("Press 🌐 key to  →  Do Nothing")
                            .font(Font.om.rowTitle)
                            .foregroundStyle(Color.om.ink)
                    }
                }

                if fixed {
                    Label("Done — the Globe key is yours", systemImage: "checkmark.circle.fill")
                        .font(Font.om.body)
                        .foregroundStyle(Color.om.sage2)
                } else {
                    OMButton("Open Keyboard Settings", variant: .secondary) {
                        NSWorkspace.shared.open(FnUsageAdvisor.keyboardSettingsURL)
                    }
                }

                if FnUsageAdvisor.karabinerIsPresent() {
                    Text("Karabiner-Elements is running — if fn doesn't respond, add Oatmeal to its exclusions.")
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                Task { @MainActor in
                    fixed = !FnUsageAdvisor.currentGlobeKeyAction().conflictsWithFnHotkey
                }
            }
        }
        .onDisappear {
            pollTimer?.invalidate()
        }
    }
}

/// Teach the product, not just prove it works (dogfood): the three gestures,
/// with the user's ACTUAL configured key, before the hands-on Try It.
private struct HowToScreen: View {
    let onNext: () -> Void
    private let keyName = SettingsStore().hotkeyKey.displayName

    var body: some View {
        ScreenScaffold(
            "Talk to Oatmeal.",
            "Three gestures — that's the whole product.",
            primary: FooterAction(title: "Got it", action: onNext)
        ) {
            OMCard {
                VStack(alignment: .leading, spacing: OMSpacing.s3) {
                    gestureRow(keys: [keyName], title: "Hold and talk",
                               detail: "Release, and your words land at your cursor.")
                    gestureRow(keys: [keyName, "space"], title: "Go hands-free",
                               detail: "Tap Space while holding — talk as long as you like, tap \(keyName) to finish.")
                    gestureRow(keys: ["esc"], title: "Changed your mind",
                               detail: "Cancels the dictation. Long recordings are kept in History.")
                }
            }
        }
    }

    private func gestureRow(keys: [String], title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: OMSpacing.s1) {
            HStack(spacing: OMSpacing.s1) {
                ForEach(keys, id: \.self) { key in
                    OMKbd(key)
                }
            }
            Text(title)
                .font(Font.om.body)
                .foregroundStyle(Color.om.ink)
            Text(detail)
                .font(Font.om.caption)
                .foregroundStyle(Color.om.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct TryItScreen: View {
    let onNext: () -> Void
    var latestRecord: () -> DictationRecord? = { nil }
    @State private var text = ""
    @State private var celebrated = false
    @State private var revealRaw: String?
    @State private var revealClean: String?
    @State private var fetchTask: Task<Void, Never>?

    private let keyName = SettingsStore().hotkeyKey.displayName
    private var hasWords: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private static let script = "Let's schedule the meeting for Friday at 2 pm."

    var body: some View {
        // Words in the field = the moment to move forward. Skipping is a
        // quiet option only while it's empty (dogfood: "Skip for now"
        // lingering after success wasn't helpful).
        ScreenScaffold(
            "Try it.",
            "Click into the field, hold \(keyName), and say:",
            primary: FooterAction(title: "Continue", enabled: hasWords, action: onNext),
            skip: hasWords ? nil : onNext
        ) {
            VStack(alignment: .leading, spacing: OMSpacing.s3) {
                if revealRaw == nil {
                    Text("“\(Self.script)” (or say anything you like)")
                        .font(Font.om.body)
                        .italic()
                        .foregroundStyle(Color.om.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $text)
                        .font(Font.om.bodyParagraph)
                        .foregroundStyle(Color.om.ink)
                        .scrollContentBackground(.hidden)
                        .padding(OMSpacing.s3)
                        .frame(maxWidth: .infinity, minHeight: 96, maxHeight: 96)
                        .background(RoundedRectangle(cornerRadius: OMRadius.lg).fill(Color.om.card))
                        .overlay(RoundedRectangle(cornerRadius: OMRadius.lg).strokeBorder(Color.om.line2, lineWidth: OMHairlineWidth.standard))
                    if text.isEmpty {
                        Text("Your words will land here.")
                            .font(Font.om.bodyParagraph)
                            .foregroundStyle(Color.om.ink3)
                            .padding(OMSpacing.s4)
                            .allowsHitTesting(false)
                    }
                }
                if let raw = revealRaw, let clean = revealClean {
                    // The reveal: what the pipeline actually did to their words —
                    // real record data, shown only when a real difference exists.
                    // The two rows ARE the story — no caption needed.
                    VStack(alignment: .leading, spacing: 3) {
                        revealRow(label: "You said", value: raw, emphasized: false)
                        revealRow(label: "Oatmeal wrote", value: clean, emphasized: true)
                    }
                    .padding(OMSpacing.s3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: OMRadius.md).fill(Color.om.paper2))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if celebrated {
                    Text("You just dictated \(text.split(separator: " ").count) words. That's the whole trick.")
                        .font(Font.om.body)
                        .foregroundStyle(Color.om.ink2)
                }
            }
            .animation(OMMotion.expressiveDefaultSpatial, value: revealRaw)
        }
        .onChange(of: text) { _, newValue in
            if !celebrated, newValue.split(separator: " ").count >= 2 {
                celebrated = true
            }
            if hasWords, fetchTask == nil {
                fetchReveal()
            }
        }
        .onDisappear {
            fetchTask?.cancel()
            fetchTask = nil
        }
    }

    private func revealRow(label: String, value: String, emphasized: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: OMSpacing.s2) {
            Text(label)
                .font(Font.om.meta)
                .foregroundStyle(Color.om.ink2)
                .frame(width: 92, alignment: .trailing)
            Text(value)
                .font(emphasized ? Font.om.body : Font.om.caption)
                .italic(!emphasized)
                .foregroundStyle(emphasized ? Color.om.ink : Color.om.ink2)
                .lineLimit(2)
        }
    }
    /// The record lands moments after the text does — fetch with one retry, and
    /// only show the card when their words genuinely changed.
    private func fetchReveal() {
        fetchTask = Task { @MainActor in
            for delay in [0.4, 1.0] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                guard let record = latestRecord(),
                      let clean = record.cleanedTranscript, !clean.isEmpty,
                      let raw = record.rawTranscript, Self.normalized(raw) != Self.normalized(clean) else { continue }
                revealRaw = raw
                revealClean = clean
                return
            }
        }
    }

    private static func normalized(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private struct DoneScreen: View {
    let onFinish: () -> Void
    // Default ON — consent by visibility; the finish handler reconciles against
    // the real SMAppService state, so unchecking on a re-run actually disables.
    @State private var launchAtLogin = true

    var body: some View {
        ScreenScaffold(
            "You're set.",
            "Oatmeal lives in your menu bar now. Hold \(SettingsStore().hotkeyKey.displayName) anywhere and start talking.",
            primary: FooterAction(title: "Start dictating", action: finish)
        ) {
            VStack(alignment: .leading, spacing: OMSpacing.s4) {
                Text("Teach it your jargon in Settings → Dictionary.")
                    .font(Font.om.body)
                    .foregroundStyle(Color.om.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Start Oatmeal at login", isOn: $launchAtLogin)
                    .toggleStyle(.checkbox)
                    .font(Font.om.body)
                    .foregroundStyle(Color.om.ink)
            }
        }
    }

    private func finish() {
        let enabled = SMAppService.mainApp.status == .enabled
        do {
            if launchAtLogin, !enabled {
                try SMAppService.mainApp.register()
            } else if !launchAtLogin, enabled {
                // Re-run onboarding + uncheck must actually disable it.
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Dev/translocated builds throw routinely — never block
            // finishing onboarding on the login item.
            Log.ui.error("onboarding launch-at-login failed: \(error)")
        }
        onFinish()
    }
}
