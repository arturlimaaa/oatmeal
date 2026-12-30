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

import CoreAudio
import XCTest
@testable import OatmealCore

/// The R7 banner and Retry, with Them as the real tap engine over the fake HAL.
@MainActor
final class MeetingSystemAudioTests: XCTestCase {
    private static let cantHearThem = "Oatmeal can't hear the other side. Your microphone is still recording. "
        + "Allow Oatmeal under System Settings > Privacy & Security > Screen & System Audio Recording, then click Retry."

    private var harnesses: [MeetingHarness] = []

    override func tearDown() async throws {
        for harness in harnesses {
            await harness.coordinator.stop(.manual)
            harness.cleanUp()
        }
    }

    private func recording(
        _ backend: FakeTapBackend, engine: ScriptedEngine = ScriptedEngine(), buildTimeout: TimeInterval = ProcessTap.buildTimeout
    ) async throws -> MeetingHarness {
        let harness = try MeetingHarness(engine: engine, them: SystemAudioCaptureEngine(backend: backend, buildTimeout: buildTimeout))
        harnesses.append(harness)
        await harness.coordinator.start()
        return harness
    }

    /// No IO callback for 2 s while another process plays raises the fault.
    func testFaultShowsTheR7NoticeWithoutFailingThem() async throws {
        let backend = FakeTapBackend()
        backend.othersPlaying = true
        let h = try await recording(backend)

        try await eventually(timeout: 5) { h.coordinator.notices[.them] != nil }

        XCTAssertEqual([h.coordinator.notices[.them], h.coordinator.meta?.themStatus.rawValue], [Self.cantHearThem, "ok"])
    }

    func testClearedFaultRemovesTheNotice() async throws {
        let backend = FakeTapBackend()
        backend.othersPlaying = true
        let h = try await recording(backend)
        try await eventually(timeout: 5) { h.coordinator.notices[.them] != nil }

        backend.deliverTone(seconds: 0.5)
        try await eventually(timeout: 3) { h.coordinator.systemAudioFault == nil }

        XCTAssertEqual([h.coordinator.notices[.them], h.coordinator.meta?.themStatus.rawValue], [nil, "ok"])
    }

    func testRetryRebuildsTheTap() async throws {
        let backend = FakeTapBackend()
        let h = try await recording(backend)

        h.coordinator.rebuildSystemAudio()
        try? await eventually(timeout: 3) { backend.calls.filter { $0 == "createTap" }.count == 2 }

        XCTAssertEqual(backend.calls.filter { $0.hasSuffix("Tap") }, ["createTap", "destroyTap", "createTap"])
    }

    /// Listeners register last, so a tap build is complete, and a fire() reaches it, once its 3 listeners exist.
    private func listens(_ backend: FakeTapBackend) -> Int {
        backend.calls.filter { $0 == "listen" }.count
    }

    /// The engine dies, the watchdog then raises R7 over the death notice, and Retry revives Them.
    func testRetryAfterTheEngineDiedRestoresThem() async throws {
        let backend = FakeTapBackend()
        let h = try await recording(backend)
        for loss in 1...5 {
            backend.fire(kAudioDevicePropertyDeviceIsAlive, on: FakeTapBackend.aggregate)
            try await eventually(timeout: 2) { listens(backend) == 3 * (loss + 1) }
        }
        backend.fire(kAudioDevicePropertyDeviceIsAlive, on: FakeTapBackend.aggregate)
        try await eventually(timeout: 2) { h.coordinator.meta?.themStatus == .audioFailed }
        backend.othersPlaying = true
        try await eventually(timeout: 5) { h.coordinator.notices[.them] == Self.cantHearThem }

        h.coordinator.rebuildSystemAudio()
        try await eventually(timeout: 3) { h.coordinator.systemAudioFault == nil }

        XCTAssertEqual([h.coordinator.meta?.themStatus.rawValue, h.coordinator.notices[.them]], ["ok", nil])
    }

