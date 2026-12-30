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
import Foundation

/// The output device that clocks the private aggregate.
struct HostOutput: Equatable {
    let id: AudioObjectID
    let uid: String
    let isBuiltIn: Bool
}

/// Its description is its message, because XCTest prints a thrown error by description.
public enum SystemAudioCaptureError: LocalizedError, CustomStringConvertible, Equatable {
    /// The named HAL call failed with this status.
    case hal(String, OSStatus)
    case unsupportedTapFormat(String)
    /// The tap build had not returned after this many seconds.
    case startTimedOut(TimeInterval)

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .hal(let call, let status): "\(call) failed with status \(status)"
        case .unsupportedTapFormat(let format): "the system audio format is unsupported (\(format))"
        case .startTimedOut(let seconds):
            "system audio didn't start within \(Int(seconds)) seconds, so macOS is likely still waiting for an answer to its System Audio Recording prompt"
        }
    }
}

/// The HAL calls the tap lifecycle makes, so tests can drive it without hardware.
protocol TapBackend: AnyObject {
    func ownProcessObject() -> AudioObjectID?
    func createTap(_ description: CATapDescription) throws -> AudioObjectID
    func tapFormat(_ tap: AudioObjectID) throws -> AudioStreamBasicDescription
    /// The built-in output, else the default output.
    func hostOutput() throws -> HostOutput
    func createAggregate(_ description: [String: Any]) throws -> AudioObjectID
    func createIOProc(_ aggregate: AudioObjectID, queue: DispatchQueue, block: @escaping AudioDeviceIOBlock) throws -> AudioDeviceIOProcID
    func start(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) throws
    func stop(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID)
    func destroyIOProc(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID)
    func destroyAggregate(_ aggregate: AudioObjectID)
    func destroyTap(_ tap: AudioObjectID)
    /// Calls `handler` on `queue` when the property changes, and returns what removes the listener.
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, queue: DispatchQueue, handler: @escaping () -> Void) -> (() -> Void)?
    /// Whether a process other than this one has audio output running.
    func otherProcessIsOutputting() -> Bool
    /// Plays a 440 Hz sine through this process's default output and returns when it ends.
    func playTone(seconds: Double, dBFS: Double) async throws
}

final class HALTapBackend: TapBackend {
    private let system = AudioHardwareSystem.shared

    func ownProcessObject() -> AudioObjectID? {
        (try? system.process(for: getpid()))?.id
    }

    func createTap(_ description: CATapDescription) throws -> AudioObjectID {
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "AudioHardwareCreateProcessTap")
        return tap
    }

    func tapFormat(_ tap: AudioObjectID) throws -> AudioStreamBasicDescription {
        try AudioHardwareTap(id: tap).format
    }

    func hostOutput() throws -> HostOutput {
        let builtIn = try system.devices.first { device in
            (try? device.transportType) == kAudioDeviceTransportTypeBuiltIn
                && ((try? device.streams) ?? []).contains { (try? $0.direction) == .output }
        }
        if let builtIn {
            return HostOutput(id: builtIn.id, uid: try builtIn.uid, isBuiltIn: true)
        }
        guard let fallback = try system.defaultOutputDevice else {
            throw SystemAudioCaptureError.hal("default output device", kAudioHardwareBadDeviceError)
        }
        return HostOutput(id: fallback.id, uid: try fallback.uid, isBuiltIn: false)
    }

    func createAggregate(_ description: [String: Any]) throws -> AudioObjectID {
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate), "AudioHardwareCreateAggregateDevice")
        return aggregate
    }

    func createIOProc(_ aggregate: AudioObjectID, queue: DispatchQueue, block: @escaping AudioDeviceIOBlock) throws -> AudioDeviceIOProcID {
        var proc: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue, block), "AudioDeviceCreateIOProcIDWithBlock")
        guard let proc else { throw SystemAudioCaptureError.hal("AudioDeviceCreateIOProcIDWithBlock", kAudioHardwareUnspecifiedError) }
        return proc
    }

    func start(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) throws {
        try check(AudioDeviceStart(aggregate, proc), "AudioDeviceStart")
    }

    func stop(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) {
        warn(AudioDeviceStop(aggregate, proc), "AudioDeviceStop")
    }

    func destroyIOProc(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) {
        warn(AudioDeviceDestroyIOProcID(aggregate, proc), "AudioDeviceDestroyIOProcID")
    }

    func destroyAggregate(_ aggregate: AudioObjectID) {
        warn(AudioHardwareDestroyAggregateDevice(aggregate), "AudioHardwareDestroyAggregateDevice")
    }

    func destroyTap(_ tap: AudioObjectID) {
        warn(AudioHardwareDestroyProcessTap(tap), "AudioHardwareDestroyProcessTap")
    }

    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, queue: DispatchQueue, handler: @escaping () -> Void) -> (() -> Void)? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        // Typed as a block so removal passes the same block object the HAL registered.
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        let status = AudioObjectAddPropertyListenerBlock(object, &address, queue, block)
        guard status == noErr else {
            warn(status, "AudioObjectAddPropertyListenerBlock")
            return nil
        }
        return { warn(AudioObjectRemovePropertyListenerBlock(object, &address, queue, block), "AudioObjectRemovePropertyListenerBlock") }
    }

    func otherProcessIsOutputting() -> Bool {
        let me = getpid()
        return ((try? system.processes) ?? []).contains { process in
            (try? process.pid) != me && (try? process.isRunningOutput) == true
        }
    }

    func playTone(seconds: Double, dBFS: Double) async throws {
        let engine = AVAudioEngine()
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw SystemAudioCaptureError.hal("default output device", kAudioHardwareBadDeviceError)
        }
        let amplitude = Float(pow(10, dBFS / 20))
        let step = 2 * Float.pi * 440 / Float(rate)
        var phase: Float = 0
        let source = AVAudioSourceNode { _, _, frameCount, data in
            for frame in 0..<Int(frameCount) {
                let value = amplitude * sin(phase)
                phase += step
                for buffer in UnsafeMutableAudioBufferListPointer(data) {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = value
                }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        try engine.start()
        defer { engine.stop() }
        try await Task.sleep(for: .seconds(seconds))
    }
}

private func check(_ status: OSStatus, _ call: String) throws {
    guard status == noErr else { throw SystemAudioCaptureError.hal(call, status) }
}

private func warn(_ status: OSStatus, _ call: String) {
    guard status != noErr else { return }
    Log.audio.warning("SystemAudioCapture: \(call, privacy: .public) failed with \(status)")
}
