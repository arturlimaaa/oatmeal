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
import Combine
import DesignSystem
import ServiceManagement
import SwiftUI
import OatmealCore

/// The one app window — System Settings idiom: icon-tile sidebar, grouped detail.
/// Your data (History, Dictionary) on top; app configuration below.
@MainActor
final class MainWindowController: NSWindowController {
    private var hosting: NSHostingView<MainView>?
    private let model: MainWindowModel
    private var titleObserver: AnyCancellable?

    init(
        store: HistoryStore?,
        speechModels: SpeechModelInstaller,
        onRetry: @escaping (DictationRecord) -> Void,
        onDeleteAllHistory: @escaping () -> Void
    ) {
        model = MainWindowModel()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = model.selection.title
        window.titlebarAppearsTransparent = true
        window.center()
        super.init(window: window)
        // System Settings idiom: the titlebar names the selected pane (the app
        // name already anchors the sidebar header).
        titleObserver = model.$selection.sink { [weak window] section in
            window?.title = section.title
        }
        window.contentView = NSHostingView(rootView: MainView(
            model: model,
            store: store,
            speechModels: speechModels,
            onRetry: onRetry,
            onDeleteAllHistory: onDeleteAllHistory
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(section: MainSection) {
        model.selection = section
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum MainSection: String, CaseIterable, Identifiable {
    case history, dictionary
    case general, dictation, meetings, aiProviders, privacy, advanced
    case about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .history: return "History"
        case .dictionary: return "Dictionary"
        case .general: return "General"
        case .dictation: return "Dictation"
        case .meetings: return "Meetings"
        case .aiProviders: return "AI Providers"
        case .privacy: return "Privacy & Storage"
        case .advanced: return "Advanced"
        case .about: return "About"
        }
    }

    var icon: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .dictionary: return "character.book.closed.fill"
        case .general: return "gearshape.fill"
        case .dictation: return "waveform"
        case .meetings: return "person.2.fill"
        case .aiProviders: return "sparkles"
        case .privacy: return "hand.raised.fill"
        case .advanced: return "wrench.and.screwdriver.fill"
        case .about: return "info.circle.fill"
        }
    }

    /// Tiles carry a `paper` glyph, so each tint holds 3:1 against it (WCAG non-text contrast).
    var tileColor: Color {
        switch self {
        case .history, .about: return Color.om.ring
        case .dictionary: return Color.om.oat2
        case .general: return Color.om.ink3
        case .dictation: return Color.om.sage2
        case .meetings: return Color.om.ember
        case .aiProviders: return Color.om.sage
        case .privacy: return Color.om.ink2
        case .advanced: return Color.om.ink
        }
    }

    static let dataSections: [MainSection] = [.history, .dictionary]
    static let settingsSections: [MainSection] = [.general, .dictation, .meetings, .aiProviders, .privacy, .advanced, .about]
}

@MainActor
final class MainWindowModel: ObservableObject {
    @Published var selection: MainSection = .history
}

private struct MainView: View {
    @ObservedObject var model: MainWindowModel
    let store: HistoryStore?
    let speechModels: SpeechModelInstaller
    let onRetry: (DictationRecord) -> Void
    let onDeleteAllHistory: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            OMHairline(.vertical)
            detail
        }
        .frame(minWidth: 880, minHeight: 580)
        .background(Color.om.paper)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: OMSpacing.s2) {
                OatLeafMark(size: 18, tint: Color.om.ink)
                Text("Oatmeal")
                    .font(Font.om.rowTitle)
                    .foregroundStyle(Color.om.ink)
            }
            .padding(.horizontal, OMSpacing.s3)
            .padding(.top, OMSpacing.s5)
            .padding(.bottom, OMSpacing.s3)
            ForEach(MainSection.dataSections) { section in
                SidebarRow(section: section, selected: model.selection == section) {
                    model.selection = section
                }
            }
            // ink2, not ink3: ink3 fails WCAG AA on paper2.
            OMEyebrow("Settings", color: Color.om.ink2)
                .padding(.horizontal, OMSpacing.s3)
                .padding(.top, OMSpacing.s4)
                .padding(.bottom, OMSpacing.s1)
            ForEach(MainSection.settingsSections) { section in
                SidebarRow(section: section, selected: model.selection == section) {
                    model.selection = section
                }
            }
            Spacer()
        }
        .padding(.horizontal, OMSpacing.s2)
        .frame(width: 210)
        .background(Color.om.paper2)
    }

    @ViewBuilder
    private var detail: some View {
        Group {
            switch model.selection {
            case .history:
                if let store {
                    HistoryPane(store: store, onRetry: onRetry)
                } else {
                    Text("History unavailable")
                        .font(Font.om.sectionTitle)
                        .foregroundStyle(Color.om.ink2)
                }
            case .dictionary:
                DictionaryView()
            case .general:
                GeneralPane()
            case .dictation:
                DictationPane(speechModels: speechModels)
            case .meetings:
                MeetingsPane()
            case .aiProviders:
                AIProvidersPane()
            case .privacy:
                PrivacyPane(onDeleteAllHistory: onDeleteAllHistory)
            case .advanced:
                AdvancedPane()
            case .about:
                AboutPane()
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .font(Font.om.body)
        .tint(Color.om.ring)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.om.paper)
    }
}

