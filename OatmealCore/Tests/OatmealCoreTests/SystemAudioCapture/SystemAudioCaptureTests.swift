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

import AVFoundation
import CoreAudio
import XCTest
@testable import OatmealCore

final class SystemAudioCaptureTests: XCTestCase {
    private var directory: URL!

    /// One tap lifetime as the HAL sees it: built in AudioCap's order, torn down in reverse.
    private let lifetime = [
        "createTap", "createAggregate", "createIOProc", "start",
        "listen", "listen", "listen",
        "unlisten", "unlisten", "unlisten",
        "stop", "destroyIOProc", "destroyAggregate", "destroyTap",
    ]

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var cafURL: URL { directory.appendingPathComponent("them.caf") }

    func testStopTearsDownIOProcThenAggregateThenTap() async throws {
        let backend = FakeTapBackend()
        let capture = SystemAudioCaptureEngine(backend: backend)
        try capture.start(writingTo: cafURL)

        _ = await capture.stop()

        XCTAssertEqual(backend.calls, lifetime)
    }

    func testFailedStartDestroysWhatItCreated() {
        let backend = FakeTapBackend(failing: "start")
        let capture = SystemAudioCaptureEngine(backend: backend)

        XCTAssertThrowsError(try capture.start(writingTo: cafURL))

        XCTAssertEqual(backend.calls, ["createTap", "createAggregate", "createIOProc", "start", "destroyIOProc", "destroyAggregate", "destroyTap"])
    }

    func testFailedAggregateDestroysTheTap() {
        let backend = FakeTapBackend(failing: "createAggregate")
        let capture = SystemAudioCaptureEngine(backend: backend)

        XCTAssertThrowsError(try capture.start(writingTo: cafURL))

        XCTAssertEqual(backend.calls, ["createTap", "createAggregate", "destroyTap"])
    }

    private func makeTap(_ backend: FakeTapBackend, timeout: TimeInterval) throws -> ProcessTap {
        let queue = DispatchQueue(label: "test.tap")
        return try ProcessTap.make(
            backend: backend, queue: queue, ioQueue: queue, timeout: timeout,
            ioBlock: { _ in { _, _, _, _, _ in } }, onInvalidated: {})
    }

    /// The prompt is answered three seconds in, long after the build gave up.
    func testABuildStuckInStartGivesUpAtItsTimeout() {
        let backend = FakeTapBackend()
        let prompt = backend.holdStart()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { prompt.signal() }
        let started = ContinuousClock.now
        var thrown: Error?

        do { _ = try makeTap(backend, timeout: 0.3) } catch { thrown = error }

        XCTAssertEqual([thrown as? SystemAudioCaptureError == .startTimedOut(0.3), ContinuousClock.now - started < .seconds(1)], [true, true])
    }

    func testABuildThatFinishesAfterItsTimeoutDestroysWhatItBuilt() async throws {
        let backend = FakeTapBackend()
        let prompt = backend.holdStart()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { prompt.signal() }

        _ = try? makeTap(backend, timeout: 0.1)
        try await eventually { backend.calls.last == "destroyTap" }

        XCTAssertEqual(backend.calls, lifetime)
    }

    func testTapExcludesOnlyOwnProcess() async throws {
        let backend = FakeTapBackend()
        let capture = SystemAudioCaptureEngine(backend: backend)

        try capture.start(writingTo: cafURL)
        _ = await capture.stop()

        let description = try XCTUnwrap(backend.tapDescription)
        XCTAssertEqual(TapShape(description), TapShape(processes: [FakeTapBackend.ownProcess], exclusive: true, mono: false))
    }

