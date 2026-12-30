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

/// What the floating session controller shows for the meeting's state (PRD 05).
public struct SessionControllerContent: Equatable, Sendable {
    public enum Action: Hashable, Sendable {
        case stop, openNote, retry, openSystemSettings, retrySystemAudio

        /// One title per button, for the controller and the note workspace alike.
        public var title: String {
            switch self {
            case .stop: "Stop"
            case .openNote: "Open note"
            case .retry, .retrySystemAudio: "Retry"
            case .openSystemSettings: "Open System Settings"
            }
        }
    }

    public var eyebrow: String
    /// The finalizing line, or the failure text.
    public var message: String?
    public var banners: [String]
    public var actions: [Action]
    /// The R7 banner's buttons (PRD 02).
    public var bannerActions: [Action]

    init(eyebrow: String, message: String?, banners: [String], actions: [Action], bannerActions: [Action]) {
        self.eyebrow = eyebrow
        self.message = message
        self.banners = banners
        self.actions = actions
        self.bannerActions = bannerActions
    }

    /// Nil when nothing is recording or wrapping up, so the controller hides.
    public init?(state: MeetingState, notices: [Channel: String], storageError: String?, systemAudioFault: SystemAudioFault?) {
        banners = Self.banners(notices: notices, storageError: storageError)
        bannerActions = Self.bannerActions(state: state, systemAudioFault: systemAudioFault)
        switch state {
        case .idle, .done:
            return nil
        case .armed, .recording:
            eyebrow = "Recording"
            message = nil
            actions = [.stop, .openNote]
        case .finalizing:
            eyebrow = "Wrapping up"
            message = "Oatmeal is finishing this note locally."
            actions = [.openNote]
        case .failed(let failure):
            eyebrow = "Failed"
            message = failure.message
            // Retry re-transcribes the kept audio; a meeting that never started has none.
            if case .couldNotStart = failure {
                actions = []
            } else {
                actions = [.retry, .openNote]
            }
        }
    }

    /// The R7 notice and any storage error. The note workspace shows the same lines.
    static func banners(notices: [Channel: String], storageError: String?) -> [String] {
        [notices[.me], notices[.them], storageError].compactMap { $0 }
    }

    /// After stop the coordinator rewrites the R7 notice without its Retry, so the buttons go too.
    static func bannerActions(state: MeetingState, systemAudioFault: SystemAudioFault?) -> [Action] {
        state.isCapturing && systemAudioFault != nil ? [.openSystemSettings, .retrySystemAudio] : []
    }

    public static func elapsed(from start: Date, to end: Date) -> String {
        Duration.seconds(max(0, end.timeIntervalSince(start))).formatted(.time(pattern: .hourMinuteSecond))
    }
}

/// When the floating controller opens and closes (PRD 05). One the user closed stays closed until the next meeting.
public enum SessionControllerPresence: Equatable, Sendable {
    case open, close, keep

    /// `showing` is the meeting the visible controller was opened for, nil when it is hidden. A failed
    /// meeting's controller stays up, so the next meeting must replace it to open fresh and expanded.
    public init(state: MeetingState, showing: UUID?, meeting: UUID?, dismissed: UUID?) {
        switch state {
        case .armed, .recording:
            guard let meeting, meeting != showing, meeting != dismissed else { self = .keep; return }
            self = .open
        case .finalizing, .failed:
            self = .keep
        case .idle, .done:
            self = .close
        }
    }
}

extension MeetingFailure {
    /// Shared by the session controller and the note workspace.
    public var message: String {
        switch self {
        case .couldNotStart(let reason):
            "The meeting couldn't start. \(reason)"
        case .transcription(let reason):
            "The transcript is incomplete (\(reason)). The audio is kept, and Retry transcribes it again."
        case .interrupted:
            "Oatmeal quit during this meeting. The audio is kept, and Retry transcribes it."
        }
    }
}

/// The controller's lines and buttons as the note workspace shows them, or a past meeting's stored failure.
public struct MeetingNotice: Equatable, Sendable {
    public var lines: [String]
    public var actions: [SessionControllerContent.Action]

    /// Shown whenever the controller does not show them: the user closed it, or the meeting stopped
    /// and it hid. Nil while the controller is up, or when there is nothing to say.
    public static func forWorkspace(
        controllerClosed: Bool, state: MeetingState, notices: [Channel: String], storageError: String?,
        systemAudioFault: SystemAudioFault?
    ) -> MeetingNotice? {
        let content = SessionControllerContent(
            state: state, notices: notices, storageError: storageError, systemAudioFault: systemAudioFault)
        if content != nil, !controllerClosed { return nil }
        var failure: [String] = []
        if case .failed(let reason) = state { failure = [reason.message] }
        let lines = failure + SessionControllerContent.banners(notices: notices, storageError: storageError)
        guard !lines.isEmpty else { return nil }
        let retry = content?.actions.filter { $0 == .retry } ?? []
        return MeetingNotice(
            lines: lines, actions: SessionControllerContent.bannerActions(state: state, systemAudioFault: systemAudioFault) + retry)
    }
}

/// The clicks that start or show a meeting (PRD 02: only a click starts one).
public enum MeetingEntry: Sendable {
    /// The menu's Start Meeting and Stop Meeting item.
    case toggle
    /// New meeting, the detection prompt's Start, and a Coming-up row.
    case start
    /// The floating controller's Open note.
    case show

    public enum Route: Equatable, Sendable {
        case stop
        /// Start, then open the new meeting's workspace.
        case start
        /// Open this meeting's workspace, or the meeting list when nil.
        case show(UUID?)
    }

    /// A click starts a meeting only when the state machine allows one. Otherwise the toggle
    /// stops a recording, and every entry point shows the meeting instead of starting a second.
    public func route(state: MeetingState, current: UUID?) -> Route {
        let canStart = MeetingStateMachine.next(state, on: .start) != nil
        switch self {
        case .toggle: return state.isCapturing ? .stop : canStart ? .start : .show(current)
        case .start: return canStart ? .start : .show(current)
        case .show: return .show(current)
        }
    }
}

extension SystemAudioFault {
    /// System Settings at Screen & System Audio Recording, for the R7 notice's button.
    // ponytail: the anchor is unverified on macOS 26 (PRD 02 R7); operator step M-2 checks the pane, fallback `?Privacy_ScreenCapture`.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
}
