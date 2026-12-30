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
import XCTest
@testable import OatmealCore

final class SystemAudioProbeTests: XCTestCase {
    /// An IO input list whose buffers hold these samples, freed after `body`.
    private func withList(_ buffers: [[Float]], _ body: (UnsafeMutableAudioBufferListPointer) -> Bool) -> Bool {
        let list = AudioBufferList.allocate(maximumBuffers: buffers.count)
        defer {
            for buffer in list { buffer.mData?.deallocate() }
            free(list.unsafeMutablePointer)
        }
        for (index, samples) in buffers.enumerated() {
            let data = UnsafeMutablePointer<Float>.allocate(capacity: samples.count)
            data.initialize(from: samples, count: samples.count)
            list[index] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(samples.count * MemoryLayout<Float>.size), mData: data)
        }
        return body(list)
    }

    func testExactZerosMeanNothingHeard() {
        let heard = withList([[0, 0, -0.0, 0], [0, 0, 0, 0]]) { SystemAudioProbe.heardSound(in: $0, tapBuffers: 2) }

        XCTAssertFalse(heard)
    }

    func testOneNonZeroSampleMeansHeard() {
        let heard = withList([[0, 0, 0, 0], [0, 0, 0.01, 0]]) { SystemAudioProbe.heardSound(in: $0, tapBuffers: 2) }

        XCTAssertTrue(heard)
    }

    /// A host device with inputs puts its buffers first; mic noise there must not pass for the tone.
    func testOnlyTheTapsTrailingBuffersCount() {
        let heard = withList([[0.3, -0.2], [0, 0]]) { SystemAudioProbe.heardSound(in: $0, tapBuffers: 1) }

        XCTAssertFalse(heard)
    }

    /// Hearing the tone ends the probe at once, so a long listen window costs nothing on success.
    func testProbeIsGrantedAndStopsAsSoonAsItHearsTheTone() async throws {
        let backend = FakeTapBackend()
        let started = ContinuousClock.now

        let result = try await SystemAudioProbe.run(backend: backend, listenSeconds: 10)

        XCTAssertEqual([result == .granted, ContinuousClock.now - started < .seconds(2)], [true, true])
    }

    func testProbeIsDeniedWhenTheTapReadsExactZeros() async throws {
        let backend = FakeTapBackend()
        backend.toneReachesTap = false

        let result = try await SystemAudioProbe.run(backend: backend, listenSeconds: 0.2)

        XCTAssertEqual(result, .deniedOrMissingKey)
    }

    /// The tap holds only this process, the tone is 300 ms at -40 dBFS, and every HAL object is destroyed.
    func testProbeTapsThisProcessAlonePlaysItsToneAndTearsDown() async throws {
        let backend = FakeTapBackend()

        _ = try await SystemAudioProbe.run(backend: backend, listenSeconds: 2)

        let tap = try XCTUnwrap(backend.tapDescription)
        XCTAssertEqual(
            ["\(tap.processes)", "\(tap.isExclusive)"] + backend.calls,
            ["[\(FakeTapBackend.ownProcess)]", "false",
             "createTap", "createAggregate", "createIOProc", "start", "listen", "listen", "listen",
             "playTone 0.3 s -40.0 dBFS",
             "unlisten", "unlisten", "unlisten", "stop", "destroyIOProc", "destroyAggregate", "destroyTap"])
    }
}
