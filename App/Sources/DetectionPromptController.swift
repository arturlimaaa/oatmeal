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
import OatmealCore

extension Notification.Name {
    /// Settings asks detection to request Calendar access, so the grant lands on the store detection reads.
    static let requestCalendarAccess = Notification.Name("com.arturlimaaa.oatmeal.request-calendar-access")
    static let calendarAccessChanged = Notification.Name("com.arturlimaaa.oatmeal.calendar-access-changed")
}

/// Runs meeting detection (PRD 04): signals in, the pure decision, the prompt panel out.
/// Only the panel's Start button starts a meeting from here.
@MainActor
final class DetectionPromptController {
    private let meetings: MeetingController
    private let calendar = CalendarService()
    private let monitor: SignalMonitor
    private var state = DetectionState()
    private var recentFrontmost: [String] = []
    private var openPrompt: DetectionPrompt?
    private var observers: [Any] = []
    private lazy var panel = DetectionPromptPanel(
        onStart: { [weak self] in self?.startTapped(language: $0) },
        onDismiss: { [weak self] in self?.dismissTapped() })

    init(meetings: MeetingController) {
        self.meetings = meetings
        monitor = SignalMonitor(calendar: calendar)
    }

    func start() {
        monitor.start { [weak self] in self?.step() }
        // decide has no clock, so its time rules need a beat; this re-reads cached signals, not the HAL.
        // ponytail: a 1 s timer while idle; schedule the next deadline instead if R11's CPU check fails.
        observers.append(Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .requestCalendarAccess, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.calendar.requestFullAccess { _ in
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .calendarAccessChanged, object: nil) }
                }
            }
        })
    }

    /// PRD 04 rule 10: prompts stop for an hour; a call that ends still closes its prompt.
    func pauseForOneHour() {
        state = MeetingDetection.apply(.snooze, at: Date(), to: state)
    }

    private func step() {
        let signals = monitor.signals
        let recording = meetings.coordinator.state.isCapturing
        recentFrontmost = PromptPresentation.noteFrontmost(signals.frontmost, in: recentFrontmost)
        let snapshot = DetectionSnapshot(
            t: Date(), ownPID: ProcessInfo.processInfo.processIdentifier, signals: signals,
            session: recording ? .recording : .idle, settings: SettingsStore().detectionSettings)
        let (next, decision) = MeetingDetection.decide(state, snapshot)
        state = next
        if case .prompt(let prompt) = decision { openPrompt = prompt }
        let effects = PromptPresentation.effects(
            of: decision, recording: recording, running: signals.running, recentFrontmost: recentFrontmost)
        for effect in effects {
            switch effect {
            case .show(let card): panel.show(card, source: Self.name(of: card.sourceApp))
            case .close: close()
            case .stopRecording: Task { await meetings.coordinator.stop(.callEnded) }
            }
        }
    }

    /// The prompt's language becomes the last meeting's only here, so Not now leaves it as it was (owner decision 44).
    private func startTapped(language: DictationLanguage) {
        guard let prompt = openPrompt else { return }
        SettingsStore().setMeetingLanguage(language)
        state = MeetingDetection.apply(.start, at: Date(), to: state)
        close()
        let start = PromptPresentation.start(for: prompt)
        meetings.startMeeting(title: start.title, origin: start.origin, event: start.event)
    }

    private func dismissTapped() {
        state = MeetingDetection.apply(.dismiss, at: Date(), to: state)
        close()
    }

    private func close() {
        openPrompt = nil
        panel.orderOut(nil)
    }

    private static func name(of bundleID: String?) -> String {
        guard let bundleID else { return "Calendar" }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName ?? bundleID
    }
}
