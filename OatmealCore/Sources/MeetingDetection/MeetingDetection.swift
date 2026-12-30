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

import Foundation

public enum PromptKind: String, Codable, Sendable {
    case meeting, huddle, call, upcoming
}

public struct DetectionPrompt: Codable, Equatable, Sendable {
    public var kind: PromptKind
    public var title: String
    public var linkedEvent: CalendarEventSnapshot?
    /// Bundle id of the app holding the mic; nil for a calendar-only prompt.
    public var app: String?
}

/// There is no start case: detection can only offer a prompt (brief decision 9).
public enum DetectionDecision: Equatable, Sendable {
    case none
    /// Open the prompt, or update it in place when it is already open for the same event.
    case prompt(DetectionPrompt)
    /// The call ended: close the open prompt, or stop the recording linked to the call.
    case stop
}

/// Everything `decide` remembers between snapshots. Start from `DetectionState()`.
public struct DetectionState: Equatable, Sendable {
    /// When each holder app took the mic; nil is a holder Core Audio could not name.
    var heldSince: [String?: Date] = [:]
    /// At most one call is tracked; other holders wait until it ends.
    var call: Call?
    var prompt: PromptOwner?
    /// nil when no meeting is recording.
    var recording: RecordingLink?
    /// Events that already had a calendar prompt or a linked call, so rule 8 fires once per event.
    var usedEvents: Set<String> = []
    var dismissedEvents: Set<String> = []
    var snoozedUntil: Date?

    public init() {}

    struct Call: Equatable, Sendable {
        let app: String?
        let start: Date
        let event: CalendarEventSnapshot?
        var releasedAt: Date?
    }

    enum PromptOwner: Equatable, Sendable {
        case call
        case event(CalendarEventSnapshot)
    }

    enum RecordingLink: Equatable, Sendable {
        case waiting, linked, done
    }
}

/// PRD 04 decision function. Pure: time comes from the snapshot, so traces replay exactly.
/// The caller feeds it every signal change and at least once a second, which is what the time rules assume.
public enum MeetingDetection {
    static let holdToStart: TimeInterval = 3
    static let callEndGap: TimeInterval = 10
    static let linkWindow: TimeInterval = 15 * 60
    static let snoozeLength: TimeInterval = 60 * 60
    static let untitled = "Untitled meeting"

    public static func decide(_ state: DetectionState, _ snapshot: DetectionSnapshot) -> (DetectionState, DetectionDecision) {
        guard snapshot.settings.enabled else { return (DetectionState(), .none) }
        var state = state
        let t = snapshot.t
        let lead = TimeInterval(snapshot.settings.leadTimeSec.rawValue)
        let events = snapshot.settings.calendar ? snapshot.signals.events.filter(isEligible) : []
        let snoozed = state.snoozedUntil.map { t < $0 } ?? false

        let holders = holders(in: snapshot)
        state.heldSince = Dictionary(uniqueKeysWithValues: holders.map { ($0, state.heldSince[$0] ?? t) })

        // Rule 4: a recording closes the prompt and links to the active call, or to the next one.
        if snapshot.session == .recording {
            if state.recording == nil {
                state.recording = state.call == nil ? .waiting : .linked
                state.prompt = nil
            }
        } else {
            state.recording = nil
        }

        // Rule 3: a release shorter than the gap continues the call.
        if var call = state.call {
            call.releasedAt = holders.contains(call.app) ? nil : (call.releasedAt ?? t)
            state.call = call
            if let releasedAt = call.releasedAt, t.timeIntervalSince(releasedAt) >= callEndGap {
                state.call = nil
                let closes = state.prompt == .call || state.recording == .linked
                if state.prompt == .call { state.prompt = nil }
                if state.recording == .linked { state.recording = .done }
                if closes { return (state, .stop) }
            }
        }

        // Rule 8: an unanswered calendar prompt closes when the link window ends.
        if case .event(let event)? = state.prompt, t >= event.start + linkWindow {
            state.prompt = nil
            return (state, .stop)
        }

        if state.call == nil,
           let call = newCall(state.heldSince, at: t, events: events, lead: lead, running: snapshot.signals.running) {
            state.call = call
            if state.recording == .waiting { state.recording = .linked }
            if let event = call.event {
                state.usedEvents.insert(event.id)
                if case .event(let open)? = state.prompt, open.id == event.id { state.prompt = .call }
            }
            // Rules 4, 9 and 10: a call suppressed here never prompts, even after the cause ends.
            let dismissed = call.event.map { state.dismissedEvents.contains($0.id) } ?? false
            guard state.recording == nil, !snoozed, !dismissed else { return (state, .none) }
            // Rules 6 and 7: newCall only admits unknown apps that are running and have a calendar link.
            state.prompt = .call
            return (state, .prompt(DetectionPrompt(
                kind: KnownApp(bundleID: call.app)?.promptKind ?? .meeting,
                title: title(of: call.event),
                linkedEvent: call.event,
                app: call.app
            )))
        }

        // Rule 8: calendar-only prompt from the lead time until the link window ends.
        guard state.call == nil, state.recording == nil, state.prompt == nil, !snoozed,
              let event = events
                  .filter({ t >= $0.start - lead && t < $0.start + linkWindow && !state.usedEvents.contains($0.id) })
                  .min(by: { ($0.start, $0.id) < ($1.start, $1.id) })
        else { return (state, .none) }
        state.usedEvents.insert(event.id)
        state.prompt = .event(event)
        return (state, .prompt(DetectionPrompt(kind: .upcoming, title: title(of: event), linkedEvent: event, app: nil)))
    }

