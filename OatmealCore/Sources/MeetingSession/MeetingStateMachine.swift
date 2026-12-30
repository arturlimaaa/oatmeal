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

/// Why recording stopped (PRD 02 R15). Recorded on the meeting.
public enum StopReason: String, Codable, Sendable, CaseIterable {
    case manual
    case callEnded
    /// 15 minutes with no speech on either channel.
    case silence
    case sleep
    case quit
}

public enum MeetingFailure: Equatable, Sendable {
    /// The mic did not open or delivered no audio, or the folder could not be created.
    case couldNotStart(String)
    /// A channel's transcript could not be completed. Its audio is kept for Retry.
    case transcription(String)
    /// The app died during this meeting, and a newer interrupted meeting was recovered instead.
    case interrupted
}

public enum MeetingState: Equatable, Sendable {
    case idle
    case armed
    case recording
    case finalizing
    case done
    case failed(MeetingFailure)

    /// True while audio is being captured.
    public var isCapturing: Bool { self == .armed || self == .recording }
}

public enum MeetingEvent: Equatable, Sendable {
    case start
    case meOpened
    case startFailed(String)
    case stop(StopReason)
    /// Every channel's transcript ended. `unfinished` maps each channel whose
    /// transcript could not be completed to the reason.
    case finalized(unfinished: [Channel: String])
    case retry
    /// Launch found this meeting interrupted and it is the most recent one.
    case resumeAfterCrash
    /// Launch found this meeting interrupted behind a more recent one.
    case abandonAfterCrash
    /// The user deleted this finished meeting, so the coordinator lets go of it.
    case deleted
}

/// The meeting lifecycle in PRD 02's diagram, as a pure function.
public enum MeetingStateMachine {
    /// The next state, or nil when the event does not apply in `state`.
    public static func next(_ state: MeetingState, on event: MeetingEvent) -> MeetingState? {
        switch (state, event) {
        case (.idle, .start), (.done, .start), (.failed, .start):
            return .armed
        case (.armed, .meOpened):
            return .recording
        case (.armed, .startFailed(let reason)):
            return .failed(.couldNotStart(reason))
        // Stop while armed is not in the PRD diagram; the user can always stop.
        case (.armed, .stop), (.recording, .stop):
            return .finalizing
        case (.finalizing, .finalized(let unfinished)):
            guard !unfinished.isEmpty else { return .done }
            let reasons = unfinished.sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key == .me ? "Me" : "Them"): \($0.value)" }
            return .failed(.transcription(reasons.joined(separator: "; ")))
        case (.failed(.transcription), .retry), (.failed(.interrupted), .retry):
            return .finalizing
        case (.armed, .resumeAfterCrash), (.recording, .resumeAfterCrash), (.finalizing, .resumeAfterCrash):
            return .finalizing
        case (.armed, .abandonAfterCrash), (.recording, .abandonAfterCrash), (.finalizing, .abandonAfterCrash):
            return .failed(.interrupted)
        case (.done, .deleted), (.failed, .deleted):
            return .idle
        default:
            return nil
        }
    }
}
