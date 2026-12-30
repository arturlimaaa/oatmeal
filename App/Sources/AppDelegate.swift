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
import DesignSystem
import OatmealCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController?
    private(set) var dictationController: DictationController?
    private var meetingController: MeetingController?
    private var detection: DetectionPromptController?
    private var library: LibraryWindowController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Single instance, always: two copies means two event taps, two pills,
        // and a race over the History DB. The newer instance defers.
        let bundleID = Bundle.main.bundleIdentifier ?? "com.arturlimaaa.oatmeal"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty {
            Log.session.warning("another Oatmeal instance is already running — quitting this one")
            NSApp.terminate(nil)
            return
        }
        // The launch-triggering GURL Apple event arrives BETWEEN will- and
        // didFinishLaunching — registering in did- silently dropped any
        // oatmeal:// URL that cold-launched the app (production pass 2).
        registerURLHandler()
        FormattingSettingsMigration.runIfNeeded()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Light only (PRD 05 R5). The meeting prompt panel opts into dark itself.
        NSApp.appearance = NSAppearance(named: .aqua)
        // An accessory app does not reliably adopt CFBundleIconFile for the
        // standard About panel — it showed the generic placeholder. Load it
        // from the bundle explicitly.
        if let iconURL = Bundle.main.url(forResource: "Oatmeal", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
            Log.ui.info("app icon set from \(iconURL.lastPathComponent, privacy: .public) size \(icon.size.width, format: .fixed(precision: 0))")
        } else {
            Log.ui.error("app icon NOT set — url: \(Bundle.main.url(forResource: "Oatmeal", withExtension: "icns")?.path ?? "nil", privacy: .public)")
        }
        FontLoader.registerBundledFonts()
        let controller = DictationController(
            micDuringMeeting: { [weak self] in self?.meetingController?.coordinator.dictationCapture() })
        // One HistoryStore: a second connection to the same file would hit SQLITE_BUSY.
        let meetings = controller.historyStore.map { MeetingController(store: $0, speechModels: controller.speechModels) }
        meetingController = meetings
        statusItemController = StatusItemController(
            onPasteLast: { [weak controller] in controller?.pasteLastTranscript() },
            onOpenSettings: { [weak controller] in controller?.openSettings() },
            onStartHandsFree: { [weak controller] in controller?.startHandsFree() },
            onOpenAbout: { [weak controller] in controller?.openSettings(section: "about") },
            onToggleMeeting: { [weak meetings] in meetings?.toggleMeeting() },
            onPauseDetection: { [weak self] in self?.detection?.pauseForOneHour() },
            onOpenOatmeal: { [weak self] in self?.openLibrary() },
            meetingStatus: { [weak meetings] in
                guard let meetings else { return nil }
                let meta = meetings.coordinator.meta
                return MenuStatusLine.meeting(
                    state: meetings.coordinator.state, title: meta?.title, startedAt: meta?.startedAt,
                    writingNotes: { if case .enhancing = meetings.notes?.status { true } else { false } }(), now: Date())
            }
        )
        meetings?.openNote = { [weak self] meeting in self?.openLibrary(meeting: meeting?.uuidString) }
        meetings?.onStateChange = { [weak self] state in
            self?.statusItemController?.setMeetingState(state)
        }
        controller.onStatusChange = { [weak self] status in
            self?.statusItemController?.setStatusLine(status)
        }
        controller.onStatusItemState = { [weak self] state in
            self?.statusItemController?.setState(state)
        }
        controller.start()
        dictationController = controller
        meetings?.recoverInterruptedMeetings()
        // Detection only offers a meeting, so it runs only where a meeting can start.
        detection = meetings.map(DetectionPromptController.init(meetings:))
        detection?.start()
        // Replay any oatmeal:// URL that cold-launched the app.
        for url in pendingLaunchURLs { dispatch(url) }
        pendingLaunchURLs.removeAll()
        Log.session.info("Oatmeal launched (build \(Bundle.main.buildNumber, privacy: .public))")
    }

    /// The main window, at `meeting` when given. Without a database there are no meetings, so History opens instead.
    @MainActor private func openLibrary(meeting: String? = nil) {
        guard let dictation = dictationController, let store = dictation.historyStore, let meetings = meetingController else {
            dictationController?.openHistory()
            return
        }
        let library = library ?? LibraryWindowController(
            store: store, meetings: meetings,
            onRetry: { [weak dictation] in dictation?.retryDictation($0) },
            openSettings: { [weak dictation] in dictation?.openSettings(section: MainSection.aiProviders.rawValue) })
        self.library = library
        library.show(meeting: meeting)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Cmd-Q mid-recording: finalize so the CAF is complete and the words are
    /// recoverable at next launch — never silently strand a live session.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            dictationController?.prepareForTermination()
            let stopping = meetingController?.coordinator.stopForQuit { NSApp.reply(toApplicationShouldTerminate: true) } ?? false
            return stopping ? .terminateLater : .terminateNow
        }
    }

    /// oatmeal:// URL scheme — Raycast/Shortcuts automation + headless UI checks.
    /// oatmeal://settings[/general|dictation|privacy|advanced] | history | dictionary
    ///   | onboarding | start-hands-free | stop
    /// NOTE: registered via NSAppleEventManager in didFinishLaunching — the
    /// NSApplicationDelegate application(_:open:) path is NOT delivered under the
    /// SwiftUI App lifecycle.
    func registerURLHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    /// URLs that arrived before the controller existed (cold launch via URL) —
    /// replayed at the end of didFinishLaunching.
    private var pendingLaunchURLs: [URL] = []

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: urlString) else { return }
        guard dictationController != nil else {
            pendingLaunchURLs.append(url)
            return
        }
        dispatch(url)
    }

    private func dispatch(_ url: URL) {
        let command = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let section = url.pathComponents.count > 1 ? url.pathComponents[1] : nil
        Log.session.info("URL command: \(command, privacy: .public)")
        Task { @MainActor [weak self] in
            switch command {
            case "settings":
                self?.dictationController?.openSettings(section: section)
            case "history": self?.dictationController?.openHistory()
            case "dictionary": self?.dictationController?.openDictionary()
            case "onboarding":
                self?.dictationController?.presentOnboardingManually()
                if let section, let index = Int(section) {
                    // A freshly created window hasn't subscribed yet — give the
                    // flow view one beat before the jump (automation hook).
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        NotificationCenter.default.post(name: .onboardingJumpToScreen, object: index)
                    }
                }
            case "start-hands-free": self?.dictationController?.startHandsFree()
            case "stop": self?.dictationController?.coordinator.handle(.finalize)
            #if DEBUG
            // oatmeal://set/<key>/<true|false> — flips a boolean setting through
            // the REAL SettingsStore setter (and its change notification), so the
            // live-update path can be exercised headlessly. Debug builds only.
            case "set":
                let parts = url.pathComponents
                if parts.count >= 3, let value = Bool(parts[2]) {
                    Self.applyDebugSetting(key: parts[1], value: value)
                }
            #endif
            default: Log.session.warning("unknown URL: \(url.absoluteString, privacy: .public)")
            }
        }
    }

    #if DEBUG
    private static func applyDebugSetting(key: String, value: Bool) {
        let settings = SettingsStore()
        switch key {
        case "showIdleIndicator": settings.setShowIdleIndicator(value)
        case "soundsEnabled": settings.setSoundsEnabled(value)
        case "doubleTapLock": settings.setDoubleTapLock(value)
        case "experimentalNoiseHandling": settings.setExperimentalNoiseHandling(value)
        case "smartTranscription": settings.setSmartTranscription(value)
        case "smartCleanupPass": settings.setSmartCleanupPass(value)
        case "legacyTranscribeEndpoint": settings.setLegacyTranscribeEndpoint(value)
        default: Log.session.warning("debug set: unknown key \(key, privacy: .public)")
        }
    }
    #endif

}

extension Bundle {
    var buildNumber: String {
        (infoDictionary?["CFBundleVersion"] as? String) ?? "0"
    }
}