    public static func apply(_ action: DetectionAction, at t: Date, to state: DetectionState) -> DetectionState {
        var state = state
        switch action {
        case .start:
            // The next snapshot shows the session recording, and rule 4 links it.
            state.prompt = nil
        case .dismiss:
            // Rule 9: the call key needs nothing more, because a call prompts at most once.
            switch state.prompt {
            case .call: if let event = state.call?.event { state.dismissedEvents.insert(event.id) }
            case .event(let event): state.dismissedEvents.insert(event.id)
            case nil: break
            }
            state.prompt = nil
        case .snooze:
            state.snoozedUntil = t + snoozeLength
        }
        return state
    }

    /// Rule 1: every process holding the mic except Oatmeal and the apps disabled in Settings.
    static func holders(in snapshot: DetectionSnapshot) -> Set<String?> {
        Set(snapshot.signals.micHolders
            .filter { $0.pid != snapshot.ownPID }
            .map(\.bundleID)
            .filter { app in KnownApp(bundleID: app).map(snapshot.settings.detects) ?? true })
    }

    /// Rule 2: the longest holder of at least 3 s that is a known app, or a running app that links to an event.
    /// Requiring a running (Dock) app keeps daemons such as Siri's `com.apple.CoreSpeech` from taking an event.
    static func newCall(
        _ heldSince: [String?: Date], at t: Date, events: [CalendarEventSnapshot], lead: TimeInterval, running: [String]
    ) -> DetectionState.Call? {
        heldSince
            .filter { t.timeIntervalSince($0.value) >= holdToStart }
            .sorted { ($0.value, $0.key ?? "") < ($1.value, $1.key ?? "") }
            .lazy
            .compactMap { app, start in
                let event = link(callStart: start, events: events, lead: lead)
                let admitted = KnownApp(bundleID: app) != nil || (event != nil && running.contains(app ?? ""))
                return admitted ? DetectionState.Call(app: app, start: start, event: event) : nil
            }
            .first
    }

    /// Rule 5: the eligible event whose start is closest to the call start, ties to the earlier event.
    static func link(callStart: Date, events: [CalendarEventSnapshot], lead: TimeInterval) -> CalendarEventSnapshot? {
        events
            .filter { callStart >= $0.start - lead && callStart <= $0.start + linkWindow }
            .min { (abs($0.start.timeIntervalSince(callStart)), $0.start, $0.id) < (abs($1.start.timeIntervalSince(callStart)), $1.start, $1.id) }
    }

    /// The main window's "Coming up": today's events not yet over that a calendar prompt would offer, soonest first.
    public static func comingUp(_ events: [CalendarEventSnapshot], now: Date, calendar: Calendar) -> [CalendarEventSnapshot] {
        events.filter { isEligible($0) && $0.end > now && calendar.isDate($0.start, inSameDayAs: now) }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    static func isEligible(_ event: CalendarEventSnapshot) -> Bool {
        event.participants >= 2 && !event.declined && !event.allDay
    }

    public static func title(of event: CalendarEventSnapshot?) -> String {
        guard let title = event?.title, !title.isEmpty else { return untitled }
        return title
    }
}