private struct SidebarRow: View {
    let section: MainSection
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: OMSpacing.s2) {
                Image(systemName: section.icon)
                    .font(Font.om.symbol(11, weight: .semibold))
                    .foregroundStyle(Color.om.paper)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: OMRadius.sm).fill(section.tileColor))
                Text(section.title)
                    .font(Font.om.body)
                    .foregroundStyle(selected ? Color.om.paper : Color.om.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, OMSpacing.s2)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: OMRadius.sm)
                    .fill(selected ? Color.om.ink
                          : hovering ? Color.om.ring.opacity(0.06)
                          : .clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - General

struct GeneralPane: View {
    private let settings = SettingsStore()

    @State private var hotkey = SettingsStore().hotkeyKey
    @State private var doubleTapLock = SettingsStore().doubleTapLockEnabled
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var diagnostics = SettingsStore().diagnosticsLogEnabled
    @State private var collectingLog = false
    @State private var logFailed = false

    var body: some View {
        Form {
            Section {
                Picker("Dictation key", selection: $hotkey) {
                    ForEach(HotkeyKey.allCases, id: \.self) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                .onChange(of: hotkey) { _, newKey in
                    settings.setHotkeyKey(newKey)
                }
                Toggle("Double-tap to lock hands-free", isOn: $doubleTapLock)
                    .onChange(of: doubleTapLock) { _, enabled in
                        settings.setDoubleTapLock(enabled)
                    }
            } footer: {
                Text("Hold to talk. Tap Space while holding to go hands-free. Esc cancels.")
            }

            Section {
                Toggle("Start Oatmeal at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        // The failure-path revert below re-enters onChange with the
                        // inverted value — this guard stops the bounce from calling
                        // into SMAppService a second time.
                        guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            Log.ui.error("launch-at-login toggle failed: \(error)")
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }

            Section {
                Toggle("Diagnostics log", isOn: $diagnostics)
                    .disabled(collectingLog)
                    .onChange(of: diagnostics) { _, on in
                        settings.setDiagnosticsLogEnabled(on)
                        DiagnosticsLog.settingChanged(to: on)
                    }
                HStack(spacing: OMSpacing.s2) {
                    Button("Reveal Log", action: revealLog)
                        .disabled(!diagnostics || collectingLog)
                    if collectingLog {
                        ProgressView().controlSize(.small)
                        Text("Collecting…").foregroundStyle(Color.om.ink2)
                    } else if logFailed {
                        Text("Couldn't write the log file.").foregroundStyle(Color.om.ember)
                    }
                }
            } footer: {
                Text("Off by default. Reveal Log writes this session's Oatmeal log to a file you can attach to a bug report, then shows it in Finder. It never holds audio or transcript text.")
            }
        }
        // Login-item state lives in macOS, not in our defaults, so it can change
        // with the app running — System Settings › General › Login Items turns it
        // off without telling us. A stale ON toggle is worse than cosmetic here:
        // the onChange guard above compares against the REAL status, so tapping
        // the stale toggle decides nothing changed and silently does nothing.
        // Re-reading on appear also covers reopening the window.
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            hotkey = settings.hotkeyKey
            doubleTapLock = settings.doubleTapLockEnabled
        }
        // The other panes guard the same way; these two can move under us from
        // the DEBUG oatmeal://set driver.
        .onReceive(NotificationCenter.default.publisher(for: .gtSettingDidChange).receive(on: RunLoop.main)) { note in
            switch note.object as? String {
            case "hotkeyKey": hotkey = settings.hotkeyKey
            case "doubleTapLock": doubleTapLock = settings.doubleTapLockEnabled
            default: break
            }
        }
    }
}

extension GeneralPane {
    /// Reading the log store makes logd scan for several seconds, so it runs off the main actor.
    /// Nothing is saved or shown if the log was turned off meanwhile.
    private func revealLog() {
        collectingLog = true
        logFailed = false
        Task {
            let saved = await Task.detached { try DiagnosticsLog.save(isEnabled: { SettingsStore().diagnosticsLogEnabled }) }.result
            collectingLog = false
            switch saved {
            case .success(let file?): NSWorkspace.shared.activateFileViewerSelecting([file])
            case .success(nil): break
            case .failure: logFailed = true
            }
        }
    }
}

// MARK: - Dictation

struct DictationPane: View {
    private let settings = SettingsStore()
    @ObservedObject var speechModels: SpeechModelInstaller
    @State private var language = SettingsStore().dictationLanguage
    @State private var secondKey = SettingsStore().secondHotkeyKey
    @State private var hotkey = SettingsStore().hotkeyKey
    @State private var sounds = SettingsStore().soundsEnabled
    @State private var smartTranscription = SettingsStore().smartTranscriptionEnabled
    @State private var cleanupPass = SettingsStore().smartCleanupPassEnabled
    @State private var showIdleDot = SettingsStore().showIdleIndicator
    @State private var noiseHandling = SettingsStore().experimentalNoiseHandling
    @State private var provider = SettingsStore().transcriptionProvider
    @State private var engine = SettingsStore().dictationEngine
    @State private var parakeetOnDisk = ParakeetEngine.modelOnDisk
    @State private var inputChoice = SettingsStore().inputChoice
    @State private var inputs = AudioInputDevices.list()

    /// Both rewriting toggles are cloud-only. On-device has no second model, so
    /// they are disabled rather than left on and silently inert.
    private var isLocal: Bool { provider == .local }

    /// The languages the keys dictate in, primary first.
    private var languages: [DictationLanguage] {
        secondKey == nil ? [language] : [language, language.other]
    }

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(DictationLanguage.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .onChange(of: language) { _, new in settings.setDictationLanguage(new) }
                Picker("Second dictation key", selection: $secondKey) {
                    Text("Off").tag(HotkeyKey?.none)
                    ForEach(HotkeyKey.allCases.filter { $0 != hotkey }, id: \.self) { key in
                        Text(key.displayName).tag(HotkeyKey?.some(key))
                    }
                }
                .onChange(of: secondKey) { _, new in settings.setSecondHotkeyKey(new) }
                if isLocal {
                    ForEach(languages, id: \.self) { language in
                        modelStatus(language)
                    }
                }
            } header: {
                Text("Language")
            } footer: {
                Text(secondKey.map { "Hold \(hotkey.displayName) for \(language.displayName), \($0.displayName) for \(language.other.displayName)." }
                     ?? "Hold \(hotkey.displayName) to dictate in \(language.displayName). A second key can dictate in the other language.")
            }

            Section {
                Picker("Engine", selection: Binding(get: { engine }, set: { settings.setDictationEngine($0) })) {
                    ForEach(DictationEngineChoice.offered(
                        current: engine, appleAvailable: AppleSpeechEngine.isAvailable, parakeetOnDisk: parakeetOnDisk
                    ), id: \.self) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                Picker("Microphone", selection: Binding(get: { inputUID }, set: { settings.setInputChoice(choice(forUID: $0)) })) {
                    Text("System default").tag("")
                    ForEach(inputs) { device in
                        Text(device.name).tag(device.uid)
                    }
                    if case .device(let uid, let name) = inputChoice, !inputs.contains(where: { $0.uid == uid }) {
                        Text("\(name) (not connected)").tag(uid)
                    }
                }
                if case .missing(let note) = InputRouting.route(inputChoice, devices: inputs, defaultID: AudioInputDevices.currentDefaultID()) {
                    Text(note).foregroundStyle(Color.om.ember)
                }
            } footer: {
                Text("\(engineNote) Picking a microphone switches your Mac's input for every app. Oatmeal switches back to it at launch and when devices change, and never restores your previous input. System default leaves your Mac's input alone.")
            }

            Section {
                Toggle("Sounds", isOn: $sounds)
                    .onChange(of: sounds) { _, enabled in settings.setSoundsEnabled(enabled) }
                Toggle("Show resting indicator", isOn: $showIdleDot)
                    .onChange(of: showIdleDot) { _, show in settings.setShowIdleIndicator(show) }
            } footer: {
                Text("The resting dot grows into a Dictate button on hover; click it for hands-free. Off = the pill appears only while dictating.")
            }

            Section {
                Toggle("Smart transcription", isOn: $smartTranscription)
                    .disabled(isLocal)
                    .onChange(of: smartTranscription) { _, enabled in
                        settings.setSmartTranscription(enabled)
                    }
            } footer: {
                Text(isLocal
                     ? "On-device transcription is always word for word. Pick the cloud engine above to use this."
                     : "Removes filler words and applies self-corrections (\"at 2 — actually 3\") as it transcribes. Off = word for word — unless tone matching below is on, which rewrites either way.")
            }

            Section {
                Toggle("Match tone to the app you're in", isOn: $cleanupPass)
                    .disabled(isLocal)
                    .onChange(of: cleanupPass) { _, enabled in
                        guard enabled != settings.smartCleanupPassEnabled else { return }
                        settings.setSmartCleanupPass(enabled)
                    }
                Toggle("Better hearing in loud rooms", isOn: $noiseHandling)
                    .onChange(of: noiseHandling) { _, enabled in
                        settings.setExperimentalNoiseHandling(enabled)
                    }
            } header: {
                Text("Experimental")
            } footer: {
                Text("Tone runs a second model over the transcript so email reads like email and chat like chat — it adds about half a second and sends the transcript text once more. Loud rooms judges your voice against the actual room noise instead of a fixed level. Both off by default.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gtSettingDidChange).receive(on: RunLoop.main)) { note in
            // Changing the primary key can switch the second key off (they may not match).
            if ["hotkeyKey", "secondHotkeyKey", "dictationLanguage"].contains(note.object as? String) {
                hotkey = settings.hotkeyKey
                secondKey = settings.secondHotkeyKey
                language = settings.dictationLanguage
            }
            if note.object as? String == "smartTranscription" {
                smartTranscription = settings.smartTranscriptionEnabled
            }
            if ["transcriptionProvider", "onDeviceEngine"].contains(note.object as? String) {
                provider = settings.transcriptionProvider
                engine = settings.dictationEngine
            }
            if note.object as? String == "inputChoice" {
                inputChoice = settings.inputChoice
            }
            // Auto-degrade flips this one off after three gate trips, so a stale
            // ON toggle would make the user's next tap a silent no-op.
            if note.object as? String == "smartCleanupPass" {
                cleanupPass = settings.smartCleanupPassEnabled
            }
            // oatmeal://set drives this headlessly in DEBUG — the pane must not show
            // a stale toggle after the flag moved underneath it.
            if note.object as? String == "experimentalNoiseHandling" {
                noiseHandling = settings.experimentalNoiseHandling
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .inputDevicesChanged)) { _ in inputs = AudioInputDevices.list() }
        .onReceive(NotificationCenter.default.publisher(for: .defaultInputChanged)) { _ in inputs = AudioInputDevices.list() }
        .onAppear {
            parakeetOnDisk = ParakeetEngine.modelOnDisk
            inputs = AudioInputDevices.list()
        }
    }
}

extension DictationPane {
    private var engineNote: String {
        switch engine {
        case .apple: "Apple's speech model transcribes on this Mac."
        case .parakeet where parakeetOnDisk: "Parakeet transcribes on this Mac."
        case .parakeet: "Parakeet's model isn't on this Mac, so Apple's model transcribes."
        case .cloud: "\(TranscriptionProviderID.gemini.note), with your key."
        }
    }

    /// Picker tags are device uids; "" is the system default.
    private var inputUID: String {
        if case .device(let uid, _) = inputChoice { uid } else { "" }
    }

    private func choice(forUID uid: String) -> InputChoice {
        if uid.isEmpty { return .systemDefault }
        let name = inputs.first { $0.uid == uid }?.name
        if case .device(uid, let stored) = inputChoice { return .device(uid: uid, name: name ?? stored) }
        return .device(uid: uid, name: name ?? uid)
    }

    /// PRD 01 R13: the download runs in the background; this row shows it.
    @ViewBuilder
    private func modelStatus(_ language: DictationLanguage) -> some View {
        switch speechModels.states[language.rawValue] {
        case .installing(let fraction)?:
            ProgressView(value: fraction) {
                Text("Downloading the \(language.displayName) speech model")
            }
        case .failed?:
            HStack {
                Text("The \(language.displayName) speech model didn't download")
                Spacer()
                Button("Try Again") { speechModels.install(language.locale) }
            }
        case nil:
            EmptyView()
        }
    }
}

// MARK: - Privacy & Storage

struct PrivacyPane: View {
    let onDeleteAllHistory: () -> Void
    private let settings = SettingsStore()
    @State private var retentionDays = SettingsStore().audioRetentionDays
    @State private var confirmingDelete = false

    var body: some View {
        Form {
            Section {
                Picker("Keep audio recordings", selection: $retentionDays) {
                    Text("Never (disables Retry)").tag(-1)
                    Text("24 hours").tag(1)
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("Forever").tag(0)
                }
                .onChange(of: retentionDays) { _, days in
                    settings.setAudioRetentionDays(days)
                    // Off the main thread — the purge walks every recording folder
                    // and would hitch the pane with a large history (the 6h timer
                    // path already detaches).
                    Task.detached(priority: .utility) {
                        RetentionPolicy(audioRetentionDays: days).purgeExpiredAudio()
                    }
                }
            } footer: {
                Text("Transcripts stay in History until you delete them.")
            }

            Section {
                LabeledContent("Dictation audio") { Text("Stays on this Mac, unless you pick the cloud engine: then it goes to the Gemini API with your key") }
                LabeledContent("Meeting audio") { Text("Never leaves this Mac") }
                LabeledContent("Meeting notes") { Text("To the AI provider you pick. \(AIProvidersPane.sentItems)") }
                LabeledContent("Dictation text") { Text("Only with the cloud engine's tone matching") }
                LabeledContent("Dictionary terms") { Text("Sent with the audio, only with the cloud engine") }
                LabeledContent("Everything else") { Text("Never leaves this Mac") }
            } header: {
                Text("What leaves your Mac")
            } footer: {
                Text("No middleman server, no account, no analytics, no screenshots, no keystroke logging.")
            }

            Section {
                Button("Delete All History…", role: .destructive) {
                    confirmingDelete = true
                }
                .confirmationDialog(
                    "Delete all dictation history? Audio and transcripts will be removed from this Mac.",
                    isPresented: $confirmingDelete
                ) {
                    Button("Delete Everything", role: .destructive) { onDeleteAllHistory() }
                }
            } footer: {
                Text("Deletes every dictation, with its audio and transcript. Meetings are kept: delete one from the menu on its note.")
            }
        }
    }
}

// MARK: - Advanced

struct AdvancedPane: View {
    private let settings = SettingsStore()
    /// Placeholders derive from the REAL defaults — a hardcoded string went
    /// stale the day the preview model was retired (dogfood).
    private static let defaultConfig = GeminiConfig()
    @State private var apiKey = ""
    @State private var keyStatus: KeyStatus = KeychainStore.loadAPIKey() == nil ? .missing : .stored
    @State private var endpoint = SettingsStore().endpointOverride ?? ""
    @State private var transcribeModel = SettingsStore().transcribeModelOverride ?? ""
    @State private var cleanupModel = SettingsStore().cleanupModelOverride ?? ""

    enum KeyStatus { case missing, stored, validating, valid, invalid, saveFailed, savedOffline }

    private var hasStoredKey: Bool { keyStatus == .stored || keyStatus == .valid || keyStatus == .savedOffline }

    private var endpointLooksBroken: Bool {
        // Same predicate the effective config uses — the warning and reality
        // can never drift apart (SettingsStore.usableEndpointURL).
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && SettingsStore.usableEndpointURL(trimmed) == nil
    }
    @State private var legacyEndpoint = SettingsStore().usesLegacyTranscribeEndpoint

    var body: some View {
        Form {
            Section {
                HStack {
                    SecureField("API key", text: $apiKey,
                                prompt: Text(hasStoredKey ? "••••••••  (stored in Keychain)" : "Paste your key"))
                        .font(Font.om.meta)
                    keyStatusBadge
                }
                if keyStatus == .invalid, KeychainStore.loadAPIKey() != nil {
                    Text("That key didn't work — your saved key is unchanged.")
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ember)
                }
                if keyStatus == .saveFailed {
                    Text("The key validated but couldn't be saved to your Keychain — try again.")
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ember)
                }
                if keyStatus == .savedOffline {
                    Text("You look offline — key saved; it'll be checked on your first dictation.")
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ink2)
                }
                HStack {
                    Button("Save & Validate") { saveAndValidate() }
                        .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    if hasStoredKey {
                        Button("Remove Key…", role: .destructive) { removeKey() }
                    }
                    Spacer()
                    Link("Get a key in Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        .font(Font.om.caption)
                }
            } header: {
                Text("Gemini API key")
            } footer: {
                Text("Stored in your Mac's Keychain. Sent only to Google, or to the endpoint you set below.")
            }

            Section {
                TextField("Endpoint", text: $endpoint,
                          prompt: Text(Self.defaultConfig.endpoint.absoluteString))
                    .font(Font.om.meta)
                    .onChange(of: endpoint) { _, value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        settings.setEndpointOverride(trimmed.isEmpty ? nil : trimmed)
                    }
                if endpointLooksBroken {
                    Text("Not a valid http(s) URL — the default endpoint is being used.")
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ember)
                }
                TextField("Transcription model", text: $transcribeModel,
                          prompt: Text(Self.defaultConfig.transcribeModel))
                    .font(Font.om.meta)
                    .onChange(of: transcribeModel) { _, value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        settings.setTranscribeModelOverride(trimmed.isEmpty ? nil : trimmed)
                    }
                TextField("Formatting model", text: $cleanupModel,
                          prompt: Text(Self.defaultConfig.cleanupModel))
                    .font(Font.om.meta)
                    .onChange(of: cleanupModel) { _, value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        settings.setCleanupModelOverride(trimmed.isEmpty ? nil : trimmed)
                    }
            } header: {
                Text("Model overrides")
            } footer: {
                Text("Preview models get renamed — override here if a model 404s. Leave blank for defaults — every edit saves as you type.")
            }

            Section {
                Toggle("Use the previous transcription endpoint", isOn: $legacyEndpoint)
                    .onChange(of: legacyEndpoint) { _, enabled in
                        settings.setLegacyTranscribeEndpoint(enabled)
                    }
            } footer: {
                Text("Oatmeal transcribes through Gemini's newer interactions endpoint, which is what makes Smart transcription possible. If it starts misbehaving, this switches back to the older one — transcription still works, but it will be word-for-word and Smart transcription will have no effect.")
            }
        }
        // Key saved elsewhere (onboarding, dev-file migration) while this pane is
        // open: refresh the badge — but never clobber in-flight feedback.
        .onReceive(NotificationCenter.default.publisher(for: .gtSettingDidChange).receive(on: RunLoop.main)) { note in
            if note.object as? String == "apiKey", keyStatus == .missing || keyStatus == .stored {
                keyStatus = KeychainStore.loadAPIKey() == nil ? .missing : .stored
            }
        }
    }

    @ViewBuilder
    private var keyStatusBadge: some View {
        switch keyStatus {
        case .missing:
            Image(systemName: "key.slash").foregroundStyle(Color.om.ink2)
        case .stored, .savedOffline:
            Image(systemName: "checkmark.circle").foregroundStyle(Color.om.ink2)
        case .validating:
            ProgressView().controlSize(.small)
        case .valid:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.om.sage2)
        case .invalid, .saveFailed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.om.ember)
        }
    }

    private func saveAndValidate() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        keyStatus = .validating
        Task {
            let client = GeminiClient(apiKey: { key })
            let check = await client.validateKey(endpoint: settings.geminiConfig.endpoint)
            // Same rule as onboarding: a key the server REJECTED never gets
            // saved, but a check we simply could not perform must not wall the
            // user out. The distinction now comes from the response itself
            // instead of a reachability probe that false-negatives.
            switch check {
            case .valid, .unreachable:
                if KeychainStore.saveAPIKey(key) {
                    apiKey = ""
                    keyStatus = check == .valid ? .valid : .savedOffline
                } else {
                    // A green check over a lost key is the worst possible lie.
                    keyStatus = .saveFailed
                }
            case .rejected:
                keyStatus = .invalid
            }
        }
    }

    private func removeKey() {
        KeychainStore.deleteAPIKey(notify: true)
        apiKey = ""
        keyStatus = .missing
    }
}

