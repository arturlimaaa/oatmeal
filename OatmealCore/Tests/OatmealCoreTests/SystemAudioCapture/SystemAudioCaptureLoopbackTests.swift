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
import XCTest
@testable import OatmealCore

/// PRD 02 R3 on real hardware: speakers, a Mac with nothing else playing, and the system audio
/// grant for the app that launched the tests, such as the terminal. With the grant denied the tap
/// reads exact zeros and these fail, reporting what the watchdog said. With the prompt unanswered
/// each fails with `startTimedOut` after `ProcessTap.buildTimeout`.
final class SystemAudioCaptureLoopbackTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OATMEAL_HARDWARE_TESTS"] == "1",
                          "set OATMEAL_HARDWARE_TESTS=1 to run hardware tests")
    }

    private func cafURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("oatmeal-them-\(UUID().uuidString).caf")
    }

    /// `afplay` is another process, so the global tap that excludes only this one must hear it.
    func testCapturesOtherProcessAudio() async throws {
        let capture = SystemAudioCaptureEngine()
        let probe = TapProbe(capture)
        let url = cafURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try capture.start(writingTo: url)
        let player = LoopingPlayer(try SayFixture("en-US").audio)

        let playedAt = ProcessInfo.processInfo.systemUptime
        player.start()
        // Past 30 s so that, on silence, the watchdog's verdict is part of the report.
        let heardAt = await probe.firstSound(timeout: 33)
        player.stop()
        let result = await capture.stop()

        print("[loopback] first sound after \(heardAt.map { String(format: "%.2f s", $0 - playedAt) } ?? "never"), frames \(result.framesWritten), faults \(probe.faults), dropped \(capture.droppedSamples)")
        let heard = try XCTUnwrap(heardAt, "tap read only exact zeros for 33 s while afplay played, so the app that launched the tests likely has no System Audio Recording grant; watchdog reported \(probe.faults)")
        XCTAssertLessThanOrEqual(heard - playedAt, 2)
        XCTAssertEqual(capture.droppedSamples, 0)
        XCTAssertEqual(probe.faults, [], "the watchdog raised a fault on a working tap")
    }

    /// Architecture 5.7 on a Mac whose test runner holds the grant: the probe hears its own tone.
    func testProbeReportsGrantedWithTheGrant() async throws {
        let result = try await SystemAudioProbe.run()

        XCTAssertEqual(result, .granted, "the probe's own tone read as exact zeros: the app that launched the tests has no System Audio Recording grant, or the output is muted")
    }

    /// This process's own tone must not reach the tap. The afplay half proves the tap can hear,
    /// so the zero is exclusion rather than a missing grant.
    func testExcludesOwnProcess() async throws {
        let capture = SystemAudioCaptureEngine()
        let probe = TapProbe(capture)
        let url = cafURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try capture.start(writingTo: url)
        let tone = OwnTone()
        try tone.start()
        try await Task.sleep(for: .milliseconds(500))

        probe.reset()
        try await Task.sleep(for: .milliseconds(1500))
        let ownToneLevel = probe.peakLevel
        tone.stop()
        let player = LoopingPlayer(try SayFixture("en-US").audio)
        player.start()
        let heardAt = await probe.firstSound(timeout: 3)
        player.stop()
        _ = await capture.stop()

        print("[loopback] own tone level \(ownToneLevel), afplay heard \(heardAt != nil), faults \(probe.faults)")
        XCTAssertNotNil(heardAt, "the tap heard nothing from afplay either, so exclusion is unproven; the app that launched the tests likely has no System Audio Recording grant")
        XCTAssertEqual(ownToneLevel, 0, "the tap heard this process's own tone")
        XCTAssertEqual(probe.faults, [], "the watchdog raised a fault while only this process played")
    }
}

/// Watches a capture's level and faults from its queue.
private final class TapProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var soundAt: TimeInterval?
    private var peak: Float = 0
    private var seen: [SystemAudioFault?] = []

    init(_ capture: SystemAudioCaptureEngine) {
        capture.onLevel = { [weak self] level in self?.observe(level) }
        capture.onFault = { [weak self] fault in self?.lock.withLock { self?.seen.append(fault) } }
    }

    private func observe(_ level: Float) {
        lock.withLock {
            peak = max(peak, level)
            if level > 0, soundAt == nil { soundAt = ProcessInfo.processInfo.systemUptime }
        }
    }

    func reset() { lock.withLock { soundAt = nil; peak = 0 } }
    var peakLevel: Float { lock.withLock { peak } }
    var faults: [SystemAudioFault?] { lock.withLock { seen } }

    func firstSound(timeout: TimeInterval) async -> TimeInterval? {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let at = lock.withLock({ soundAt }) { return at }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

/// Plays a file with /usr/bin/afplay, a separate process, over and over until stopped.
private final class LoopingPlayer: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var current: Process?
    private var stopped = false

    init(_ url: URL) { self.url = url }

    /// Launches under the lock, so a stop() can never miss a relaunch.
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        process.arguments = [url.path]
        process.terminationHandler = { [weak self] _ in self?.start() }
        current = process
        try? process.run()
    }

    func stop() {
        let process = lock.withLock { () -> Process? in
            stopped = true
            return current
        }
        process?.terminate()
        process?.waitUntilExit()
    }
}

/// A 440 Hz tone at -20 dBFS played by this process.
private final class OwnTone {
    private let engine = AVAudioEngine()

    init() {
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        var phase: Float = 0
        let step = 2 * Float.pi * 440 / Float(rate)
        let source = AVAudioSourceNode { _, _, frameCount, data in
            for frame in 0..<Int(frameCount) {
                let value = 0.1 * sin(phase)
                phase += step
                for buffer in UnsafeMutableAudioBufferListPointer(data) {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = value
                }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
    }

    func start() throws { try engine.start() }
    func stop() { engine.stop() }
}
