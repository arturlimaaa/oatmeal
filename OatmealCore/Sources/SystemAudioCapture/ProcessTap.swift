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
//
// The tap and aggregate lifecycle follows AudioCap by Guilherme Rambo
// (https://github.com/insidegui/AudioCap, ProcessTap.swift at 6f609e8), BSD 2-Clause.
// See THIRD_PARTY_NOTICES.md.

import CoreAudio
import Foundation

/// A tap on every process except this one, inside a private aggregate device, with IO running.
struct ProcessTap {
    /// What the tap hears: every process but this one for Them, or this process alone for the permission probe.
    enum Scope {
        case everyProcessButThis
        case thisProcessOnly
    }

    let format: AudioStreamBasicDescription
    private let tap: AudioObjectID
    private let aggregate: AudioObjectID
    private let proc: AudioDeviceIOProcID
    private let removeListeners: [() -> Void]

    /// AudioDeviceStart waits for the answer to the System Audio Recording prompt, which may sit unanswered or unseen.
    static let buildTimeout: TimeInterval = 10

    /// Builds the tap, the aggregate and the IO proc, then starts IO. Anything created before a
    /// failure is destroyed before the error propagates. `onInvalidated` runs on `queue` when the
    /// aggregate or its host device dies, the tap format changes, or a non-built-in host stops being the default output.
    /// The build runs on its own thread and throws `startTimedOut` after `timeout`; a build that finishes later is destroyed.
    static func make(
        backend: TapBackend,
        scope: Scope = .everyProcessButThis,
        queue: DispatchQueue,
        ioQueue: DispatchQueue,
        timeout: TimeInterval = buildTimeout,
        ioBlock: @escaping (AudioStreamBasicDescription) throws -> AudioDeviceIOBlock,
        onInvalidated: @escaping () -> Void
    ) throws -> ProcessTap {
        let handoff = Handoff()
        // The caller may be the main thread, and a semaphore lends it no priority.
        DispatchQueue.global(qos: .userInteractive).async {
            let result = Result {
                try build(backend: backend, scope: scope, queue: queue, ioQueue: ioQueue, ioBlock: ioBlock, onInvalidated: onInvalidated)
            }
            guard !handoff.deliver(result), case .success(let tap) = result else { return }
            Log.audio.info("SystemAudioCapture: destroying a tap build that finished after its timeout")
            tap.destroy(backend)
        }
        guard let result = handoff.wait(timeout) else {
            Log.audio.error("SystemAudioCapture: tap build gave up after \(timeout) s")
            throw SystemAudioCaptureError.startTimedOut(timeout)
        }
        return try result.get()
    }

    private static func build(
        backend: TapBackend,
        scope: Scope,
        queue: DispatchQueue,
        ioQueue: DispatchQueue,
        ioBlock: (AudioStreamBasicDescription) throws -> AudioDeviceIOBlock,
        onInvalidated: @escaping () -> Void
    ) throws -> ProcessTap {
        var undo: [() -> Void] = []
        do {
            let own = backend.ownProcessObject().map { [$0] } ?? []
            let description: CATapDescription
            switch scope {
            case .everyProcessButThis:
                if own.isEmpty {
                    Log.audio.error("SystemAudioCapture: this process has no HAL process object, so its own sounds will reach Them")
                }
                description = CATapDescription(stereoGlobalTapButExcludeProcesses: own)
            case .thisProcessOnly:
                // An empty mixdown taps nothing, so the probe would report a denial that never happened.
                guard !own.isEmpty else {
                    throw SystemAudioCaptureError.hal("kAudioHardwarePropertyTranslatePIDToProcessObject", kAudioHardwareBadObjectError)
                }
                description = CATapDescription(stereoMixdownOfProcesses: own)
            }
            description.uuid = UUID()
            description.name = "Oatmeal Them"
            let tap = try backend.createTap(description)
            undo.append { backend.destroyTap(tap) }
            // AudioCap reads the format from the tap; the aggregate's input scope needed a fallback in v2.
            let format = try backend.tapFormat(tap)
            let block = try ioBlock(format)
            let host = try backend.hostOutput()
            let aggregate = try backend.createAggregate(aggregateDescription(tapUID: description.uuid.uuidString, hostUID: host.uid))
            undo.append { backend.destroyAggregate(aggregate) }
            let proc = try backend.createIOProc(aggregate, queue: ioQueue, block: block)
            undo.append { backend.destroyIOProc(aggregate, proc) }
            try backend.start(aggregate, proc)

            var watched: [(AudioObjectID, AudioObjectPropertySelector)] = [
                (aggregate, kAudioDevicePropertyDeviceIsAlive),
                (host.id, kAudioDevicePropertyDeviceIsAlive),
                (tap, kAudioTapPropertyFormat),
            ]
            if !host.isBuiltIn {
                watched.append((AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice))
            }
            let removers = watched.compactMap { backend.listen($0.0, $0.1, queue: queue, handler: onInvalidated) }
            Log.audio.info("SystemAudioCapture: tap running at \(format.mSampleRate) Hz, \(format.mChannelsPerFrame) ch, hosted on \(host.uid, privacy: .public)")
            return ProcessTap(format: format, tap: tap, aggregate: aggregate, proc: proc, removeListeners: removers)
        } catch {
            undo.reversed().forEach { $0() }
            throw error
        }
    }

    /// Removes the listeners, stops IO, then destroys the IO proc, the aggregate and the tap, in that order.
    func destroy(_ backend: TapBackend) {
        removeListeners.forEach { $0() }
        backend.stop(aggregate, proc)
        backend.destroyIOProc(aggregate, proc)
        backend.destroyAggregate(aggregate)
        backend.destroyTap(tap)
    }

    /// AudioCap's aggregate: the output device as main sub-device and sole sub-device, private, with drift compensation on the tap.
    static func aggregateDescription(tapUID: String, hostUID: String) -> [String: Any] {
        [
            kAudioAggregateDeviceNameKey: "Oatmeal Them",
            kAudioAggregateDeviceUIDKey: AudioInputDevices.ownAggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: hostUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: hostUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: tapUID]],
        ]
    }
}

/// Passes a build from its thread to the caller, or back to the build's thread once the caller gave up.
private final class Handoff: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var result: Result<ProcessTap, any Error>?
    private var abandoned = false

    /// False when the caller already gave up, which leaves the build for the delivering thread to destroy.
    func deliver(_ result: Result<ProcessTap, any Error>) -> Bool {
        defer { done.signal() }
        return lock.withLock {
            guard !abandoned else { return false }
            self.result = result
            return true
        }
    }

    /// The build's result, or nil once `timeout` passes without one.
    func wait(_ timeout: TimeInterval) -> Result<ProcessTap, any Error>? {
        _ = done.wait(timeout: .now() + timeout)
        return lock.withLock {
            abandoned = result == nil
            return result
        }
    }
}

extension AudioStreamBasicDescription {
    /// The only tap format the IO blocks read: linear PCM Float32 with at least one channel.
    var isFloat32PCM: Bool {
        mFormatID == kAudioFormatLinearPCM && mFormatFlags & kAudioFormatFlagIsFloat != 0
            && mBitsPerChannel == 32 && mChannelsPerFrame > 0
    }
}
