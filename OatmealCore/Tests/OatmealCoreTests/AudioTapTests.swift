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

import AudioTap
import AVFAudio
import XCTest

final class AudioTapTests: XCTestCase {
    func testARefusedTapReturnsTheReasonInsteadOfEndingTheApp() {
        let engine = AVAudioEngine()
        let mixer = AVAudioMixerNode()
        engine.attach(mixer)

        XCTAssertNil(OatmealInstallTap(mixer, 0, 1024, nil) { _, _ in })
        XCTAssertNotNil(OatmealInstallTap(mixer, 0, 1024, nil) { _, _ in }, "a bus takes one tap")
    }

    /// The race behind the crash: the mic's sample rate is no longer the one the tap was asked for.
    func testAMicWhoseSampleRateMovedIsRefusedAndTheEngineStillTearsDown() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OATMEAL_HARDWARE_TESTS"] == "1", "set OATMEAL_HARDWARE_TESTS=1 to run hardware tests")
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let real = input.outputFormat(forBus: 0)
        let stale = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: real.sampleRate / 2, channels: real.channelCount))

        let refusal = try XCTUnwrap(OatmealInstallTap(input, 0, 1024, stale) { _, _ in })
        XCTAssertTrue(refusal.contains("format mismatch"), refusal)
        input.removeTap(onBus: 0)
        engine.stop()

        let rebuilt = AVAudioEngine()
        XCTAssertNil(OatmealInstallTap(rebuilt.inputNode, 0, 1024, real) { _, _ in })
    }
}
