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

import XCTest
@testable import OatmealCore

final class SampleRingTests: XCTestCase {
    private func readAll(_ ring: SampleRing) -> [Float] {
        var out = [Float](repeating: 0, count: ring.capacity)
        let n = out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: $0.count) }
        return Array(out.prefix(n))
    }

    func testReadsSamplesInOrderAcrossTheWrap() {
        let ring = SampleRing(capacity: 8)
        ring.write(count: 6) { Float($0) }
        var head = [Float](repeating: 0, count: 4)
        _ = head.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 4) }

        ring.write(count: 6) { Float(10 + $0) }

        XCTAssertEqual(readAll(ring), [4, 5, 10, 11, 12, 13, 14, 15])
    }

    func testDropsAWriteThatWouldOverrunTheReader() {
        let ring = SampleRing(capacity: 8)
        ring.write(count: 6) { _ in 1 }

        ring.write(count: 3) { _ in 2 }

        XCTAssertEqual(RingState(samples: readAll(ring), dropped: ring.dropped), RingState(samples: [1, 1, 1, 1, 1, 1], dropped: 3))
    }

    private struct RingState: Equatable {
        let samples: [Float]
        let dropped: Int
    }
}