    /// Retry can't fix a disk: once Them's writes failed, an R7 fault that rises and clears changes nothing.
    func testWriteFailureKeepsThemFailedThroughAClearedFault() async throws {
        let backend = FakeTapBackend()
        let them = SystemAudioCaptureEngine(backend: backend, write: { _, _ in throw FakeTapBackend.Failure() })
        let h = try MeetingHarness(them: them)
        harnesses.append(h)
        await h.coordinator.start()
        backend.deliverTone(seconds: 2)
        try await eventually(timeout: 3) { h.coordinator.meta?.themStatus == .audioFailed }

        // The watchdog's verdicts as the engine reports them; its own timing is covered elsewhere.
        them.onFault?(.notRunning)
        them.onFault?(nil)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(
            [h.coordinator.meta?.themStatus.rawValue, h.coordinator.notices[.them]],
            ["audioFailed", "Audio could not be written to disk"])
    }

    /// After stop there is no Retry button, so the notice stops asking for one.
    func testStoppingDropsTheRetryInstruction() async throws {
        let backend = FakeTapBackend()
        backend.othersPlaying = true
        let h = try await recording(backend)
        try await eventually(timeout: 5) { h.coordinator.notices[.them] == Self.cantHearThem }

        await h.coordinator.stop(.manual)

        XCTAssertEqual(
            h.coordinator.notices[.them],
            "Oatmeal couldn't hear the other side during this meeting. "
                + "Allow Oatmeal under System Settings > Privacy & Security > Screen & System Audio Recording before the next one.")
    }

    /// Each Them run gets its own anchor, and finals transcribed from them.caf after stop
    /// land on the meeting timeline through those anchors, not by frame count (PRD 02 R9).
    func testRetryAnchorsEachThemRunAndRecoveryMapsThroughThem() async throws {
        let engine = ScriptedEngine()
        engine.batchFinals = [("first run", 0.1, 0.3), ("second run", 0.6, 0.8)]
        let backend = FakeTapBackend()
        let h = try await recording(backend, engine: engine)
        backend.deliverTone(seconds: 0.5)
        try await eventually { h.coordinator.meta?.anchors[.them]?.count == 1 }
        // deliverTone hands over its half second at once, so the gap is about this sleep minus 0.5 s.
        try await Task.sleep(for: .seconds(1.5))
        h.coordinator.rebuildSystemAudio()
        try await eventually { listens(backend) == 3 * 2 }
        backend.deliverTone(seconds: 0.5)
        try await eventually { h.coordinator.meta?.anchors[.them]?.count == 2 }
        engine.streams[1].fail(CocoaError(.featureUnsupported))

        await h.coordinator.stop(.manual)

        let anchors = try XCTUnwrap(h.coordinator.meta?.anchors[.them])
        let placed = try h.folder.readSegments().filter { $0.channel == .them }.map { [$0.text: ms($0.start)] }
        XCTAssertGreaterThan(
            anchors[1].meeting - anchors[0].meeting - anchors[1].stream, ChannelClock.discontinuity,
            "the second run starts after the gap, not where frame counting would put it")
        XCTAssertEqual(placed, [
            ["first run": ms(anchors[0].meeting + 0.1 - anchors[0].stream)],
            ["second run": ms(anchors[1].meeting + 0.6 - anchors[1].stream)],
        ])
    }

    private func ms(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }

    private func recording(
        _ backend: FakeTapBackend, probe: @escaping @MainActor () async throws -> SystemAudioProbe.Result?
    ) async throws -> MeetingHarness {
        let harness = try MeetingHarness(them: SystemAudioCaptureEngine(backend: backend), probe: probe)
        harnesses.append(harness)
        await harness.coordinator.start()
        return harness
    }

