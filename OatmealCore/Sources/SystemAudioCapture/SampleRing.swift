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

import Synchronization

/// Single-producer, single-consumer ring of mono Float32 samples. The producer is the Core
/// Audio IO block, so `write` never allocates, locks or blocks.
final class SampleRing: @unchecked Sendable {
    let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private let written = Atomic<Int>(0)
    private let consumed = Atomic<Int>(0)
    private let droppedCount = Atomic<Int>(0)

    init(capacity: Int) {
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit { storage.deallocate() }

    /// Samples lost because the reader fell a whole ring behind.
    var dropped: Int { droppedCount.load(ordering: .relaxed) }

    /// Producer only. Drops all `count` samples when they do not fit, rather than overwrite unread ones.
    func write(count: Int, _ sample: (Int) -> Float) {
        let start = written.load(ordering: .relaxed)
        guard count <= capacity - (start - consumed.load(ordering: .acquiring)) else {
            droppedCount.wrappingAdd(count, ordering: .relaxed)
            return
        }
        for i in 0..<count { storage[(start + i) % capacity] = sample(i) }
        written.store(start + count, ordering: .releasing)
    }

    /// Consumer only. Returns how many samples it copied into `destination`.
    func read(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        let start = consumed.load(ordering: .relaxed)
        let count = min(written.load(ordering: .acquiring) - start, maxCount)
        for i in 0..<count { destination[i] = storage[(start + i) % capacity] }
        consumed.store(start + count, ordering: .releasing)
        return count
    }
}