    func testAggregateHostsTapOnOutputWithDriftCompensation() async throws {
        let backend = FakeTapBackend()
        let capture = SystemAudioCaptureEngine(backend: backend)

        try capture.start(writingTo: cafURL)
        _ = await capture.stop()

        let description = try XCTUnwrap(backend.aggregateDescription)
        let uid = try XCTUnwrap(description[kAudioAggregateDeviceUIDKey] as? String)
        let tapUID = try XCTUnwrap(backend.tapDescription).uuid.uuidString
        XCTAssertTrue(uid.hasPrefix("com.arturlimaaa.oatmeal.them."), uid)
        XCTAssertEqual(description, [
            kAudioAggregateDeviceNameKey: "Oatmeal Them",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceMainSubDeviceKey: FakeTapBackend.host.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: FakeTapBackend.host.uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: tapUID]],
        ] as NSDictionary)
    }

    /// PRD 02 R8: whatever the tap delivers, consumers and the CAF get 16 kHz mono Int16 of the same length.
    func testConvertsTapFormatToEngineFormat() async throws {
        for format in [AudioStreamBasicDescription.float32(rate: 48_000, interleaved: true), .float32(rate: 44_100, interleaved: false)] {
            let backend = FakeTapBackend(format: format)
            let capture = SystemAudioCaptureEngine(backend: backend)
            let received = ReceivedBuffers()
            _ = capture.addBufferSubscriber { buffer, _ in received.add(buffer) }
            let url = directory.appendingPathComponent("\(Int(format.mSampleRate)).caf")
            try capture.start(writingTo: url)

            backend.deliverTone(seconds: 1)
            let result = await capture.stop()

            let fileFrames = try AVAudioFile(forReading: url).length
            XCTAssertEqual(received.shape, BufferShape(formats: [.pcmFormatInt16], sampleRates: [16_000], channelCounts: [1], frames: fileFrames), "\(format.mSampleRate) Hz")
            XCTAssertEqual(Double(result.framesWritten), 16_000, accuracy: 160, "\(format.mSampleRate) Hz: one second within one 10 ms IO buffer")
        }
    }

    /// The AudioBufferSource contract: delivered frames equal CAF frames, so a failed write delivers nothing.
    func testDeliversOnlyBuffersThatReachedTheCAF() async throws {
        let backend = FakeTapBackend()
        var writes = 0
        let capture = SystemAudioCaptureEngine(backend: backend, write: { writer, buffer in
            writes += 1
            if writes.isMultiple(of: 2) { throw FakeTapBackend.Failure() }
            try writer.write(buffer)
        })
        let received = ReceivedBuffers()
        _ = capture.addBufferSubscriber { buffer, _ in received.add(buffer) }
        try capture.start(writingTo: cafURL)

        backend.deliverTone(seconds: 1)
        let result = await capture.stop()

        let fileFrames = try AVAudioFile(forReading: cafURL).length
        XCTAssertEqual([received.shape.frames, fileFrames], [result.framesWritten, result.framesWritten])
        XCTAssertLessThan(result.framesWritten, 12_000, "every other write failed")
    }

    func testDeviceLossRebuildsTapAndMarksGap() async throws {
        let backend = FakeTapBackend()
        let capture = SystemAudioCaptureEngine(backend: backend)
        let rebuilt = expectation(description: "rebuilt")
        capture.onDeviceChange = { _ in rebuilt.fulfill() }
        try capture.start(writingTo: cafURL)
        backend.deliverTone(seconds: 0.5)

        backend.fire(kAudioDevicePropertyDeviceIsAlive, on: FakeTapBackend.aggregate)
        await fulfillment(of: [rebuilt], timeout: 2)
        backend.deliverTone(seconds: 0.5)
        let result = await capture.stop()

        XCTAssertEqual(backend.calls, lifetime + lifetime)
        XCTAssertEqual(result.gapMarkers.count, 1)
        XCTAssertEqual(result.gapMarkers.first ?? 0, 0.5, accuracy: 0.01)
    }

    func testLateNotificationFromATornDownTapIsIgnored() async throws {
        let backend = FakeTapBackend()
        let capture = SystemAudioCaptureEngine(backend: backend)
        let rebuilt = expectation(description: "rebuilt")
        rebuilt.assertForOverFulfill = false
        capture.onDeviceChange = { _ in rebuilt.fulfill() }
        try capture.start(writingTo: cafURL)
        backend.fire(kAudioDevicePropertyDeviceIsAlive, on: FakeTapBackend.aggregate)
        await fulfillment(of: [rebuilt], timeout: 2)

        backend.fireRemovedListeners()
        try await Task.sleep(for: .milliseconds(500))
        _ = await capture.stop()

        XCTAssertEqual(backend.calls, lifetime + lifetime)
    }

    /// Loses the device until the breaker trips: five rebuilds, then the sixth loss ends Them.
    private func tripBreaker(_ backend: FakeTapBackend, _ log: CaptureEvents) async throws {
        for count in 1...6 {
            backend.fire(kAudioDevicePropertyDeviceIsAlive, on: FakeTapBackend.aggregate)
            try await log.wait(forCount: count, timeout: 2)
        }
    }

    func testBreakerTripsOnceAfterFiveRebuilds() async throws {
        let backend = FakeTapBackend()
        let capture = SystemAudioCaptureEngine(backend: backend)
        let log = CaptureEvents(capture)
        try capture.start(writingTo: cafURL)

        try await tripBreaker(backend, log)
        _ = await capture.stop()

        XCTAssertEqual(log.events, Array(repeating: "deviceChange", count: 5) + ["died"])
    }

    func testLateNotificationAfterTheBreakerTripsDoesNotDieAgain() async throws {
        let backend = FakeTapBackend()
        let capture = SystemAudioCaptureEngine(backend: backend)
        let log = CaptureEvents(capture)
        try capture.start(writingTo: cafURL)
        try await tripBreaker(backend, log)

        backend.fireRemovedListeners()
        try await Task.sleep(for: .milliseconds(500))
        _ = await capture.stop()

        XCTAssertEqual(log.events, Array(repeating: "deviceChange", count: 5) + ["died"])
    }

    func testReportsNotRunningWhenNoCallbacksArriveWhileOthersPlay() async throws {
        let backend = FakeTapBackend()
        backend.othersPlaying = true
        let capture = SystemAudioCaptureEngine(backend: backend)
        let faulted = expectation(description: "notRunning")
        capture.onFault = { if $0 == .notRunning { faulted.fulfill() } }

        try capture.start(writingTo: cafURL)
        await fulfillment(of: [faulted], timeout: 4)

        _ = await capture.stop()
    }
}

