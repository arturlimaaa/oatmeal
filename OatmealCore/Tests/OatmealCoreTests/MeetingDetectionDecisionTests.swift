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

private let t0 = Date(timeIntervalSince1970: 1_792_677_600) // 2026-10-22T14:00:00Z
private let ownPID: Int32 = 501
private let zoom = "us.zoom.xos"
private let oatmeal = "com.arturlimaaa.oatmeal"

private func at(
    _ seconds: TimeInterval,
    holding apps: [String] = [],
    own: Bool = false,
    running: [String]? = nil,
    events: [CalendarEventSnapshot] = [],
    session: SessionState = .idle,
    settings: DetectionSettings = DetectionSettings()
) -> TraceLine {
    var signals = DetectionSignals()
    signals.micHolders = apps.enumerated().map { MicHolder(pid: 800 + Int32($0.offset), bundleID: $0.element) }
        + (own ? [MicHolder(pid: ownPID, bundleID: oatmeal)] : [])
    signals.inputRunningSomewhere = !signals.micHolders.isEmpty
    signals.running = running ?? apps
    signals.events = events
    return .snapshot(DetectionSnapshot(t: t0 + seconds, ownPID: ownPID, signals: signals, session: session, settings: settings))
}

private func user(_ seconds: TimeInterval, _ action: DetectionAction) -> TraceLine {
    .action(t0 + seconds, action)
}

private func event(
    _ id: String = "e1",
    startsAt seconds: TimeInterval = 0,
    participants: Int = 3,
    declined: Bool = false,
    allDay: Bool = false
) -> CalendarEventSnapshot {
    CalendarEventSnapshot(id: id, title: "Event \(id)", start: t0 + seconds, end: t0 + seconds + 1800,
                          participants: participants, declined: declined, allDay: allDay)
}

private func prompt(
    _ seconds: TimeInterval,
    _ kind: PromptKind = .meeting,
    event: CalendarEventSnapshot? = nil,
    app: String? = zoom
) -> TimedDecision {
    TimedDecision(t: t0 + seconds, decision: .prompt(DetectionPrompt(
        kind: kind, title: event?.title ?? "Untitled meeting", linkedEvent: event, app: app)))
}

private func stop(_ seconds: TimeInterval) -> TimedDecision {
    TimedDecision(t: t0 + seconds, decision: .stop)
}

private func settings(_ change: (inout DetectionSettings) -> Void) -> DetectionSettings {
    var settings = DetectionSettings()
    change(&settings)
    return settings
}

/// A Zoom call taken at `callAt`, with `events` visible only once the hold has lasted 3 s, so rule 8 cannot fire first.
private func zoomCall(at callAt: TimeInterval, events: [CalendarEventSnapshot], lead: DetectionSettings.LeadTime = .oneMinute) -> [TimedDecision] {
    let settings = settings { $0.leadTimeSec = lead }
    return runTrace([
        at(callAt, holding: [zoom], settings: settings),
        at(callAt + 3, holding: [zoom], events: events, settings: settings),
    ])
}

final class MeetingDetectionDecisionTests: XCTestCase {
    // MARK: Rules 2 and 3: call start and end

    func testHoldShorterThanThreeSecondsStartsNoCall() {
        let decisions = runTrace([at(0, holding: [zoom]), at(2.9, holding: [zoom]), at(3), at(60)])

        XCTAssertEqual(decisions, [])
    }

    func testReleaseShorterThanTheGapContinuesTheCallAndTenSecondsEndsIt() {
        let decisions = runTrace([
            at(0, holding: [zoom]), at(3, holding: [zoom]),
            at(60), at(69.9), at(70, holding: [zoom]), at(73, holding: [zoom]),
            at(200), at(209), at(210),
        ])

        XCTAssertEqual(decisions, [prompt(3), stop(210)])
    }

    func testUnknownHolderDoesNotHideAKnownAppCall() {
        let decisions = runTrace([
            at(0, holding: ["com.apple.VoiceMemos"]), at(10, holding: ["com.apple.VoiceMemos", zoom]),
            at(13, holding: ["com.apple.VoiceMemos", zoom]),
        ])

        XCTAssertEqual(decisions, [prompt(13)])
    }

    // MARK: Rule 4: recording in progress

    func testRecordingSuppressesThePrompt() {
        let decisions = runTrace([at(0, holding: [zoom], session: .recording), at(3, holding: [zoom], session: .recording)])

        XCTAssertEqual(decisions, [])
    }

    func testStartFromThePromptStopsTheRecordingWhenTheCallEnds() {
        let decisions = runTrace([
            at(0, holding: [zoom]), at(3, holding: [zoom]), user(5, .start),
            at(6, holding: [zoom], session: .recording), at(100, session: .recording), at(110, session: .recording),
        ])

        XCTAssertEqual(decisions, [prompt(3), stop(110)])
    }

