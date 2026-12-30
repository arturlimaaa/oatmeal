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

/// What the prompt panel shows (PRD 05, meeting prompt window).
public struct PromptCard: Equatable, Sendable {
    public var headline: String
    public var title: String
    /// Bundle id of the app the user knows the call by; nil for a calendar prompt.
    public var sourceApp: String?
}

/// What the app does for one decision.
public enum PromptEffect: Equatable, Sendable {
    case show(PromptCard)
    case close
    /// PRD 04 rule 4 and PRD 02 R15: the call linked to the running recording ended.
    case stopRecording
}

/// What the prompt's Start click hands to `MeetingCoordinator.startMeeting(title:origin:event:)`.
public struct PromptStart: Equatable, Sendable {
    public var title: String?
    public var origin: MeetingOrigin
    /// The calendar event the decision matched, kept for the meeting's notes and search.
    public var event: CalendarEventSnapshot?
}

public enum PromptPresentation {
    /// Owner decision 20: without an event the meeting keeps its "Meeting <date> <time>" title.
    public static func start(for prompt: DetectionPrompt) -> PromptStart {
        PromptStart(
            title: prompt.linkedEvent == nil ? nil : prompt.title,
            origin: prompt.kind == .upcoming ? .calendar : .micInUse,
            event: prompt.linkedEvent)
    }

    public static func effects(
        of decision: DetectionDecision, recording: Bool, running: [String], recentFrontmost: [String]
    ) -> [PromptEffect] {
        switch decision {
        case .none:
            return []
        case .prompt(let prompt):
            return [.show(PromptCard(
                headline: headline(prompt.kind),
                title: prompt.title,
                sourceApp: prompt.app.map { owner(of: $0, running: running, recentFrontmost: recentFrontmost) }))]
        case .stop:
            // decide closes the prompt when a recording starts, so a stop while recording is the linked call's.
            return recording ? [.close, .stopRecording] : [.close]
        }
    }

    /// Most recent first. The app updates it on every snapshot.
    public static func noteFrontmost(_ frontmost: String?, in recent: [String]) -> [String] {
        guard let frontmost else { return recent }
        return [frontmost] + recent.filter { $0 != frontmost }
    }

    static func headline(_ kind: PromptKind) -> String {
        switch kind {
        case .meeting: "Meeting detected"
        case .huddle: "Huddle detected"
        case .call: "Call detected"
        case .upcoming: "Meeting starting"
        }
    }

    /// Arc and Dia share one helper id, so the running one wins, then the most recently frontmost.
    static func owner(of holder: String, running: [String], recentFrontmost: [String]) -> String {
        let candidates = helperOwners[holder] ?? [holder]
        let rank = { (app: String) in recentFrontmost.firstIndex(of: app) ?? .max }
        return candidates.filter(running.contains).min { rank($0) < rank($1) } ?? candidates[0]
    }

    /// The app each observed helper process belongs to.
    static let helperOwners: [String: [String]] = [
        "com.google.Chrome.helper": ["com.google.Chrome"],
        "com.tinyspeck.slackmacgap.helper": ["com.tinyspeck.slackmacgap"],
        "company.thebrowser.browser.helper": ["company.thebrowser.Browser", "company.thebrowser.dia"],
    ]
}