// MARK: - Meetings

/// PRD 04 R10's detection switches, plus calendar access and audio retention (PRD 05 Settings).
struct MeetingsPane: View {
    private let settings = SettingsStore()
    @State private var detection = SettingsStore().detectionSettings
    @State private var keepMeetingAudio = SettingsStore().keepMeetingAudio
    @State private var calendarAllowed = CalendarService.hasFullAccess
    @State private var calendarUndecided = CalendarService.accessUndecided

    var body: some View {
        Form {
            Section {
                Toggle("Offer to start when another app uses the microphone", isOn: $detection.enabled)
                ForEach(KnownApp.allCases, id: \.self) { app in
                    Toggle(app.settingsName, isOn: Binding(
                        get: { detection.detects(app) },
                        set: { detection.setDetects(app, $0) }
                    ))
                    .disabled(!detection.enabled)
                }
            } header: {
                Text("Detection")
            } footer: {
                Text("Oatmeal only offers: nothing records until you click Start. Turning detection off also stops calendar offers.")
            }

            Section {
                Toggle("Offer to start before calendar events with 2+ attendees", isOn: $detection.calendar)
                    .disabled(!detection.enabled)
                Picker("Offer", selection: $detection.leadTimeSec) {
                    Text("At the start time").tag(DetectionSettings.LeadTime.zero)
                    Text("1 minute before").tag(DetectionSettings.LeadTime.oneMinute)
                    Text("2 minutes before").tag(DetectionSettings.LeadTime.twoMinutes)
                    Text("5 minutes before").tag(DetectionSettings.LeadTime.fiveMinutes)
                }
                .disabled(!detection.enabled || !detection.calendar)
                LabeledContent("Calendar access") {
                    if calendarAllowed {
                        Text("Allowed")
                    } else if calendarUndecided {
                        Button("Allow…") { NotificationCenter.default.post(name: .requestCalendarAccess, object: nil) }
                    } else {
                        Text("Off. Turn it on in System Settings › Privacy & Security › Calendars.")
                    }
                }
            } header: {
                Text("Calendar")
            } footer: {
                Text("With access, a call that starts near an event takes its title.")
            }

            Section {
                Toggle("Keep meeting audio", isOn: $keepMeetingAudio)
            } footer: {
                Text("Off: a meeting's audio is deleted once the meeting is done. A failed meeting keeps it for Retry.")
            }
        }
        .onChange(of: detection) { _, new in settings.setDetectionSettings(new) }
        .onChange(of: keepMeetingAudio) { _, keep in settings.setKeepMeetingAudio(keep) }
        .onAppear {
            detection = settings.detectionSettings
            keepMeetingAudio = settings.keepMeetingAudio
            calendarAllowed = CalendarService.hasFullAccess
            calendarUndecided = CalendarService.accessUndecided
        }
        .onReceive(NotificationCenter.default.publisher(for: .calendarAccessChanged)) { _ in
            calendarAllowed = CalendarService.hasFullAccess
            calendarUndecided = CalendarService.accessUndecided
        }
    }
}