    func testRecordingWithNoCallLinksToTheNextCall() {
        let decisions = runTrace([
            at(0, session: .recording), at(60, holding: [zoom], session: .recording),
            at(63, holding: [zoom], session: .recording), at(100, session: .recording), at(110, session: .recording),
        ])

        XCTAssertEqual(decisions, [stop(110)])
    }

    func testCallSeenDuringARecordingDoesNotPromptAfterAManualStop() {
        let decisions = runTrace([
            at(0, holding: [zoom], session: .recording), at(3, holding: [zoom], session: .recording),
            at(50, holding: [zoom]), at(60, holding: [zoom]),
        ])

        XCTAssertEqual(decisions, [])
    }

    // MARK: Rule 5 and R5: calendar link

    func testCallAtTheEndOfTheLinkWindowTakesTheEvent() {
        XCTAssertEqual(zoomCall(at: 900, events: [event()]), [prompt(903, event: event())])
    }

    func testCallFifteenMinutesAndOneSecondAfterStartDoesNotLink() {
        XCTAssertEqual(zoomCall(at: 901, events: [event()]), [prompt(904)])
    }

    func testCallAtTheLeadTimeLinksAndOneSecondEarlierDoesNot() {
        let decisions = [zoomCall(at: -60, events: [event()]), zoomCall(at: -61, events: [event()])]

        XCTAssertEqual(decisions, [[prompt(-57, event: event())], [prompt(-58)]])
    }

    func testOneParticipantDeclinedAndAllDayEventsDoNotLink() {
        let decisions = [
            event(participants: 1), event(declined: true), event(allDay: true),
        ].map { zoomCall(at: 60, events: [$0]) }

        XCTAssertEqual(decisions, [[prompt(63)], [prompt(63)], [prompt(63)]])
    }

    func testClosestOfTwoEventsWins() {
        let early = event("e1", startsAt: 0)
        let late = event("e2", startsAt: 600)

        XCTAssertEqual(zoomCall(at: 560, events: [early, late]), [prompt(563, event: late)])
    }

    func testEquallyCloseEventsTieBreakToTheEarlierOne() {
        let early = event("e1", startsAt: 0)
        let late = event("e2", startsAt: 120)

        XCTAssertEqual(zoomCall(at: 60, events: [late, early]), [prompt(63, event: early)])
    }

    func testUnknownAppWithACalendarLinkPromptsMeeting() {
        let decisions = runTrace([
            at(60, holding: ["com.example.softphone"]),
            at(63, holding: ["com.example.softphone"], events: [event()]),
        ])

        XCTAssertEqual(decisions, [prompt(63, event: event(), app: "com.example.softphone")])
    }

    func testSiriTakingTheMicInsideAnEventWindowDoesNotTakeTheEventFromZoom() {
        let siri = "com.apple.CoreSpeech"
        let decisions = runTrace([
            at(-60, events: [event()]),
            at(30, holding: [siri], running: [], events: [event()]),
            at(33, holding: [siri], running: [], events: [event()]),
            at(60, holding: [siri, zoom], running: [zoom], events: [event()]),
            at(63, holding: [siri, zoom], running: [zoom], events: [event()]),
            user(70, .start),
            at(71, holding: [siri, zoom], running: [zoom], events: [event()], session: .recording),
            at(100, holding: [zoom], events: [event()], session: .recording),
            at(110, holding: [zoom], events: [event()], session: .recording),
            at(600, events: [event()], session: .recording),
            at(610, events: [event()], session: .recording),
        ])

        XCTAssertEqual(decisions, [prompt(-60, .upcoming, event: event(), app: nil), prompt(63, event: event()), stop(610)])
    }

    func testUnknownAppWithoutACalendarLinkDoesNotPrompt() {
        let decisions = runTrace([at(0, holding: ["com.example.softphone"]), at(3, holding: ["com.example.softphone"]), at(600)])

        XCTAssertEqual(decisions, [])
    }

    // MARK: Rule 8: calendar only

    func testCalendarPromptOpensAtTheLeadTime() {
        let decisions = runTrace([at(-61, events: [event()]), at(-60, events: [event()]), at(-30, events: [event()])])

        XCTAssertEqual(decisions, [prompt(-60, .upcoming, event: event(), app: nil)])
    }

    func testLeadTimeSettingMovesTheCalendarPrompt() {
        let fiveMinutes = settings { $0.leadTimeSec = .fiveMinutes }
        let decisions = runTrace([at(-301, events: [event()], settings: fiveMinutes), at(-300, events: [event()], settings: fiveMinutes)])

        XCTAssertEqual(decisions, [prompt(-300, .upcoming, event: event(), app: nil)])
    }

