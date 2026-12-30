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
import Synchronization

/// Whether system audio capture works, found the only way there is (architecture 5.7): no API reads
/// the grant, so tap this process alone, play a quiet tone, and listen for it. A denied tap reads exact zeros.
public enum SystemAudioProbe {
    public enum Result: Equatable, Sendable {
        case granted
        case deniedOrMissingKey
    }

    static let toneSeconds = 0.3
    static let toneDBFS = -40.0

    /// Plays a 300 ms tone at -40 dBFS through this process and listens for up to 2 s. The first run
    /// raises the TCC prompt, so only a click may call it. Throws when the HAL cannot build the tap,
    /// or when the prompt stays unanswered past `ProcessTap.buildTimeout`.
    public static func run() async throws -> Result {
        try await run(backend: HALTapBackend(), listenSeconds: 2)
    }

    static func run(backend: TapBackend, listenSeconds: Double) async throws -> Result {
        let heard = Heard()
        let tap = try ProcessTap.make(
            backend: backend, scope: .thisProcessOnly,
            queue: DispatchQueue(label: "com.arturlimaaa.oatmeal.probe"),
            ioQueue: DispatchQueue(label: "com.arturlimaaa.oatmeal.probe.io", qos: .userInteractive),
            ioBlock: { format in try listener(for: format, heard: heard) },
            onInvalidated: {})
        defer { tap.destroy(backend) }
        let deadline = ContinuousClock.now + .seconds(listenSeconds)
        try await backend.playTone(seconds: toneSeconds, dBFS: toneDBFS)
        while !heard.value, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        return heard.value ? .granted : .deniedOrMissingKey
    }

    /// Whether any sample in the tap's buffers, the trailing `tapBuffers` of the list, is non-zero.
    /// Real-time safe: it only reads.
    static func heardSound(in buffers: UnsafeMutableAudioBufferListPointer, tapBuffers: Int) -> Bool {
        guard tapBuffers > 0, buffers.count >= tapBuffers else { return false }
        for index in (buffers.count - tapBuffers)..<buffers.count {
            let buffer = buffers[index]
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            for sample in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size where data[sample] != 0 {
                return true
            }
        }
        return false
    }

    private static func listener(for format: AudioStreamBasicDescription, heard: Heard) throws -> AudioDeviceIOBlock {
        guard format.isFloat32PCM else { throw SystemAudioCaptureError.unsupportedTapFormat(String(describing: format)) }
        let tapBuffers = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? 1 : Int(format.mChannelsPerFrame)
        return { _, input, _, _, _ in
            if heardSound(in: UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)), tapBuffers: tapBuffers) {
                heard.set()
            }
        }
    }
}

/// Set from the IO block, read by the waiting task.
private final class Heard: Sendable {
    private let flag = Atomic<Bool>(false)
    var value: Bool { flag.load(ordering: .acquiring) }
    func set() { flag.store(true, ordering: .releasing) }
}
