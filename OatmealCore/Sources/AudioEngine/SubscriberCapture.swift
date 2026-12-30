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

/// A dictation that starts during a meeting records from the meeting's running mic
/// engine instead of opening a second one, which would run a second rebuild loop on
/// every device change. It still writes its own crash-safe CAF (PRD 02 R11), and
/// forwards each buffer it wrote, so a streaming dictation sees exactly its CAF.
public final class SubscriberCapture: AudioCapturing, AudioBufferSource, @unchecked Sendable {
    public var onLevel: ((Float) -> Void)?
    public var onDeviceChange: ((String) -> Void)?
    public var onWriteFailure: (() -> Void)?
    public var onEngineDied: ((String) -> Void)?

    private let source: AudioBufferSource
    private let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var subscription: UUID?
    private let lock = NSLock()
    private var writer: CAFWriter?
    private var framesWritten: Int64 = 0
    private var peakLevel: Float = 0
    private var stopped = false
    private var consecutiveWriteFailures = 0
    private var tailWaiter: CheckedContinuation<Void, Never>?
    private let fanOut = BufferFanOut()

    /// `source` must deliver 16 kHz mono Int16, as `AudioCaptureEngine` does.
    public init(source: AudioBufferSource) {
        self.source = source
    }

    public func addBufferSubscriber(_ onBuffer: @escaping (AVAudioPCMBuffer, UInt64) -> Void) -> UUID {
        fanOut.add(onBuffer)
    }

    public func removeBufferSubscriber(_ id: UUID) {
        fanOut.remove(id)
    }

    public func start(writingTo url: URL) throws {
        let writer = try CAFWriter(url: url, format: format)
        lock.withLock { self.writer = writer }
        subscription = source.addBufferSubscriber { [weak self] buffer, hostTime in
            self?.write(buffer, hostTime: hostTime)
        }
    }

    /// The source stopped under this capture, so the session finalizes with what it has.
    public func sourceEnded(_ message: String) {
        onEngineDied?(message)
    }

    public func stop() async -> AudioCaptureResult {
        // The source delivers whole buffers, so wait for one more to land, as
        // `AudioCaptureEngine.stop` does, or the tail of the last word is lost.
        await awaitNextBuffer(timeoutSeconds: 0.16)
        if let subscription { source.removeBufferSubscriber(subscription) }
        subscription = nil
        let (frames, peak) = lock.withLock { () -> (Int64, Float) in
            stopped = true
            writer?.close()
            writer = nil
            return (framesWritten, peakLevel)
        }
        return AudioCaptureResult(
            framesWritten: frames,
            durationSeconds: Double(frames) / format.sampleRate,
            peakLevel: peak,
            writtenPeakLevel: peak,
            peakIsTrustworthy: frames > 0)
    }

    private func write(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) {
        guard buffer.frameLength > 0 else { return }
        let level = AudioCaptureEngine.meanSquareRoot(of: buffer).map(AudioLevelCurve.level(fromRMS:))
        let (waiter, reportFailure) = lock.withLock { () -> (CheckedContinuation<Void, Never>?, Bool) in
            guard !stopped, let writer else { return (nil, false) }
            do {
                try writer.write(buffer)
                framesWritten += Int64(buffer.frameLength)
                peakLevel = max(peakLevel, level ?? 0)
                consecutiveWriteFailures = 0
                // Under the lock, so no delivery outlives stop().
                fanOut.send(buffer, hostTime: hostTime)
            } catch {
                consecutiveWriteFailures += 1
                Log.audio.error("SubscriberCapture: CAF write failed: \(error)")
            }
            let waiter = tailWaiter
            tailWaiter = nil
            // Same threshold as AudioCaptureEngine: sustained failure, not one hiccup (F22).
            return (waiter, consecutiveWriteFailures == 15)
        }
        waiter?.resume()
        if let level { onLevel?(level) }
        if reportFailure { onWriteFailure?() }
    }

    private func awaitNextBuffer(timeoutSeconds: Double) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let parked = lock.withLock { () -> Bool in
                guard !stopped, tailWaiter == nil else { return false }
                tailWaiter = continuation
                return true
            }
            guard parked else { return continuation.resume() }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) { [self] in
                let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    defer { tailWaiter = nil }
                    return tailWaiter
                }
                waiter?.resume()
            }
        }
    }
}
