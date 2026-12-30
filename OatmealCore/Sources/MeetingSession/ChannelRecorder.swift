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
import Foundation

/// A meeting channel's capture: it writes the channel CAF and hands out its buffers.
public typealias MeetingCapture = AudioCapturing & AudioBufferSource

/// Them's capture also reports the R7 watchdog and rebuilds on Retry (PRD 02 R7).
public protocol SystemAudioMeetingCapture: MeetingCapture {
    var onFault: ((SystemAudioFault?) -> Void)? { get set }
    func rebuild()
}

extension SystemAudioCaptureEngine: SystemAudioMeetingCapture {}

/// The meeting timeline's zero is the host time of the first Me buffer. Both
/// channels share one timeline, which places Them against Me.
final class MeetingTimeline: @unchecked Sendable {
    private let lock = NSLock()
    private var origin: Double?

    func seconds(at hostTime: UInt64) -> Double {
        let at = AVAudioTime.seconds(forHostTime: hostTime)
        return lock.withLock {
            let start = origin ?? at
            origin = start
            return at - start
        }
    }
}

/// One live channel: its capture, its engine stream and its clock. Buffers arrive
/// on the capture's queue; the coordinator reads the rest on the main actor.
final class ChannelRecorder: @unchecked Sendable {
    let channel: Channel
    let capture: any MeetingCapture
    /// Called on the capture's queue with every anchor so far, whenever one is added.
    var onAnchor: (@Sendable ([ClockAnchor]) -> Void)?
    /// Called on the capture's queue with each buffer's level, for the session controller's meters.
    var onLevel: (@Sendable (Float) -> Void)?

    private let timeline: MeetingTimeline
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var clock = ChannelClock()
    private var floor = NoiseFloorEstimator()
    private var lastHeard: Date
    private var current: (any TranscriptionStream)?
    private var feeding: Bool
    /// Live buffers held while a new stream catches up from the CAF; nil while they go straight to the stream.
    private var held: [AVAudioPCMBuffer]?
    private var opened = false
    private var openWaiter: CheckedContinuation<Bool, Never>?
    private var subscription: UUID?

    init(
        channel: Channel, capture: any MeetingCapture, stream: (any TranscriptionStream)?,
        timeline: MeetingTimeline, now: @escaping @Sendable () -> Date
    ) {
        self.channel = channel
        self.capture = capture
        self.current = stream
        self.timeline = timeline
        self.now = now
        self.lastHeard = now()
        self.feeding = stream != nil
    }

    /// Speech uses dictation's bar: above its silence threshold and, once the room
    /// has a measured floor, above that floor by dictation's margin (PRD 02 R15).
    static func isSpeech(level: Float, floorDB: Double?) -> Bool {
        guard level > DictationCoordinator.silencePeakThreshold else { return false }
        guard let floorDB else { return true }
        return AudioLevelCurve.dBFS(fromLevel: level) > floorDB + DictationCoordinator.trailingFloorMarginDB
    }

    var lastHeardAt: Date { lock.withLock { lastHeard } }

    var stream: (any TranscriptionStream)? { lock.withLock { current } }

    /// Stops transcribing this channel, which keeps recording to its CAF, and returns the stream that heard it.
    func dropStream() -> (any TranscriptionStream)? {
        lock.withLock {
            defer { current = nil }
            return current
        }
    }

    /// Makes `stream` hear this channel from its first frame. Live buffers wait until `catchUp` has fed it
    /// the CAF so far, whose length in seconds this returns.
    func takeStream(_ stream: any TranscriptionStream) -> Double {
        lock.withLock {
            current = stream
            feeding = true
            held = []
            return clock.streamSeconds
        }
    }

    /// Feeds `stream` the CAF up to `recorded` seconds, then the buffers held meanwhile, so the live
    /// buffers that follow leave no frame out and none twice. Every captured buffer reaches the CAF first.
    /// ponytail: the whole CAF goes in at once and Apple's stream queues it unbounded, about 115 MB per channel for
    /// a switch at minute 60; feed it in bounded chunks paced by the engine's results if that memory matters.
    func catchUp(_ stream: any TranscriptionStream, from caf: URL, through recorded: Double) throws {
        do {
            try MeetingCoordinator.feed(caf, from: 0, to: recorded, into: stream)
        } catch {
            lock.withLock { held = nil }
            throw error
        }
        while true {
            let pending: [AVAudioPCMBuffer] = lock.withLock {
                let pending = held ?? []
                held = pending.isEmpty ? nil : []
                return pending
            }
            guard !pending.isEmpty else { return }
            pending.forEach(stream.feed)
        }
    }

    func attach() {
        subscription = capture.addBufferSubscriber { [weak self] buffer, hostTime in
            self?.ingest(buffer, hostTime: hostTime)
        }
    }

    func detach() {
        if let subscription { capture.removeBufferSubscriber(subscription) }
        subscription = nil
    }

    /// After the live stream failed: feeding it more only burns CPU.
    func stopFeeding() {
        lock.withLock { feeding = false }
    }

    /// True once the first buffer arrived, false if none came within the timeout.
    func waitUntilOpened(timeoutSeconds: Double) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let parked = lock.withLock { () -> Bool in
                guard !opened else { return false }
                openWaiter = continuation
                return true
            }
            guard parked else { return continuation.resume(returning: true) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) { [self] in
                let waiter = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                    defer { openWaiter = nil }
                    return openWaiter
                }
                waiter?.resume(returning: false)
            }
        }
    }

    /// The engine's segment, moved from stream time to meeting time.
    func meetingSegment(_ segment: Segment) -> MeetingSegment {
        let clock = lock.withLock { self.clock }
        return MeetingSegment(
            channel: channel, start: clock.meetingTime(segment.start), end: clock.meetingTime(segment.end),
            text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
            engineID: segment.engineID, confidence: segment.confidence)
    }

    private func ingest(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) {
        guard buffer.frameLength > 0 else { return }
        let capturedAt = timeline.seconds(at: hostTime)
        let level = AudioCaptureEngine.meanSquareRoot(of: buffer).map(AudioLevelCurve.level(fromRMS:)) ?? 0
        let heardAt = now()
        let (stream, waiter, anchors) = lock.withLock {
            () -> ((any TranscriptionStream)?, CheckedContinuation<Bool, Never>?, [ClockAnchor]?) in
            let anchored = clock.advance(
                frames: Int(buffer.frameLength), sampleRate: buffer.format.sampleRate, capturedAt: capturedAt)
            if Self.isSpeech(level: level, floorDB: floor.floorDB) { lastHeard = heardAt }
            floor.ingest(level: level)
            let waiter = openWaiter
            openWaiter = nil
            opened = true
            held?.append(buffer)
            return (held == nil && feeding ? current : nil, waiter, anchored ? clock.anchors : nil)
        }
        stream?.feed(buffer)
        onLevel?(level)
        waiter?.resume(returning: true)
        if let anchors { onAnchor?(anchors) }
    }
}