private struct TapShape: Equatable {
    let processes: [AudioObjectID]
    let exclusive: Bool
    let mono: Bool

    init(processes: [AudioObjectID], exclusive: Bool, mono: Bool) {
        self.processes = processes
        self.exclusive = exclusive
        self.mono = mono
    }

    init(_ description: CATapDescription) {
        self.init(processes: description.processes, exclusive: description.isExclusive, mono: description.isMono)
    }
}

struct BufferShape: Equatable {
    var formats: Set<AVAudioCommonFormat> = []
    var sampleRates: Set<Double> = []
    var channelCounts: Set<AVAudioChannelCount> = []
    var frames: AVAudioFramePosition = 0
}

/// Collects what a buffer subscriber receives, from the capture queue.
final class ReceivedBuffers: @unchecked Sendable {
    private let lock = NSLock()
    private var collected = BufferShape()

    func add(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            collected.formats.insert(buffer.format.commonFormat)
            collected.sampleRates.insert(buffer.format.sampleRate)
            collected.channelCounts.insert(buffer.format.channelCount)
            collected.frames += AVAudioFramePosition(buffer.frameLength)
        }
    }

    var shape: BufferShape { lock.withLock { collected } }
}

/// Records device changes and deaths in order, from the capture queue.
final class CaptureEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    init(_ capture: SystemAudioCaptureEngine) {
        capture.onDeviceChange = { [weak self] _ in self?.record("deviceChange") }
        capture.onEngineDied = { [weak self] _ in self?.record("died") }
    }

    private func record(_ event: String) { lock.withLock { recorded.append(event) } }

    var events: [String] { lock.withLock { recorded } }

    func wait(forCount count: Int, timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while events.count < count {
            guard Date() < deadline else {
                return XCTFail("expected \(count) events within \(timeout) s, got \(events)")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
