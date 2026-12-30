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

/// Settings › Dictation › Microphone (PRD 05): Oatmeal records from the system
/// default, so a chosen mic is honoured by moving the default to it.
final class InputRoutingTests: XCTestCase {
    private let builtIn = AudioInputDevices.Device(id: 41, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone")
    private let airPods = AudioInputDevices.Device(id: 87, uid: "AA-BB-CC:input", name: "AirPods Pro")

    func testSystemDefaultLeavesTheDefaultAlone() {
        let routing = InputRouting.route(.systemDefault, devices: [builtIn, airPods], defaultID: 87)

        XCTAssertEqual(routing, .keep)
    }

    func testChosenDeviceThatIsAlreadyDefaultIsKept() {
        let routing = InputRouting.route(.device(uid: airPods.uid, name: airPods.name), devices: [builtIn, airPods], defaultID: 87)

        XCTAssertEqual(routing, .keep)
    }

    func testChosenDeviceBecomesTheDefault() {
        let routing = InputRouting.route(.device(uid: airPods.uid, name: airPods.name), devices: [builtIn, airPods], defaultID: 41)

        XCTAssertEqual(routing, .select(87))
    }

    /// Core Audio hands a reconnected device a new id; the uid is what stays.
    func testReconnectedDeviceIsFoundByUIDNotByID() {
        let reconnected = AudioInputDevices.Device(id: 112, uid: airPods.uid, name: airPods.name)

        let routing = InputRouting.route(.device(uid: airPods.uid, name: airPods.name), devices: [builtIn, reconnected], defaultID: 41)

        XCTAssertEqual(routing, .select(112))
    }

    /// An unplugged headset must not mean silence: keep recording from whatever
    /// macOS fell back to, and say so.
    func testMissingDeviceFallsBackToTheSystemDefaultWithANote() {
        let routing = InputRouting.route(.device(uid: airPods.uid, name: airPods.name), devices: [builtIn], defaultID: 41)

        XCTAssertEqual(routing, .missing(note: "AirPods Pro isn't connected, so Oatmeal is using MacBook Pro Microphone."))
    }

    /// The "Oatmeal Them" aggregate has input streams and its maker can see it, but it is no microphone.
    func testOatmealsOwnSystemAudioAggregateIsNotAPickableMicrophone() throws {
        let uid = try XCTUnwrap(ProcessTap.aggregateDescription(tapUID: "tap", hostUID: "host")[kAudioAggregateDeviceUIDKey] as? String)
        let them = AudioInputDevices.Device(id: 120, uid: uid, name: "Oatmeal Them")

        XCTAssertEqual(AudioInputDevices.pickable([builtIn, them, airPods]), [builtIn, airPods])
    }

    /// The filter's premise on the real HAL. A private aggregate over an input device, with no tap and no IO, so no TCC prompt.
    func testThisProcessSeesItsOwnPrivateAggregateAndTheListDropsIt() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OATMEAL_HARDWARE_TESTS"] == "1",
                          "set OATMEAL_HARDWARE_TESTS=1 to run hardware tests")
        let inputs = AudioInputDevices.inputDevices()
        // The built-in mic stays put; a Continuity iPhone mic can lose its streams between two reads.
        let mic = try XCTUnwrap(inputs.first { $0.uid == "BuiltInMicrophoneDevice" } ?? inputs.first, "needs an input device")
        var description = ProcessTap.aggregateDescription(tapUID: "", hostUID: mic.uid)
        description[kAudioAggregateDeviceTapListKey] = nil
        description[kAudioAggregateDeviceTapAutoStartKey] = nil
        let uid = try XCTUnwrap(description[kAudioAggregateDeviceUIDKey] as? String)
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        XCTAssertEqual(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate), noErr)
        defer { AudioHardwareDestroyAggregateDevice(aggregate) }

        let listed = [AudioInputDevices.inputDevices(), AudioInputDevices.list()].map { $0.contains { $0.uid == uid } }

        XCTAssertEqual(listed, [true, false])
    }

    func testMissingDeviceWithNoInputAtAllSaysSo() {
        let routing = InputRouting.route(.device(uid: airPods.uid, name: airPods.name), devices: [], defaultID: nil)

        XCTAssertEqual(routing, .missing(note: "AirPods Pro isn't connected, and no other microphone is available."))
    }
}
