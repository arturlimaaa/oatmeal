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

import CoreGraphics
import XCTest
@testable import OatmealCore

/// The tap's classification, fed synthetic events: no tap is created, so no Accessibility grant is needed.
final class EventTapEngineTests: XCTestCase {
    private struct Outcome: Equatable {
        var consumed: [Bool]
        var intents: [HotkeyIntent]
    }

    private func run(_ engine: EventTapEngine, _ events: [(CGEventType, CGEvent)]) -> Outcome {
        var intents: [HotkeyIntent] = []
        engine.onIntent = { intents.append($0) }
        let consumed = events.map { engine.handle(type: $0.0, event: $0.1) == nil }
        return Outcome(consumed: consumed, intents: intents)
    }

    private func modifier(_ key: HotkeyKey, flags: UInt64) -> (CGEventType, CGEvent) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key.keyCode), keyDown: true)!
        event.type = .flagsChanged
        event.flags = CGEventFlags(rawValue: flags)
        return (.flagsChanged, event)
    }

    private func keyDown(_ keyCode: CGKeyCode) -> (CGEventType, CGEvent) {
        (.keyDown, CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)!)
    }

    // Device bits NX_DEVICERCMDKEYMASK and NX_DEVICERALTKEYMASK, with the generic mask macOS sets beside them.
    private let rightCommandDown = 0x10 | CGEventFlags.maskCommand.rawValue
    private let rightOptionDown = 0x40 | CGEventFlags.maskAlternate.rawValue

    func testRightCommandAsTheSecondKeyBeginsTheSecondaryDictationAndIsConsumed() {
        let engine = EventTapEngine(key: .rightOption, secondKey: .rightCommand)

        let outcome = run(engine, [modifier(.rightCommand, flags: rightCommandDown)])

        XCTAssertEqual(outcome, Outcome(consumed: [true], intents: [.begin(.secondary)]))
    }

    func testSpaceWhileHoldingLocksAndEscThenCancels() {
        let engine = EventTapEngine(key: .rightOption)

        let outcome = run(engine, [
            modifier(.rightOption, flags: rightOptionDown),
            keyDown(49), // Space
            modifier(.rightOption, flags: 0),
            keyDown(53), // Esc
        ])

        XCTAssertEqual(outcome, Outcome(consumed: [true, true, true, true], intents: [.begin(.primary), .lockIn, .cancel]))
    }
}
