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

/// One mic engine feeds a meeting and a dictation at once (PRD 02 R11).
final class AudioEngineFanOutTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("FanOut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testTwoSubscribersReceiveIdenticalFrames() async throws {
        let pushed = tone(seconds: 1)
        let source = TestAudioSource()
        try source.start(writingTo: dir.appendingPathComponent("source.caf"))
        let first = SubscriberCapture(source: source)
        let second = SubscriberCapture(source: source)
        try first.start(writingTo: dir.appendingPathComponent("first.caf"))
        try second.start(writingTo: dir.appendingPathComponent("second.caf"))

        pushed.forEach(source.push)
        _ = await source.stop()
        _ = await first.stop()
        _ = await second.stop()

        let expected = pushed.flatMap(\.int16Samples)
        XCTAssertEqual(
            [try samples(of: dir.appendingPathComponent("first.caf")), try samples(of: dir.appendingPathComponent("second.caf"))],
            [expected, expected])
    }

    func testRemovedSubscriberStopsReceivingBuffers() throws {
        let source = TestAudioSource()
        try source.start(writingTo: dir.appendingPathComponent("source.caf"))
        let received = Received()
        let id = source.addBufferSubscriber { buffer, _ in received.append(buffer) }
        tone(seconds: 0.5).forEach(source.push)
        source.drain()

        source.removeBufferSubscriber(id)
        tone(seconds: 0.5).forEach(source.push)
        source.drain()

        XCTAssertEqual(received.samples.count, 8_000)
    }

    func testRemovingOneSubscriberLeavesTheOtherWithEveryBuffer() throws {
        let source = TestAudioSource()
        try source.start(writingTo: dir.appendingPathComponent("source.caf"))
        let kept = Received()
        let removed = Received()
        _ = source.addBufferSubscriber { buffer, _ in kept.append(buffer) }
        let id = source.addBufferSubscriber { buffer, _ in removed.append(buffer) }
        let before = tone(seconds: 0.5)
        before.forEach(source.push)
        source.drain()

        source.removeBufferSubscriber(id)
        let after = tone(seconds: 0.5)
        after.forEach(source.push)
        source.drain()

        XCTAssertEqual(
            [kept.samples, removed.samples],
            [(before + after).flatMap(\.int16Samples), before.flatMap(\.int16Samples)])
    }

    /// A streaming dictation during a meeting subscribes to its `SubscriberCapture`,
    /// so it must see exactly the frames in that dictation's CAF, and none after stop.
    func testSubscriberCaptureForwardsExactlyWhatItWrote() async throws {
        let source = TestAudioSource()
        try source.start(writingTo: dir.appendingPathComponent("source.caf"))
        let dictation = SubscriberCapture(source: source)
        let forwarded = Received()
        _ = dictation.addBufferSubscriber { buffer, _ in forwarded.append(buffer) }
        try dictation.start(writingTo: dir.appendingPathComponent("dictation.caf"))
        let spoken = tone(seconds: 1)
        spoken.forEach(source.push)
        source.drain()

        _ = await dictation.stop()
        tone(seconds: 1).forEach(source.push)
        source.drain()

        let expected = spoken.flatMap(\.int16Samples)
        XCTAssertEqual(
            [forwarded.samples, try samples(of: dir.appendingPathComponent("dictation.caf"))],
            [expected, expected])
    }

    private final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var collected: [Int16] = []

        var samples: [Int16] { lock.withLock { collected } }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.withLock { collected += buffer.int16Samples }
        }
    }
}

/// 16 kHz mono Int16: what the mic engine delivers and what every capture CAF holds.
let pcm16kMono = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

/// A capture fed by the test instead of a device. Like `AudioCaptureEngine`, it
/// writes its CAF and fans buffers out on its own serial queue. Host times run
/// from `timelineStart`, so two sources can share one clock.
final class TestAudioSource: AudioCapturing, AudioBufferSource, @unchecked Sendable {
    var onLevel: ((Float) -> Void)?
    var onDeviceChange: ((String) -> Void)?
    var onWriteFailure: (() -> Void)?
    var onEngineDied: ((String) -> Void)?
    var onFault: ((SystemAudioFault?) -> Void)?
    var startError: Error?