private extension KnownApp {
    var settingsName: String {
        switch self {
        case .zoom: "Zoom"
        case .teams: "Microsoft Teams"
        case .slack: "Slack"
        case .facetime: "FaceTime"
        case .whatsapp: "WhatsApp"
        case .webex: "Webex"
        case .discord: "Discord"
        case .browsers: "Web browsers"
        }
    }
}

// MARK: - About

/// The colophon (PRD 05 R8): what this is, its license, and where its code came from.
struct AboutPane: View {
    /// Read from the bundle directly: NSApp.applicationIconImage is set at
    /// launch but the standard About panel ignores it for an LSUIElement app,
    /// which is exactly why this pane exists.
    static let appIcon: NSImage? = Bundle.main
        .url(forResource: "Oatmeal", withExtension: "icns")
        .flatMap(NSImage.init(contentsOf:))
    private static let notices = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return "Version \(short) (\(Bundle.main.buildNumber))"
    }

    var body: some View {
        VStack(spacing: OMSpacing.s4) {
            Spacer()
            if let icon = AboutPane.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
            }
            VStack(spacing: OMSpacing.s1) {
                Text("Oatmeal")
                    .font(Font.om.title)
                    .foregroundStyle(Color.om.ink)
                Text(version)
                    .font(Font.om.meta)
                    .foregroundStyle(Color.om.ink2)
            }
            VStack(spacing: OMSpacing.s1) {
                Text("Open source under the Apache License 2.0.")
            }
            .font(Font.om.body)
            .foregroundStyle(Color.om.ink2)
            if let notices = AboutPane.notices {
                OMButton("Third-party notices", variant: .secondary) { NSWorkspace.shared.open(notices) }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
