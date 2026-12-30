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

/// The floating session controller's pure parts (PRD 05): level rows and state to view.
@MainActor
final class SessionControllerTests: XCTestCase {
    private var harnesses: [MeetingHarness] = []

    override func tearDown() async throws {
        harnesses.forEach { $0.cleanUp() }
    }

    // MARK: Levels

    func testSilenceDrawsAFlatLineAndSoundRaisesEveryBar() {
        let rows = [LevelMeter.bars(0), LevelMeter.bars(1)]

        XCTAssertEqual(rows, [[0, 0, 0, 0, 0], [0.6, 0.88, 1, 0.8, 0.55]])
    }

    func testAChannelThatStopsDeliveringReadsSilentAndChannelsAreIndependent() {
        let levels = ChannelLevels()
        let t0 = Date(timeIntervalSince1970: 1_792_000_000)
        levels.record(.me, level: 0.7, at: t0)

        let read = [levels.level(.me, at: t0 + 0.4), levels.level(.me, at: t0 + 0.6), levels.level(.them, at: t0)]

        XCTAssertEqual(read, [0.7, 0, 0])
    }

    func testMeAndThemLevelsComeFromTheirOwnCaptures() async throws {
        let toneMe = try harness(mic: TestAudioSource(buffers: tone(seconds: 0.5)), them: TestAudioSource(buffers: silence(seconds: 0.5)))
        let toneThem = try harness(mic: TestAudioSource(buffers: silence(seconds: 0.5)), them: TestAudioSource(buffers: tone(seconds: 0.5)))

        await toneMe.coordinator.start()
        await toneThem.coordinator.start()
        try await eventually { [toneMe, toneThem].allSatisfy { $0.coordinator.levels.level(.me, at: $0.clock.now) + $0.coordinator.levels.level(.them, at: $0.clock.now) > 0 } }

        let heard = [toneMe, toneThem].map { h in [Channel.me, .them].map { h.coordinator.levels.level($0, at: h.clock.now) > 0 } }
        XCTAssertEqual(heard, [[true, false], [false, true]])
    }

    // MARK: Workspace notice

    /// The note workspace shows the controller's lines and buttons whenever the controller does not:
    /// the user closed it, or the meeting stopped and it hid. With the controller up, the workspace stays quiet.
    func testWorkspaceShowsTheNoticeOnlyWhenTheControllerDoesNot() {
        let r7: [Channel: String] = [.them: "Them is not being recorded."]

        let notices = [
            MeetingNotice.forWorkspace(controllerClosed: false, state: .recording, notices: r7, storageError: nil, systemAudioFault: .silentWhileOthersPlay),
            MeetingNotice.forWorkspace(controllerClosed: true, state: .recording, notices: r7, storageError: nil, systemAudioFault: .silentWhileOthersPlay),
            MeetingNotice.forWorkspace(controllerClosed: false, state: .done, notices: r7, storageError: nil, systemAudioFault: nil),
            MeetingNotice.forWorkspace(controllerClosed: true, state: .failed(.transcription("Me: x")), notices: [:], storageError: nil, systemAudioFault: nil),
            MeetingNotice.forWorkspace(controllerClosed: true, state: .failed(.couldNotStart("no mic")), notices: [:], storageError: "disk full", systemAudioFault: nil),
            MeetingNotice.forWorkspace(controllerClosed: true, state: .recording, notices: [:], storageError: nil, systemAudioFault: nil),
        ]

        XCTAssertEqual(notices, [
            nil,
            MeetingNotice(lines: ["Them is not being recorded."], actions: [.openSystemSettings, .retrySystemAudio]),
            MeetingNotice(lines: ["Them is not being recorded."], actions: []),
            MeetingNotice(lines: [MeetingFailure.transcription("Me: x").message], actions: [.retry]),
            MeetingNotice(lines: [MeetingFailure.couldNotStart("no mic").message, "disk full"], actions: []),
            nil,
        ])
    }

    // MARK: Presence

    /// The controller opens for a capturing meeting, stays through wrap-up and failure, and closes when done.
    func testTheControllerOpensWithTheMeetingStaysThroughWrapUpAndClosesWhenDone() {
        let id = UUID()

        let steps = [
            SessionControllerPresence(state: .armed, showing: nil, meeting: id, dismissed: nil),
            SessionControllerPresence(state: .recording, showing: id, meeting: id, dismissed: nil),
            SessionControllerPresence(state: .finalizing, showing: id, meeting: id, dismissed: nil),
            SessionControllerPresence(state: .failed(.transcription("Me: x")), showing: id, meeting: id, dismissed: nil),
            SessionControllerPresence(state: .done, showing: id, meeting: id, dismissed: nil),
            SessionControllerPresence(state: .idle, showing: id, meeting: nil, dismissed: nil),
            SessionControllerPresence(state: .armed, showing: nil, meeting: nil, dismissed: nil),
        ]

        XCTAssertEqual(steps, [.open, .keep, .keep, .keep, .close, .close, .keep])
    }

    /// Closing the controller hides it for that meeting only; the next meeting opens it again.
    func testAClosedControllerStaysClosedUntilTheNextMeeting() {
        let closed = UUID()
        let next = UUID()

        let steps = [
            SessionControllerPresence(state: .recording, showing: nil, meeting: closed, dismissed: closed),
            SessionControllerPresence(state: .finalizing, showing: nil, meeting: closed, dismissed: closed),
            SessionControllerPresence(state: .armed, showing: nil, meeting: next, dismissed: closed),
        ]

        XCTAssertEqual(steps, [.keep, .keep, .open])
    }

