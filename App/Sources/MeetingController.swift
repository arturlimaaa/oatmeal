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
import Combine
import OatmealCore

/// App glue for meetings, the counterpart of `DictationController`: menu commands, the
/// floating controller, and the wiring of the current meeting's notes and its sleep stop.
/// Meetings show in the main window's note workspace. MeetingSession never calls Notes, so
/// a meeting completes with no provider set.
@MainActor
final class MeetingController: ObservableObject {
    let coordinator: MeetingCoordinator
    @Published private(set) var notes: MeetingNotes?
    /// While the floating controller is hidden, whether the user closed it or it never opened, as after launch
    /// recovery or a past meeting's Retry, the workspace shows the controller's notice.
    @Published private(set) var controllerVisible = false
    var onStateChange: ((MeetingState) -> Void)?
    private let currentNotes: CurrentMeetingNotes
    private var stateObserver: AnyCancellable?
    private var controllerObserver: AnyCancellable?
    /// Opens a meeting's note workspace in the main window, or the meeting list for nil. The app sets it.
    var openNote: ((UUID?) -> Void)?
    private lazy var controllerPanel = SessionControllerPanel(
        coordinator: coordinator,
        onOpenNote: { [weak self] in self?.showCurrentMeeting() },
        onVisible: { [weak self] in self?.controllerVisible = $0 })

    /// `speechModels` is dictation's installer, so a meeting and a dictation never download one model twice.
    init(store: HistoryStore, speechModels: SpeechModelInstaller) {
        let coordinator = MeetingCoordinator(
            store: store,
            engine: AppleSpeechEngine(),
            // Owner decision 44: the last meeting's language, which the prompt and the floating controller switch.
            locale: { SettingsStore().meetingLanguage.locale },
            rememberLocale: { locale in
                if let language = DictationLanguage(rawValue: locale.identifier) { SettingsStore().setMeetingLanguage(language) }
            },
            speechModels: speechModels,
            microphone: { AudioCaptureEngine() },
            systemAudio: { SystemAudioCaptureEngine() },
            systemAudioProbe: {
                // Only the first meeting start after onboarding skipped its System audio step; a start is a click.
                let settings = SettingsStore()
                guard !settings.systemAudioProbed else { return nil }
                let result = try await SystemAudioProbe.run()
                settings.setSystemAudioProbed()
                return result
            })
        self.coordinator = coordinator
        currentNotes = CurrentMeetingNotes(
            store: store, meetings: coordinator.currentMeetingChanges, done: coordinator.meetingsDone,
            make: { MeetingNotes(meetingID: $0, folder: $1, store: store, makeClient: MeetingNotes.configuredClient) },
            adoptTitle: coordinator.adoptEnhancedTitle)
        currentNotes.$notes.assign(to: &$notes)
        stateObserver = coordinator.$state.sink { [weak self] state in self?.onStateChange?(state) }
        controllerObserver = coordinator.$state.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.controllerPanel.stateChanged(state) }
        coordinator.stopOnSleep(notifiedBy: NSWorkspace.shared.notificationCenter)
    }

    /// The menu's Start Meeting and Stop Meeting. Only a click starts a meeting, never detection (PRD 02 non-goals).
    func toggleMeeting() {
        follow(.toggle) { [coordinator] in try coordinator.startMeeting() }
    }

    /// New meeting, the detection prompt's Start (PRD 04) and a Coming-up row.
    func startMeeting(title: String?, origin: MeetingOrigin, event: CalendarEventSnapshot?) {
        follow(.start) { [coordinator] in try coordinator.startMeeting(title: title, origin: origin, event: event) }
    }

    /// The floating controller's Open note.
    func showCurrentMeeting() {
        follow(.show)
    }

    /// A started meeting opens in its workspace in the click's turn, before the mic and the tap open;
    /// a click that cannot start one shows the current meeting, and a start the coordinator refuses says why.
    private func follow(_ entry: MeetingEntry, start: (() throws -> UUID?)? = nil) {
        switch entry.route(state: coordinator.state, current: coordinator.meta?.id) {
        case .stop:
            Task { await coordinator.stop(.manual) }
        case .start:
            guard let start else { return }
            let meeting: UUID?
            do {
                meeting = try start()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn't start the meeting"
                alert.informativeText = error.localizedDescription
                NSApp.activate()
                alert.runModal()
                return
            }
            // Before the window asks, so the workspace and the stop path share one MeetingNotes.
            currentNotes.follow(coordinator.currentMeeting)
            openNote?(meeting)
        case .show(let meeting):
            openNote?(meeting)
        }
    }

    func recoverInterruptedMeetings() {
        Task { await coordinator.recoverInterruptedMeetings() }
    }
}
