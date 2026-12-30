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

/// A process whose Core Audio input is running.
public struct MicHolder: Codable, Equatable, Sendable {
    public var pid: Int32
    public var bundleID: String?
}

/// What the OS reports, as `SignalMonitor` last saw it.
public struct DetectionSignals: Codable, Equatable, Sendable {
    public var micHolders: [MicHolder] = []
    /// Device-level fallback on the default input. Recorded for traces; `decide` does not read it.
    public var inputRunningSomewhere = false
    public var inputTransport: String?
    /// Bundle ids of regular (Dock) apps. An unknown mic holder must be one of them to link to an event.
    public var running: [String] = []
    public var frontmost: String?
    public var events: [CalendarEventSnapshot] = []
}

public enum SessionState: String, Codable, Sendable {
    case idle, recording
}

/// One row of the PRD 04 known-app table; each row is one Settings toggle.
public enum KnownApp: String, Codable, CaseIterable, Sendable {
    case zoom, teams, slack, facetime, whatsapp, webex, discord, browsers

    public var bundleIDs: [String] {
        switch self {
        case .zoom: ["us.zoom.xos"]
        case .teams: ["com.microsoft.teams2", "com.microsoft.teams"]
        // Helper ids were observed as Core Audio clients whose parent PID is the app itself.
        case .slack: ["com.tinyspeck.slackmacgap", "com.tinyspeck.slackmacgap.helper"]
        case .facetime: ["com.apple.FaceTime"]
        case .whatsapp: ["net.whatsapp.WhatsApp"]
        case .webex: ["Cisco-Systems.Spark"]
        case .discord: ["com.hnc.Discord"]
        case .browsers: [
            "com.apple.Safari", "com.google.Chrome", "com.google.Chrome.canary", "company.thebrowser.Browser",
            "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware.Opera",
            "com.google.Chrome.helper", "company.thebrowser.browser.helper",
        ]
        }
    }

    public var promptKind: PromptKind {
        switch self {
        case .slack: .huddle
        case .facetime, .whatsapp, .discord: .call
        case .zoom, .teams, .webex, .browsers: .meeting
        }
    }

    /// Exact match only. A helper id joins a row once its owner app is proven; WebKit's shared GPU process never does.
    public init?(bundleID: String?) {
        guard let app = Self.allCases.first(where: { $0.bundleIDs.contains(bundleID ?? "") }) else { return nil }
        self = app
    }
}

public struct DetectionSettings: Codable, Equatable, Sendable {
    public enum LeadTime: Int, Codable, CaseIterable, Sendable {
        case zero = 0, oneMinute = 60, twoMinutes = 120, fiveMinutes = 300
    }

    public var enabled = true
    public var calendar = true
    public var leadTimeSec = LeadTime.oneMinute
    public var disabledApps: [KnownApp] = []

    public init() {}

    /// Settings › Meetings' switch for `app`, which detection reads too.
    public func detects(_ app: KnownApp) -> Bool {
        !disabledApps.contains(app)
    }

    public mutating func setDetects(_ app: KnownApp, _ on: Bool) {
        disabledApps.removeAll { $0 == app }
        if !on { disabledApps.append(app) }
    }
}

public struct DetectionSnapshot: Equatable, Sendable {
    public var t: Date
    public var ownPID: Int32
    public var signals: DetectionSignals
    public var session: SessionState
    public var settings: DetectionSettings

    public init(t: Date, ownPID: Int32, signals: DetectionSignals, session: SessionState, settings: DetectionSettings) {
        self.t = t
        self.ownPID = ownPID
        self.signals = signals
        self.session = session
        self.settings = settings
    }
}

public enum DetectionAction: String, Codable, Sendable {
    case start, dismiss, snooze
}

/// One line of a PRD 04 R2 trace: a snapshot, or a user action on the prompt or menu.
public enum TraceLine: Equatable, Sendable {
    case snapshot(DetectionSnapshot)
    case action(Date, DetectionAction)

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            return try (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? Date.ISO8601FormatStyle().parse(text)
        }
        return decoder
    }

    /// Parses a whole JSON Lines trace; blank lines are skipped.
    public static func parse(_ jsonl: String) throws -> [TraceLine] {
        let decoder = decoder()
        return try jsonl.split(whereSeparator: \.isNewline).map { try decoder.decode(TraceLine.self, from: Data($0.utf8)) }
    }
}

extension TraceLine: Codable {
    private enum Keys: String, CodingKey { case t, type, ownPID, session, settings, action }
    private enum SessionKeys: String, CodingKey { case state }

    public init(from decoder: Decoder) throws {
        let line = try decoder.container(keyedBy: Keys.self)
        let t = try line.decode(Date.self, forKey: .t)
        switch try line.decode(String.self, forKey: .type) {
        case "snapshot":
            self = .snapshot(DetectionSnapshot(
                t: t,
                ownPID: try line.decode(Int32.self, forKey: .ownPID),
                signals: try DetectionSignals(from: decoder),
                session: try line.nestedContainer(keyedBy: SessionKeys.self, forKey: .session)
                    .decode(SessionState.self, forKey: .state),
                settings: try line.decode(DetectionSettings.self, forKey: .settings)
            ))
        case "action":
            self = .action(t, try line.decode(DetectionAction.self, forKey: .action))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: line, debugDescription: "unknown line type \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var line = encoder.container(keyedBy: Keys.self)
        switch self {
        case .snapshot(let snapshot):
            try line.encode(snapshot.t, forKey: .t)
            try line.encode("snapshot", forKey: .type)
            try line.encode(snapshot.ownPID, forKey: .ownPID)
            try snapshot.signals.encode(to: encoder)
            var session = line.nestedContainer(keyedBy: SessionKeys.self, forKey: .session)
            try session.encode(snapshot.session, forKey: .state)
            try line.encode(snapshot.settings, forKey: .settings)
        case .action(let t, let action):
            try line.encode(t, forKey: .t)
            try line.encode("action", forKey: .type)
            try line.encode(action, forKey: .action)
        }
    }
}