    /// A failed meeting's controller stays up; the next meeting replaces it with a fresh, expanded one.
    func testANewMeetingGetsAFreshControllerWhileTheLastFailureShows() {
        let failed = UUID()
        let next = UUID()

        let steps = [
            SessionControllerPresence(state: .armed, showing: failed, meeting: next, dismissed: nil),
            SessionControllerPresence(state: .armed, showing: failed, meeting: next, dismissed: failed),
            SessionControllerPresence(state: .recording, showing: next, meeting: next, dismissed: failed),
        ]

        XCTAssertEqual(steps, [.open, .open, .keep])
    }

    // MARK: Entry points

    /// A click starts a meeting only when none records; otherwise the menu's toggle stops it
    /// and every other entry point shows it. Show opens the meeting list when there is none.
    func testEntryPointsStartOnlyWhenNothingRecordsAndOtherwiseShowTheMeeting() {
        let id = UUID()

        let routes = [
            MeetingEntry.toggle.route(state: .idle, current: nil),
            MeetingEntry.toggle.route(state: .recording, current: id),
            MeetingEntry.start.route(state: .done, current: id),
            MeetingEntry.start.route(state: .armed, current: id),
            MeetingEntry.start.route(state: .finalizing, current: id),
            MeetingEntry.toggle.route(state: .finalizing, current: id),
            MeetingEntry.show.route(state: .idle, current: nil),
            MeetingEntry.show.route(state: .finalizing, current: id),
        ]

        XCTAssertEqual(routes, [.start, .stop, .start, .show(id), .show(id), .show(id), .show(nil), .show(id)])
    }

    private func harness(mic: TestAudioSource, them: TestAudioSource) throws -> MeetingHarness {
        let harness = try MeetingHarness(mic: mic, them: them)
        harnesses.append(harness)
        return harness
    }

    // MARK: State to view

    private func content(_ state: MeetingState, notices: [Channel: String] = [:], fault: SystemAudioFault? = nil) -> SessionControllerContent? {
        SessionControllerContent(state: state, notices: notices, storageError: nil, systemAudioFault: fault)
    }

    func testNothingRecordingHidesTheController() {
        XCTAssertEqual([content(.idle), content(.done)], [nil, nil])
    }

    func testRecordingOffersStopAndOpenNote() {
        XCTAssertEqual(content(.recording), SessionControllerContent(
            eyebrow: "Recording", message: nil, banners: [], actions: [.stop, .openNote], bannerActions: []))
    }

    func testTheR7BannerReusesTheCoordinatorsNoticeAndOffersSettingsAndRetryWhileRecording() {
        let notice = "the coordinator's R7 copy"

        let shown = [content(.recording, notices: [.them: notice], fault: .silentWhileOthersPlay), content(.finalizing, notices: [.them: notice], fault: .silentWhileOthersPlay)]

        XCTAssertEqual(shown.map { [$0?.banners ?? [], ($0?.bannerActions ?? []).map { "\($0)" }] }, [
            [[notice], ["openSystemSettings", "retrySystemAudio"]],
            [[notice], []],
        ])
    }

    func testFinalizingSaysSoAndOffersOnlyOpenNote() {
        XCTAssertEqual(content(.finalizing), SessionControllerContent(
            eyebrow: "Wrapping up", message: "Oatmeal is finishing this note locally.", banners: [],
            actions: [.openNote], bannerActions: []))
    }

    func testFailuresShowTheirTextAndRetryOnlyWhatRetryCanFix() {
        let failures: [MeetingFailure] = [.transcription("engine failed"), .interrupted, .couldNotStart("no mic")]

        let shown = failures.map { content(.failed($0)) }

        XCTAssertEqual(shown, failures.map { failure in
            SessionControllerContent(
                eyebrow: "Failed", message: failure.message, banners: [],
                actions: failure == .couldNotStart("no mic") ? [] : [.retry, .openNote], bannerActions: [])
        })
    }

    func testFailureMessagesKeepTheTranscriptWindowsCopy() {
        let messages = [MeetingFailure.couldNotStart("No audio."), .transcription("engine failed"), .interrupted].map(\.message)

        XCTAssertEqual(messages, [
            "The meeting couldn't start. No audio.",
            "The transcript is incomplete (engine failed). The audio is kept, and Retry transcribes it again.",
            "Oatmeal quit during this meeting. The audio is kept, and Retry transcribes it.",
        ])
    }

    /// Titles from PRD 05's controller and PRD 02 R7, and R7's System Settings pane.
    func testButtonTitlesAndTheSettingsLinkMatchTheSpec() {
        let actions: [SessionControllerContent.Action] = [.stop, .openNote, .retry, .openSystemSettings, .retrySystemAudio]

        let copy = Copy(titles: actions.map(\.title), settingsURL: SystemAudioFault.settingsURL.absoluteString)

        XCTAssertEqual(copy, Copy(
            titles: ["Stop", "Open note", "Retry", "Open System Settings", "Retry"],
            settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"))
    }

    private struct Copy: Equatable {
        var titles: [String]
        var settingsURL: String
    }

    func testElapsedReadsHoursMinutesSeconds() {
        let start = Date(timeIntervalSince1970: 1_792_000_000)

        XCTAssertEqual(SessionControllerContent.elapsed(from: start, to: start + 3_675), "1:01:15")
    }
}
