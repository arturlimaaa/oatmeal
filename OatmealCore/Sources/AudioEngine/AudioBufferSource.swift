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

/// A capture whose converted buffers other components subscribe to: the mic engine,
/// the system audio tap and file-fed test sources. One mic engine thereby feeds a
/// meeting's Me channel and a dictation at once (PRD 02 R11).
public protocol AudioBufferSource: AnyObject {
    /// `onBuffer` runs on the source's serial queue, never a real-time thread, in
    /// capture order, right after the buffer reached the source's CAF. Delivered
    /// frames equal CAF frames, so a running frame count is a CAF offset. Each buffer
    /// is 16 kHz mono Int16 and freshly allocated: keep it if needed, never modify it.
    /// The `UInt64` is the mach host time of its first frame. Every delivery happens
    /// before `stop()` returns. Subscribers may allocate and call
    /// `TranscriptionStream.feed`, but must not block. A subscriber stays attached
    /// across start and stop until it is removed. A delivery already in flight may
    /// still arrive after removal; stop() the source to fence.
    func addBufferSubscriber(_ onBuffer: @escaping (AVAudioPCMBuffer, UInt64) -> Void) -> UUID
    func removeBufferSubscriber(_ id: UUID)
}

/// The subscriber list a source fans out to. Locked, because subscribers come and
/// go on the main actor while the source delivers on its own queue.
public final class BufferFanOut: @unchecked Sendable {
    private let lock = NSLock()
    private var subscribers: [UUID: (AVAudioPCMBuffer, UInt64) -> Void] = [:]

    public init() {}

    public func add(_ onBuffer: @escaping (AVAudioPCMBuffer, UInt64) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { subscribers[id] = onBuffer }
        return id
    }

    public func remove(_ id: UUID) {
        lock.withLock { subscribers[id] = nil }
    }

    /// Call on the source's serial queue.
    public func send(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) {
        let current = lock.withLock { Array(subscribers.values) }
        for onBuffer in current { onBuffer(buffer, hostTime) }
    }
}
