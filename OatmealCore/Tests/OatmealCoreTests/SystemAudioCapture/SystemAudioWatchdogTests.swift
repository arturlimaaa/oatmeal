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

final class SystemAudioWatchdogTests: XCTestCase {
    /// Ticks once a second from t=1 and returns the verdict after each tick.
    private func verdicts(
        seconds: Int,
        peak: (Int) -> Float?,
        othersPlaying: @escaping (Int) -> Bool
    ) -> [SystemAudioFault?] {
        var watchdog = SystemAudioWatchdog(startedAt: 0)
        return (1...seconds).map { t in
            watchdog.tick(at: TimeInterval(t), peak: peak(t), othersPlaying: { othersPlaying(t) })
        }
    }

    func testRaisesOnZeroSamplesWhileOtherProcessOutputs() {
        let result = verdicts(seconds: 31, peak: { _ in 0 }, othersPlaying: { _ in true })

        XCTAssertEqual(result, Array(repeating: nil, count: 29) + [.silentWhileOthersPlay, .silentWhileOthersPlay])
    }

    func testSilentWhenNothingPlays() {
        let result = verdicts(seconds: 60, peak: { _ in 0 }, othersPlaying: { _ in false })

        XCTAssertEqual(result, Array(repeating: nil, count: 60))
    }

    func testCountsSilenceOnlyFromWhenAnotherProcessStartsOutput() {
        let result = verdicts(seconds: 60, peak: { _ in 0 }, othersPlaying: { $0 > 20 })

        XCTAssertEqual(result.firstIndex { $0 != nil }.map { $0 + 1 }, 50)
    }

    func testRaisesNotRunningAfterTwoSecondsWithoutCallbacks() {
        let result = verdicts(seconds: 3, peak: { _ in nil }, othersPlaying: { _ in true })

        XCTAssertEqual(result, [nil, .notRunning, .notRunning])
    }

    /// With tap auto-start the aggregate runs no IO until a tapped process plays, so silence brings no callbacks.
    func testNoCallbacksWhileNothingPlaysIsNotAFault() {
        let result = verdicts(seconds: 60, peak: { _ in nil }, othersPlaying: { _ in false })

        XCTAssertEqual(result, Array(repeating: nil, count: 60))
    }

    func testNonZeroSampleClearsTheSilenceFault() {
        let result = verdicts(seconds: 32, peak: { $0 == 32 ? 0.1 : 0 }, othersPlaying: { _ in true })

        XCTAssertEqual(Array(result.suffix(3)), [.silentWhileOthersPlay, .silentWhileOthersPlay, nil])
    }

    func testSilenceFaultHoldsWhenTheOtherProcessStops() {
        let result = verdicts(seconds: 40, peak: { _ in 0 }, othersPlaying: { $0 <= 30 })

        XCTAssertEqual(Array(result.suffix(10)), Array(repeating: .silentWhileOthersPlay, count: 10))
    }
}
