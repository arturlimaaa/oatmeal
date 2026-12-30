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

/// Decision to panel, over the trace fixtures: what the prompt shows and when it closes.
final class PromptPresentationTests: XCTestCase {
    private func panelEffects(of trace: String) throws -> [PromptEffect] {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "detection-traces", withExtension: nil, subdirectory: "Fixtures"))
        let lines = try TraceLine.parse(String(contentsOf: folder.appending(path: "\(trace).jsonl"), encoding: .utf8))
        var state = DetectionState()
        var recent: [String] = []
        var effects: [PromptEffect] = []
        for line in lines {
            switch line {
            case .snapshot(let snapshot):
                recent = PromptPresentation.noteFrontmost(snapshot.signals.frontmost, in: recent)
                let (next, decision) = MeetingDetection.decide(state, snapshot)
                state = next
                effects += PromptPresentation.effects(
                    of: decision, recording: snapshot.session == .recording,
                    running: snapshot.signals.running, recentFrontmost: recent)
            case .action(let t, let action):
                state = MeetingDetection.apply(action, at: t, to: state)
            }
        }
        return effects
    }

    private func card(_ headline: String, _ title: String = "Untitled meeting", from app: String?) -> PromptEffect {
        .show(PromptCard(headline: headline, title: title, sourceApp: app))
    }

    func testRecordedTracesOpenAndCloseThePanelWithPRD05Copy() throws {
        let zoom = card("Meeting detected", from: "us.zoom.xos")
        // The Slack helper holds the mic, and the panel names Slack itself.
        let huddle = card("Huddle detected", from: "com.tinyspeck.slackmacgap")
        let expected: [String: [PromptEffect]] = [
            "own-dictation": [],
            "voice-memos": [],
            "slack-huddle": [huddle],
            "slack-huddle-leave": [huddle, .close],
            "zoom-call": [zoom, .close],
            "zoom-back-to-back": [zoom, .close, zoom, .close],
        ]

        let actual = try Dictionary(uniqueKeysWithValues: expected.keys.map { ($0, try panelEffects(of: $0)) })

        XCTAssertEqual(actual, expected)
    }

    func testSyntheticTracesCoverTheCallAndCalendarHeadlines() throws {
        let expected: [String: [PromptEffect]] = [
            "synthetic/facetime": [card("Call detected", from: "com.apple.FaceTime"), .close],
            "synthetic/meet-chrome": [card("Meeting detected", from: "com.google.Chrome"), .close],
            "synthetic/calendar-linked-call": [
                card("Meeting starting", "<event-1>", from: nil),
                card("Meeting detected", "<event-1>", from: "us.zoom.xos"),
                .close,
            ],
        ]

        let actual = try Dictionary(uniqueKeysWithValues: expected.keys.map { ($0, try panelEffects(of: $0)) })

        XCTAssertEqual(actual, expected)
    }

    func testAStopDuringARecordingAlsoStopsTheRecording() {
        let effects = [(DetectionDecision.stop, true), (.stop, false), (.none, true)].map { decision, recording in
            PromptPresentation.effects(of: decision, recording: recording, running: [], recentFrontmost: [])
        }

        XCTAssertEqual(effects, [[.close, .stopRecording], [.close], []])
    }

    func testTheArcAndDiaHelperNamesTheRunningAppThenTheMostRecentlyFrontmost() {
        let arc = "company.thebrowser.Browser"
        let dia = "company.thebrowser.dia"
        let prompt = DetectionDecision.prompt(DetectionPrompt(
            kind: .meeting, title: "Untitled meeting", linkedEvent: nil, app: "company.thebrowser.browser.helper"))
        let sources = [([dia], []), ([arc], [dia]), ([arc, dia], [dia, arc]), ([arc, dia], [arc, dia])].map { running, recent in
            PromptPresentation.effects(of: prompt, recording: false, running: running, recentFrontmost: recent)
        }

        XCTAssertEqual(sources, [dia, arc, dia, arc].map { [card("Meeting detected", from: $0)] })
    }

    func testNoteFrontmostKeepsTheMostRecentFirst() {
        let recent = [PromptPresentation.noteFrontmost("b", in: ["a", "b", "c"]), PromptPresentation.noteFrontmost(nil, in: ["a"])]

        XCTAssertEqual(recent, [["b", "a", "c"], ["a"]])
    }

    /// The Start click links the meeting to the event the decision matched, so its notes get the title and attendees.
    func testStartClickPassesTheMatchedEvent() {
        let t = Date(timeIntervalSince1970: 1_792_677_600)
        let event = CalendarEventSnapshot(
            id: "e1@1792677600", title: "Weekly sync", start: t, end: t + 1800, participants: 3,
            declined: false, allDay: false, attendeeNames: ["Alex Kim"])
        let prompts = [
            DetectionPrompt(kind: .meeting, title: "Weekly sync", linkedEvent: event, app: "us.zoom.xos"),
            DetectionPrompt(kind: .upcoming, title: "Weekly sync", linkedEvent: event, app: nil),
            DetectionPrompt(kind: .call, title: "Zoom", linkedEvent: nil, app: "us.zoom.xos"),
        ]

        let starts = prompts.map(PromptPresentation.start(for:))

        XCTAssertEqual(starts, [
            PromptStart(title: "Weekly sync", origin: .micInUse, event: event),
            PromptStart(title: "Weekly sync", origin: .calendar, event: event),
            PromptStart(title: nil, origin: .micInUse, event: nil),
        ])
    }
}
