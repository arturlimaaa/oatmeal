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
import Foundation
@testable import OatmealCore

/// Records the HAL calls the tap lifecycle makes and plays the IO thread's part on demand.
final class FakeTapBackend: TapBackend, @unchecked Sendable {
    static let ownProcess: AudioObjectID = 42
    static let tap: AudioObjectID = 10
    static let aggregate: AudioObjectID = 20
    static let host = HostOutput(id: 30, uid: "BuiltInSpeakerDevice", isBuiltIn: true)

    struct Failure: Error {}

    let format: AudioStreamBasicDescription
    private var others = false
    private var toneHeard = true
    private var startHold: DispatchSemaphore?
    private let failing: String?
    private let lock = NSLock()
    private var log: [String] = []
    private var ioBlock: AudioDeviceIOBlock?
    private var listeners: [(object: AudioObjectID, selector: AudioObjectPropertySelector, queue: DispatchQueue, handler: () -> Void)] = []
    private var removedListeners: [(queue: DispatchQueue, handler: () -> Void)] = []
    private var lastTapDescription: CATapDescription?
    private var lastAggregateDescription: NSDictionary?

    init(format: AudioStreamBasicDescription = .float32(rate: 48_000, interleaved: true), failing: String? = nil) {
        self.format = format
        self.failing = failing
    }

    var calls: [String] { lock.withLock { log } }

    /// Read by the engine's watchdog on its queue, so tests may flip it mid-run.
    var othersPlaying: Bool {
        get { lock.withLock { others } }
        set { lock.withLock { others = newValue } }
    }
    var tapDescription: CATapDescription? { lock.withLock { lastTapDescription } }
    var aggregateDescription: NSDictionary? { lock.withLock { lastAggregateDescription } }

    private func record(_ call: String) throws {
        lock.withLock { log.append(call) }
        if call == failing { throw Failure() }
    }

    func ownProcessObject() -> AudioObjectID? { Self.ownProcess }

    func createTap(_ description: CATapDescription) throws -> AudioObjectID {
        lock.withLock { lastTapDescription = description }
        try record("createTap")
        return Self.tap
    }

    func tapFormat(_ tap: AudioObjectID) throws -> AudioStreamBasicDescription { format }

    func hostOutput() throws -> HostOutput { Self.host }

    func createAggregate(_ description: [String: Any]) throws -> AudioObjectID {
        lock.withLock { lastAggregateDescription = description as NSDictionary }
        try record("createAggregate")
        return Self.aggregate
    }

    func createIOProc(_ aggregate: AudioObjectID, queue: DispatchQueue, block: @escaping AudioDeviceIOBlock) throws -> AudioDeviceIOProcID {
        try record("createIOProc")
        lock.withLock { ioBlock = block }
        return { _, _, _, _, _, _, _ in noErr }
    }

    func start(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) throws {
        try record("start")
        guard let hold = lock.withLock({ startHold }) else { return }
        hold.wait()
        hold.signal()
    }

    /// `start` then waits until the returned semaphore is signalled once, as AudioDeviceStart waits on an
    /// unanswered permission prompt. Every later start passes, as after the prompt is answered.
    func holdStart() -> DispatchSemaphore {
        let hold = DispatchSemaphore(value: 0)
        lock.withLock { startHold = hold }
        return hold
    }

    func stop(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) { try? record("stop") }

    func destroyIOProc(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) {
        try? record("destroyIOProc")
        lock.withLock { ioBlock = nil }
    }

    func destroyAggregate(_ aggregate: AudioObjectID) { try? record("destroyAggregate") }
    func destroyTap(_ tap: AudioObjectID) { try? record("destroyTap") }

    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, queue: DispatchQueue, handler: @escaping () -> Void) -> (() -> Void)? {
        try? record("listen")
        lock.withLock { listeners.append((object, selector, queue, handler)) }
        return { [weak self] in
            guard let self else { return }
            try? record("unlisten")
            lock.withLock {
                self.listeners.removeAll { $0.object == object && $0.selector == selector }
                self.removedListeners.append((queue, handler))
            }
        }
    }

    func otherProcessIsOutputting() -> Bool { othersPlaying }

    /// False stands for a denied grant: this process's tone then reaches the tap as exact zeros.
    var toneReachesTap: Bool {
        get { lock.withLock { toneHeard } }
        set { lock.withLock { toneHeard = newValue } }
    }

    func playTone(seconds: Double, dBFS: Double) async throws {
        try record("playTone \(seconds) s \(dBFS) dBFS")
        deliverTone(seconds: seconds, amplitude: toneReachesTap ? 0.25 : 0)
    }

    /// Fires a property listener on its queue, as the HAL does.
    func fire(_ selector: AudioObjectPropertySelector, on object: AudioObjectID) {
        let matching = lock.withLock { listeners.filter { $0.object == object && $0.selector == selector } }
        for listener in matching { listener.queue.async(execute: listener.handler) }
    }

    /// Delivers notifications the HAL queued before their listeners were removed, as it does on real hardware.
    func fireRemovedListeners() {
        for listener in lock.withLock({ removedListeners }) { listener.queue.async(execute: listener.handler) }
    }

    /// Calls the IO block with a 440 Hz tone in 10 ms buffers of the tap format, as the IO thread would.
    func deliverTone(seconds: Double, amplitude: Float = 0.25) {
        guard let block = lock.withLock({ ioBlock }) else { return }
        let rate = format.mSampleRate
        let channels = Int(format.mChannelsPerFrame)
        let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let bufferCount = interleaved ? 1 : channels
        let total = Int(rate * seconds)
        var position = 0
        while position < total {
            let frames = min(Int(rate / 100), total - position)
            let samplesPerBuffer = frames * (interleaved ? channels : 1)
            let input = AudioBufferList.allocate(maximumBuffers: bufferCount)
            let output = AudioBufferList.allocate(maximumBuffers: 1)
            output.count = 0
            for b in 0..<bufferCount {
                let data = UnsafeMutablePointer<Float>.allocate(capacity: samplesPerBuffer)
                for f in 0..<frames {
                    let value = amplitude * sin(2 * Float.pi * 440 * Float(position + f) / Float(rate))
                    if interleaved {
                        for c in 0..<channels { data[f * channels + c] = value }
                    } else {
                        data[f] = value
                    }
                }
                input[b] = AudioBuffer(
                    mNumberChannels: UInt32(interleaved ? channels : 1),
                    mDataByteSize: UInt32(samplesPerBuffer * MemoryLayout<Float>.size),
                    mData: data)
            }
            var stamp = AudioTimeStamp()
            stamp.mHostTime = mach_absolute_time()
            stamp.mFlags = .hostTimeValid
            withUnsafePointer(to: stamp) { time in
                block(time, input.unsafePointer, time, output.unsafeMutablePointer, time)
            }
            for b in input { b.mData?.deallocate() }
            free(input.unsafeMutablePointer)
            free(output.unsafeMutablePointer)
            position += frames
        }
    }
}

extension AudioStreamBasicDescription {
    static func float32(rate: Double, channels: UInt32 = 2, interleaved: Bool) -> Self {
        let bytesPerFrame = UInt32(MemoryLayout<Float>.size) * (interleaved ? channels : 1)
        return AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | (interleaved ? 0 : kAudioFormatFlagIsNonInterleaved),
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0)
    }
}
