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

/// The notes column's line for the enhancement status (PRD 05 Notes column, PRD 03 R13).
public struct NotesStatusLine: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        /// A spinner leads the line.
        case writing
        case plain
        /// Shown in `ember`.
        case failure
    }

    public enum Action: Equatable, Sendable {
        case retry, openSettings

        public var title: String {
            switch self {
            case .retry: "Retry"
            case .openSettings: "Open Settings"
            }
        }
    }

    public var text: String
    public var style: Style
    public var action: Action?
}

extension NotesStatusLine {
    /// Nil when idle: no enhancement is running, and the last one, if any, succeeded.
    public init?(status: MeetingNotes.Status) {
        switch status {
        case .idle:
            return nil
        case .enhancing:
            self.init(text: "Writing notes…", style: .writing, action: nil)
        case let .failed(reason):
            self.init(
                text: "Couldn't write notes: \(reason.trimmingCharacters(in: CharacterSet(charactersIn: "."))). Your notes and transcript are saved.",
                style: .failure, action: .retry)
        case .noProvider:
            self.init(text: "Enhanced notes need an AI provider.", style: .plain, action: .openSettings)
        case .nothingToEnhance:
            self.init(text: "Nothing was said or typed, so there is nothing to enhance.", style: .plain, action: nil)
        }
    }
}

extension MeetingNotes {
    /// What Enhance notes, and Retry, do when clicked.
    public enum EnhanceAction: Equatable, Sendable {
        case disabled
        /// Ask first, because Re-enhance would replace edits or review choices.
        case confirm
        case run
    }

    /// The Re-enhance confirmation's copy.
    public enum ReenhanceConfirmation {
        public static let title = "Re-enhance replaces your edits and review choices."
        public static let message =
            "Edited, accepted and dismissed items give way to new ones that need review. Your typed notes stay as they are."
        public static let button = "Re-enhance"
    }

    /// `live`: the meeting is recording or finishing, and enhancement runs only after it stops (PRD 03 R2).
    public func enhanceAction(live: Bool) -> EnhanceAction {
        if live { return .disabled }
        if case .enhancing = status { return .disabled }
        return hasReviewWork ? .confirm : .run
    }
}

/// What the workspace's transcript column shows (PRD 05 Transcript column).
public enum TranscriptColumnState: Equatable, Sendable {
    case empty(title: String, detail: String)
    /// The lines, then `tail` under them while the meeting is live.
    case lines(tail: String?)

    /// The empty copy wins while a live meeting has no lines yet (owner decision 43).
    public init(hasLines: Bool, live: Bool) {
        guard hasLines else {
            self = .empty(title: "No transcript yet.", detail: "Once audio is captured, Oatmeal transcribes locally and lines appear here.")
            return
        }
        self = .lines(tail: live ? "transcribing locally…" : nil)
    }
}