    func testCalendarPromptWaitsWhileACallIsActive() {
        let decisions = runTrace([
            at(-600, holding: [zoom], events: [event()]), at(-597, holding: [zoom], events: [event()]), user(-590, .dismiss),
            at(-60, holding: [zoom], events: [event()]), at(0, holding: [zoom], events: [event()]),
        ])

        XCTAssertEqual(decisions, [prompt(-597)])
    }

    func testCalendarPromptWaitsWhileRecording() {
        let decisions = runTrace([
            at(-120, events: [event()], session: .recording), at(-60, events: [event()], session: .recording),
            at(0, events: [event()], session: .recording),
        ])

        XCTAssertEqual(decisions, [])
    }

    func testCalendarPromptWaitsWhileAnotherIsOpen() {
        let first = event("e1", startsAt: 0)
        let second = event("e2", startsAt: 300)
        let decisions = runTrace([at(-60, events: [first, second]), at(240, events: [first, second])])

        XCTAssertEqual(decisions, [prompt(-60, .upcoming, event: first, app: nil)])
    }

    func testCalendarPromptWaitsWhileSnoozed() {
        let decisions = runTrace([user(-120, .snooze), at(-60, events: [event()]), at(0, events: [event()])])

        XCTAssertEqual(decisions, [])
    }

    func testUnansweredCalendarPromptClosesFifteenMinutesAfterStart() {
        let decisions = runTrace([at(-60, events: [event()]), at(899, events: [event()]), at(900, events: [event()]), at(960, events: [event()])])

        XCTAssertEqual(decisions, [prompt(-60, .upcoming, event: event(), app: nil), stop(900)])
    }

    func testCallLinkingToTheOpenCalendarPromptTakesItOver() {
        let decisions = runTrace([
            at(-60, events: [event()]),
            at(60, holding: [zoom], events: [event()]), at(63, holding: [zoom], events: [event()]),
            at(900, holding: [zoom], events: [event()]),
            at(1200, events: [event()]), at(1210, events: [event()]),
        ])

        XCTAssertEqual(decisions, [prompt(-60, .upcoming, event: event(), app: nil), prompt(63, event: event()), stop(1210)])
    }

    func testCallLinkingToAnotherEventReplacesTheCalendarPrompt() {
        let first = event("e1", startsAt: 0)
        let second = event("e2", startsAt: 300)
        let decisions = runTrace([
            at(-60, events: [first, second]),
            at(280, holding: [zoom], events: [first, second]), at(283, holding: [zoom], events: [first, second]),
            at(900, holding: [zoom], events: [first, second]),
        ])

        XCTAssertEqual(decisions, [prompt(-60, .upcoming, event: first, app: nil), prompt(283, event: second)])
    }

    // MARK: Rules 9 and 10, R6: dismiss and snooze

    func testDismissedCallDoesNotRepromptAcrossAShortRelease() {
        let decisions = runTrace([
            at(0, holding: [zoom]), at(3, holding: [zoom]), user(5, .dismiss),
            at(60), at(65, holding: [zoom]), at(68, holding: [zoom]), at(80, holding: [zoom]),
            at(100), at(110),
        ])

        XCTAssertEqual(decisions, [prompt(3)])
    }

    func testDismissingACalendarPromptSuppressesItsLinkedCall() {
        let decisions = runTrace([
            at(-60, events: [event()]), user(-50, .dismiss),
            at(60, holding: [zoom], events: [event()]), at(63, holding: [zoom], events: [event()]),
            at(600, events: [event()]), at(610, events: [event()]),
        ])

        XCTAssertEqual(decisions, [prompt(-60, .upcoming, event: event(), app: nil)])
    }

    func testSnoozeSuppressesPromptsButNotStop() {
        let decisions = runTrace([
            at(0, holding: [zoom]), at(3, holding: [zoom]), user(10, .snooze),
            at(100), at(110),
            at(200, holding: [zoom]), at(203, holding: [zoom]),
        ])

        XCTAssertEqual(decisions, [prompt(3), stop(110)])
    }

    func testSnoozeLastsOneHour() {
        let decisions = runTrace([
            user(0, .snooze),
            at(100, holding: [zoom]), at(103, holding: [zoom]), at(200), at(210),
            at(3600, holding: [zoom]), at(3603, holding: [zoom]),
        ])

        XCTAssertEqual(decisions, [prompt(3603)])
    }

    // MARK: Rule 1 and R7: own process

    // These list Oatmeal as running, which the real menu bar app is not, so the own-PID filter is the only guard.

