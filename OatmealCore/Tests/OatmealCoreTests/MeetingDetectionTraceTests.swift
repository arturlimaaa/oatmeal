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

import XCTest
@testable import OatmealCore

/// One line of a `<name>.expected.jsonl` file.
struct TimedDecision: Equatable {
    let t: Date
    let decision: DetectionDecision
}

extension TimedDecision: Decodable {
    private enum Keys: String, CodingKey { case t, decision }
    private enum DecisionKeys: String, CodingKey { case prompt }

    init(from decoder: Decoder) throws {
        let line = try decoder.container(keyedBy: Keys.self)
        t = try line.decode(Date.self, forKey: .t)
        if (try? line.decode(String.self, forKey: .decision)) == "stop" {
            decision = .stop
        } else {
            decision = .prompt(try line.nestedContainer(keyedBy: DecisionKeys.self, forKey: .decision)
                .decode(DetectionPrompt.self, forKey: .prompt))
        }
    }
}

/// Folds `decide` over a trace exactly as the live loop does, keeping every decision but `none`.
func runTrace(_ lines: [TraceLine]) -> [TimedDecision] {
    var state = DetectionState()
    var decisions: [TimedDecision] = []
    for line in lines {
        switch line {
        case .snapshot(let snapshot):
            let (next, decision) = MeetingDetection.decide(state, snapshot)
            state = next
            if decision != .none { decisions.append(TimedDecision(t: snapshot.t, decision: decision)) }
        case .action(let t, let action):
            state = MeetingDetection.apply(action, at: t, to: state)
        }
    }
    return decisions
}

final class MeetingDetectionTraceTests: XCTestCase {
    private func assertTrace(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "detection-traces", withExtension: nil, subdirectory: "Fixtures"))
        let trace = try TraceLine.parse(String(contentsOf: folder.appending(path: "\(name).jsonl"), encoding: .utf8))
        let decoder = TraceLine.decoder()
        let expected = try String(contentsOf: folder.appending(path: "\(name).expected.jsonl"), encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map { try decoder.decode(TimedDecision.self, from: Data($0.utf8)) }
        XCTAssertFalse(trace.isEmpty, "\(name) has no lines", file: file, line: line)
        XCTAssertEqual(runTrace(trace), expected, name, file: file, line: line)
    }

    func testZoomCallPromptsMeetingOnceAndStopsAfterLeaving() throws {
        try assertTrace("synthetic/zoom-call")
    }

    func testMeetInChromePromptsMeetingFromTheBrowserHolder() throws {
        try assertTrace("synthetic/meet-chrome")
    }

    func testSlackHuddlePromptsHuddle() throws {
        try assertTrace("synthetic/slack-huddle")
    }

    func testFaceTimePromptsCall() throws {
        try assertTrace("synthetic/facetime")
    }

    func testBackToBackCallsMergeUnderTheGapAndPromptTwiceOverIt() throws {
        try assertTrace("synthetic/zoom-back-to-back")
    }

    func testBluetoothHeadsetWithNoMicFlagNeverPrompts() throws {
        try assertTrace("synthetic/bluetooth-headset-call")
    }

    func testOwnDictationNeverPrompts() throws {
        try assertTrace("synthetic/own-dictation")
    }

    func testVoiceMemosNeverPrompts() throws {
        try assertTrace("synthetic/voice-memos")
    }

    func testCallInsideTheLinkWindowTakesTheCalendarPromptAndTitle() throws {
        try assertTrace("synthetic/calendar-linked-call")
    }

    func testDismissedPromptStaysQuietUntilTheCallEnds() throws {
        try assertTrace("synthetic/dismissed-cooldown")
    }

    // Recorded on the owner's Mac with oatmeal-trace (macOS 26.6.2). Siri's com.apple.CoreSpeech holds the mic from the first mic use to the end.

    func testRecordedOwnDictationNeverPrompts() throws {
        try assertTrace("own-dictation")
    }

    func testRecordedVoiceMemosNeverPrompts() throws {
        try assertTrace("voice-memos")
    }

    /// The Slack helper still holds the mic when the trace ends, after the user left: per PRD 04 Risks, no stop yet.
    func testRecordedSlackHuddlePromptsOnceAndKeepsTheCallWhileTheHelperHoldsTheMic() throws {
        try assertTrace("slack-huddle")
    }

    /// The helper holds the mic from the huddle preview, 9 s before Join, and releases it 1.66 s after Leave.
    func testRecordedSlackHuddlePromptsDuringThePreviewAndStopsAfterLeaving() throws {
        try assertTrace("slack-huddle-leave")
    }

    func testRecordedZoomCallPromptsMeetingOnceAndStopsAfterLeaving() throws {
        try assertTrace("zoom-call")
    }

    /// Zoom released the mic for 25.6 s between the calls, over N = 10 s, so each call gets its own prompt and stop.
    func testRecordedZoomBackToBackWithAGapOverNPromptsTwice() throws {
        try assertTrace("zoom-back-to-back")
    }

    func testPRDExampleLineParses() throws {
        let line = """
        {"t":"2026-10-22T14:00:03.120Z","type":"snapshot","ownPID":501,\
        "micHolders":[{"pid":812,"bundleID":"us.zoom.xos"}],\
        "inputRunningSomewhere":true,"inputTransport":"built-in",\
        "running":["us.zoom.xos"],"frontmost":"us.zoom.xos",\
        "events":[{"id":"e1","title":"<event-1>","start":"2026-10-22T14:00:00Z","end":"2026-10-22T14:30:00Z",\
        "participants":3,"declined":false,"allDay":false}],\
        "session":{"state":"idle","linkedCall":null},\
        "settings":{"enabled":true,"calendar":true,"leadTimeSec":60,"disabledApps":[]}}
        {"t":"2026-10-22T14:00:09Z","type":"action","action":"dismiss"}
        """
        let start = try Date("2026-10-22T14:00:00Z", strategy: .iso8601)
        let signals = DetectionSignals(
            micHolders: [MicHolder(pid: 812, bundleID: "us.zoom.xos")],
            inputRunningSomewhere: true,
            inputTransport: "built-in",
            running: ["us.zoom.xos"],
            frontmost: "us.zoom.xos",
            events: [CalendarEventSnapshot(id: "e1", title: "<event-1>", start: start, end: start + 1800,
                                           participants: 3, declined: false, allDay: false)]
        )
        let expected: [TraceLine] = [
            .snapshot(DetectionSnapshot(t: try Date("2026-10-22T14:00:03.120Z", strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                                        ownPID: 501, signals: signals, session: .idle,
                                        settings: DetectionSettings())),
            .action(start + 9, .dismiss),
        ]

        XCTAssertEqual(try TraceLine.parse(line), expected)
    }

    func testEncodedLinesParseBackUnchanged() throws {
        var signals = DetectionSignals()
        signals.micHolders = [MicHolder(pid: 640, bundleID: nil)]
        signals.frontmost = "com.google.Chrome"
        let lines: [TraceLine] = [
            .snapshot(DetectionSnapshot(t: Date(timeIntervalSince1970: 1_792_000_000.25), ownPID: 501,
                                        signals: signals, session: .recording, settings: DetectionSettings())),
            .action(Date(timeIntervalSince1970: 1_792_000_001), .snooze),
        ]
        let encoder = TraceLine.encoder()
        let jsonl = try lines.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n")

        XCTAssertEqual(try TraceLine.parse(jsonl), lines)
    }
}