    private let queue = DispatchQueue(label: "TestAudioSource")
    private let fanOut = BufferFanOut()
    private let timelineStart: UInt64
    private let buffersOnStart: [AVAudioPCMBuffer]
    private var writer: CAFWriter?
    private var frames: Int64 = 0

    /// `buffers` are delivered unpaced as soon as `start` runs.
    init(buffers: [AVAudioPCMBuffer] = [], timelineStart: UInt64 = mach_absolute_time()) {
        self.buffersOnStart = buffers
        self.timelineStart = timelineStart
    }

    func addBufferSubscriber(_ onBuffer: @escaping (AVAudioPCMBuffer, UInt64) -> Void) -> UUID {
        fanOut.add(onBuffer)
    }

    func removeBufferSubscriber(_ id: UUID) {
        fanOut.remove(id)
    }

    func start(writingTo url: URL) throws {
        if let startError { throw startError }
        let writer = try CAFWriter(url: url, format: pcm16kMono)
        queue.sync { self.writer = writer }
        buffersOnStart.forEach(push)
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        queue.async { [self] in
            guard let writer else { return }
            try? writer.write(buffer)
            send(buffer)
        }
    }

    /// Writes to the CAF only, as a capture does just before it hands the buffer out; `deliver` hands it out.
    func write(_ buffer: AVAudioPCMBuffer) {
        queue.sync { try? writer?.write(buffer) }
    }

    func deliver(_ buffer: AVAudioPCMBuffer) {
        queue.async { [self] in send(buffer) }
    }

    /// On the queue.
    private func send(_ buffer: AVAudioPCMBuffer) {
        let hostTime = timelineStart + AVAudioTime.hostTime(forSeconds: Double(frames) / pcm16kMono.sampleRate)
        frames += Int64(buffer.frameLength)
        fanOut.send(buffer, hostTime: hostTime)
    }

    /// Returns once every pushed buffer reached the subscribers.
    func drain() {
        queue.sync {}
    }

    func stop() async -> AudioCaptureResult {
        let frames = queue.sync { () -> Int64 in
            writer?.close()
            writer = nil
            return self.frames
        }
        return AudioCaptureResult(framesWritten: frames, durationSeconds: Double(frames) / pcm16kMono.sampleRate)
    }
}

extension AVAudioPCMBuffer {
    var int16Samples: [Int16] {
        Array(UnsafeBufferPointer(start: int16ChannelData![0], count: Int(frameLength)))
    }
}

/// 100 ms buffers of a -10 dBFS tone, which every speech check counts as speech.
func tone(seconds: Double) -> [AVAudioPCMBuffer] {
    pcmChunks(seconds: seconds) { (index: Int) -> Int16 in
        let phase: Double = 2 * Double.pi * 440 * Double(index) / 16_000
        return Int16(10_000 * sin(phase))
    }
}

/// 100 ms buffers of 16 kHz mono Int16, each sample from `sample(index)`.
func pcmChunks(seconds: Double, sample: (Int) -> Int16) -> [AVAudioPCMBuffer] {
    let total = Int(seconds * 16_000)
    return stride(from: 0, to: total, by: 1_600).map { first in
        let count = min(1_600, total - first)
        let buffer = AVAudioPCMBuffer(pcmFormat: pcm16kMono, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0..<count { buffer.int16ChannelData![0][i] = sample(first + i) }
        return buffer
    }
}

/// A 16 kHz mono Int16 file, read back as 100 ms buffers.
func buffers(of url: URL) throws -> [AVAudioPCMBuffer] {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
    var buffers: [AVAudioPCMBuffer] = []
    while file.framePosition < file.length {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_600))
        try file.read(into: buffer)
        buffers.append(buffer)
    }
    return buffers
}

func samples(of url: URL) throws -> [Int16] {
    try buffers(of: url).flatMap(\.int16Samples)
}

/// A file-fed Them. Retry has nothing to rebuild here; `MeetingSystemAudioTests` drives the real tap engine for that.
extension TestAudioSource: SystemAudioMeetingCapture {
    func rebuild() {}
}
