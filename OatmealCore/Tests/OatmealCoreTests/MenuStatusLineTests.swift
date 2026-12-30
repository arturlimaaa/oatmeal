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

/// The menu bar's menu and its status line (PRD 05 "Menu bar item and menu").
final class MenuStatusLineTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func line(_ state: MeetingState, after seconds: TimeInterval = 0, writingNotes: Bool = false) -> String? {
        MenuStatusLine.meeting(state: state, title: "Weekly sync", startedAt: start, writingNotes: writingNotes,
                               now: start.addingTimeInterval(seconds))
    }

    func testRecordingNamesTheMeetingAndItsElapsedTime() {
        XCTAssertEqual([line(.armed), line(.recording, after: 724), line(.recording, after: 3723)],
                       ["Recording “Weekly sync” · 0:00", "Recording “Weekly sync” · 12:04", "Recording “Weekly sync” · 1:02:03"])
    }

    func testFinishingAndEnhancingReadAsWritingNotes() {
        XCTAssertEqual([line(.finalizing), line(.done, writingNotes: true)], ["Writing notes…", "Writing notes…"])
    }

    /// Outside a meeting the dictation status line shows.
    func testNoMeetingLineOtherwise() {
        XCTAssertEqual([line(.idle), line(.done), line(.failed(.interrupted))], [nil, nil, nil])
    }

    /// PRD 05: Quit asks only while a meeting captures, and says the meeting is saved.
    func testQuitAsksOnlyWhileAMeetingCapturesAndSaysTheMeetingIsSaved() {
        let states: [MeetingState] = [.idle, .armed, .recording, .finalizing, .done, .failed(.interrupted)]

        let alerts = states.map { StatusMenu.quitConfirmation($0).map { [$0.title, $0.message, $0.confirm, $0.cancel] } }

        let ask = ["Quit Oatmeal?", "The meeting stops and is saved.", "Stop and Quit", "Cancel"]
        XCTAssertEqual(alerts, [nil, ask, ask, nil, nil, nil])
    }

    // MARK: Menu

    private func menu(dictation: String = "Ready. Hold Right ⌥ to dictate.", meetingLine: String? = nil,
                      _ state: MeetingState = .idle) -> [StatusMenu.Entry] {
        StatusMenu.main(dictationStatus: dictation, meetingStatus: meetingLine, meeting: state)
    }

    /// The whole menu, so a "Show Live Transcript", "History…" or "Transcription" item would fail it too.
    func testTheMenuListsPRD05sItemsInOrderAndEachOneDoesSomething() {
        XCTAssertEqual(menu(), [
            .item(.init(title: "Ready. Hold Right ⌥ to dictate.")),
            .item(.init(title: "Start Meeting", command: .meeting)),
            .item(.init(title: "Start Hands-Free Dictation", command: .handsFree)),
            .item(.init(title: "Paste Last Transcript", command: .pasteLast)),
            .item(.init(title: "Pause Detection for 1 Hour", command: .pauseDetection)),
            .separator,
            .item(.init(title: "Open Oatmeal", command: .openOatmeal)),
            .submenu("Microphone"),
            .separator,
            .item(.init(title: "Settings…", command: .settings, key: ",")),
            .item(.init(title: "About Oatmeal", command: .about)),
            .item(.init(title: "Quit Oatmeal", command: .quit, key: "q")),
        ])
    }

    /// The meeting's line wins while one runs; otherwise dictation's resting line names the first missing step.
    func testTheStatusLineIsTheMeetingsWhileOneRunsAndDictationsOtherwise() {
        let setup = DictationSetup(accessibility: true, microphone: true, provider: .local, hasKey: false, completedOnboarding: true)
        var noMic = setup
        noMic.microphone = false

        let lines = [
            menu(dictation: setup.restingStatus(hotkey: .rightOption)).first,
            menu(dictation: noMic.restingStatus(hotkey: .rightOption)).first,
            menu(meetingLine: line(.recording, after: 64), .recording).first,
        ]

        XCTAssertEqual(lines, [
            .item(.init(title: "Ready. Hold Right ⌥ to dictate.")),
            .item(.init(title: "Microphone access needed")),
            .item(.init(title: "Recording “Weekly sync” · 1:04")),
        ])
    }

    /// A nil command is a disabled item.
    func testTheMeetingItemStopsWhileCapturingWaitsWhileFinishingAndStartsOtherwise() {
        let states: [MeetingState] = [.idle, .armed, .recording, .finalizing, .done, .failed(.interrupted)]

        let items = states.map { menu($0)[1] }

        XCTAssertEqual(items, [
            .item(.init(title: "Start Meeting", command: .meeting)),
            .item(.init(title: "Stop Meeting", command: .meeting)),
            .item(.init(title: "Stop Meeting", command: .meeting)),
            .item(.init(title: "Finishing Meeting…")),
            .item(.init(title: "Start Meeting", command: .meeting)),
            .item(.init(title: "Start Meeting", command: .meeting)),
        ])
    }

    // MARK: Microphone submenu

    private let builtIn = AudioInputDevices.Device(id: 41, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone")
    private let airPods = AudioInputDevices.Device(id: 87, uid: "AA-BB-CC:input", name: "AirPods Pro")
    private let note = StatusMenu.Entry.item(.init(title: "A pick switches your Mac's input for every app, and Oatmeal keeps it"))

    /// A device pick records the Settings choice and moves the Mac's input; the check marks the kept choice.
    func testTheSubmenuChecksTheChosenMicAndNamesTheMicMacOSIsUsing() {
        let entries = StatusMenu.microphone(
            choice: .device(uid: airPods.uid, name: airPods.name), devices: [builtIn, airPods], inUse: builtIn.name)

        XCTAssertEqual(entries, [
            .item(.init(title: "System default (MacBook Pro Microphone)", command: .chooseInput(.systemDefault, moveDefaultTo: nil))),
            .item(.init(title: "MacBook Pro Microphone", command: .chooseInput(.device(uid: builtIn.uid, name: builtIn.name), moveDefaultTo: 41))),
            .item(.init(title: "AirPods Pro", command: .chooseInput(.device(uid: airPods.uid, name: airPods.name), moveDefaultTo: 87), checked: true)),
            .separator,
            note,
        ])
    }

    /// System default records the Settings choice and leaves the Mac's input where it is.
    func testSystemDefaultIsCheckedAndMovesNothing() {
        let entries = StatusMenu.microphone(choice: .systemDefault, devices: [builtIn], inUse: nil)

        XCTAssertEqual(entries, [
            .item(.init(title: "System default", command: .chooseInput(.systemDefault, moveDefaultTo: nil), checked: true)),
            .item(.init(title: "MacBook Pro Microphone", command: .chooseInput(.device(uid: builtIn.uid, name: builtIn.name), moveDefaultTo: 41))),
            .separator,
            note,
        ])
    }

    func testNoMicrophonesSaysSo() {
        let entries = StatusMenu.microphone(choice: .systemDefault, devices: [], inUse: nil)

        XCTAssertEqual(entries, [
            .item(.init(title: "System default", command: .chooseInput(.systemDefault, moveDefaultTo: nil), checked: true)),
            .item(.init(title: "No microphones found")),
            .separator,
            note,
        ])
    }
}