    /// Architecture 5.7: a failed first-meeting probe keeps Them closed and shows the R7 banner with its buttons.
    func testFailedFirstMeetingProbeRecordsMeOnlyWithTheR7Banner() async throws {
        let backend = FakeTapBackend()

        let h = try await recording(backend, probe: { .deniedOrMissingKey })

        let c = h.coordinator
        XCTAssertEqual(
            [c.meta?.themStatus.rawValue, c.notices[.them], "\(SessionControllerContent.bannerActions(state: c.state, systemAudioFault: c.systemAudioFault))", "\(backend.calls)"],
            ["unavailable", Self.cantHearThem, "[OatmealCore.SessionControllerContent.Action.openSystemSettings, OatmealCore.SessionControllerContent.Action.retrySystemAudio]", "[]"])
    }

    func testRetryAfterAFailedProbeOpensThem() async throws {
        let backend = FakeTapBackend()
        let h = try await recording(backend, probe: { .deniedOrMissingKey })

        h.coordinator.rebuildSystemAudio()
        try await eventually(timeout: 3) { listens(backend) == 3 }

        XCTAssertEqual([h.coordinator.meta?.themStatus.rawValue, h.coordinator.notices[.them]], ["ok", nil])
    }

    private func banner(_ c: MeetingCoordinator) -> String {
        "\(SessionControllerContent.bannerActions(state: c.state, systemAudioFault: c.systemAudioFault))"
    }

    private static let retryBanner = "[OatmealCore.SessionControllerContent.Action.openSystemSettings, OatmealCore.SessionControllerContent.Action.retrySystemAudio]"

    /// The person has not answered the System Audio Recording prompt yet: Them waits behind Retry, and nothing touches the HAL.
    func testFirstMeetingProbeOutlastingItsTimeoutHoldsThemBackWithTheR7Banner() async throws {
        let backend = FakeTapBackend()

        let h = try await recording(backend, probe: { throw SystemAudioCaptureError.startTimedOut(ProcessTap.buildTimeout) })

        let c = h.coordinator
        XCTAssertEqual(
            ["\(c.state)", c.meta?.meStatus.rawValue, c.meta?.themStatus.rawValue, c.notices[.them], banner(c), "\(backend.calls)"],
            ["recording", "ok", "unavailable", Self.cantHearThem, Self.retryBanner, "[]"])
    }

    func testThemStartOutlastingItsTimeoutShowsTheR7BannerWhileMeRecords() async throws {
        let backend = FakeTapBackend()
        let prompt = backend.holdStart()
        defer { prompt.signal() }

        let h = try await recording(backend, buildTimeout: 0.2)

        let c = h.coordinator
        XCTAssertEqual(
            ["\(c.state)", c.meta?.meStatus.rawValue, c.meta?.themStatus.rawValue, c.notices[.them], banner(c)],
            ["recording", "ok", "unavailable", Self.cantHearThem, Self.retryBanner])
    }

    /// The person clicks Allow after the start gave up, then Retry: Them records from a fresh start.
    func testRetryAfterTheTimedOutPromptIsAnsweredRecordsThem() async throws {
        let backend = FakeTapBackend()
        let prompt = backend.holdStart()
        let h = try await recording(backend, buildTimeout: 0.2)
        prompt.signal()
        try await eventually(timeout: 3) { backend.calls.last == "destroyTap" }

        h.coordinator.rebuildSystemAudio()
        try? await eventually(timeout: 3) { listens(backend) == 6 }
        backend.deliverTone(seconds: 0.5)
        try? await eventually(timeout: 3) { h.coordinator.levels.level(.them, at: h.clock.now) > 0 }

        let c = h.coordinator
        XCTAssertEqual(
            [c.meta?.themStatus.rawValue, c.notices[.them], "\(c.systemAudioFault)", "\(c.levels.level(.them, at: h.clock.now) > 0)"],
            ["ok", nil, "nil", "true"])
    }

    func testGrantedFirstMeetingProbeOpensThem() async throws {
        let backend = FakeTapBackend()

        let h = try await recording(backend, probe: { .granted })

        XCTAssertEqual([h.coordinator.meta?.themStatus.rawValue, h.coordinator.notices[.them], "\(listens(backend))"], ["ok", nil, "3"])
    }
}