    func testOwnRecordingWithNoOtherHolderNeverPromptsAndLinksToTheNextCall() {
        let decisions = runTrace([
            at(0, own: true, running: [oatmeal], events: [event()], session: .recording),
            at(3, own: true, running: [oatmeal], events: [event()], session: .recording),
            at(50, own: true, running: [oatmeal], events: [event()], session: .recording),
            at(60, holding: [zoom], own: true, running: [oatmeal, zoom], events: [event()], session: .recording),
            at(63, holding: [zoom], own: true, running: [oatmeal, zoom], events: [event()], session: .recording),
            at(600, own: true, running: [oatmeal, zoom], events: [event()], session: .recording),
            at(610, own: true, running: [oatmeal, zoom], events: [event()], session: .recording),
        ])

        XCTAssertEqual(decisions, [stop(610)])
    }

    func testOwnDictationInsideAnEventWindowStartsNoCall() {
        let decisions = runTrace([
            at(-60, own: true, running: [oatmeal], events: [event()]),
            at(-57, own: true, running: [oatmeal], events: [event()]),
            at(-30, own: true, running: [oatmeal], events: [event()]),
        ])

        XCTAssertEqual(decisions, [prompt(-60, .upcoming, event: event(), app: nil)])
    }

    // MARK: Rule 11: detection off

    func testDetectionOffEmitsNothingNotEvenStop() {
        let off = settings { $0.enabled = false }
        let decisions = runTrace([
            at(0, holding: [zoom]), at(3, holding: [zoom]),
            at(10, holding: [zoom], settings: off), at(20, settings: off), at(30, settings: off),
            at(-60 + 3600, events: [event(startsAt: 3600)], settings: off),
        ])

        XCTAssertEqual(decisions, [prompt(3)])
    }

    // MARK: R8: never auto-start

    func testDecisionsCannotStartARecording() {
        // Adding a case to DetectionDecision breaks this exhaustive switch, so a start case cannot slip in unnoticed.
        let cases: [DetectionDecision] = [.none, .prompt(DetectionPrompt(kind: .meeting, title: "", linkedEvent: nil, app: nil)), .stop]
        let names = cases.map { decision -> String in
            switch decision {
            case .none: "none"
            case .prompt: "prompt"
            case .stop: "stop"
            }
        }

        XCTAssertEqual(names, ["none", "prompt", "stop"])
    }
}

/// PRD 04 R10.
final class DetectionSettingsTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "detectionSettings")
    }

    /// Settings › Meetings saves its switches and detection reads them back each step.
    func testMeetingsPaneSwitchesReachDetectionThroughTheStore() {
        let store = SettingsStore()
        var pane = DetectionSettings()
        func saved(_ change: (inout DetectionSettings) -> Void) -> DetectionSettings {
            change(&pane)
            store.setDetectionSettings(pane)
            return store.detectionSettings
        }
        func zoomCall(_ settings: DetectionSettings) -> [TimedDecision] {
            runTrace([at(0, holding: [zoom], settings: settings), at(3, holding: [zoom], settings: settings)])
        }
        func upcoming(_ settings: DetectionSettings) -> [TimedDecision] {
            runTrace([at(-301, events: [event()], settings: settings), at(-300, events: [event()], settings: settings)])
        }

        let zoomOff = zoomCall(saved { $0.setDetects(.zoom, false) })
        let zoomBackOn = zoomCall(saved { $0.setDetects(.zoom, true) })
        let fiveMinutes = upcoming(saved { $0.leadTimeSec = .fiveMinutes })
        let masterOff = saved { $0.enabled = false }

        XCTAssertEqual(
            [zoomOff, zoomBackOn, fiveMinutes, zoomCall(masterOff), upcoming(masterOff)],
            [[], [prompt(3)], [prompt(-300, .upcoming, event: event(), app: nil)], [], []])
    }

    func testEachDisabledAppYieldsNone() {
        let decisions = KnownApp.allCases.map { app in
            app.bundleIDs.map { bundleID in
                let disabled = settings { $0.disabledApps = [app] }
                return runTrace([at(0, holding: [bundleID], settings: disabled), at(3, holding: [bundleID], settings: disabled)])
            }
        }

        XCTAssertEqual(decisions, KnownApp.allCases.map { $0.bundleIDs.map { _ in [] } })
    }

    func testCalendarOffDisablesTheLinkAndTheCalendarPrompt() {
        let off = settings { $0.calendar = false }
        let decisions = runTrace([
            at(-60, events: [event()], settings: off),
            at(60, holding: [zoom], events: [event()], settings: off), at(63, holding: [zoom], events: [event()], settings: off),
        ])

        XCTAssertEqual(decisions, [prompt(63)])
    }

    func testEachKnownAppPromptsWithItsKind() {
        let kinds = KnownApp.allCases.map { app in
            runTrace([at(0, holding: [app.bundleIDs[0]]), at(3, holding: [app.bundleIDs[0]])])
        }

        XCTAssertEqual(kinds, KnownApp.allCases.map { [prompt(3, $0.promptKind, app: $0.bundleIDs[0])] })
    }
}
