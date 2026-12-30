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

import AppKit
import XCTest
@testable import OatmealCore

/// The paste tier on a private pasteboard, with a ⌘V poster that sends no keystroke.
@MainActor
final class PasteInserterTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() {
        super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("com.arturlimaaa.oatmeal.tests.\(UUID().uuidString)"))
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    private func userCopies(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func waitPastRestore() async throws {
        try await Task.sleep(for: .seconds(PasteInserter.restoreDelay * 2))
    }

    func testTheUsersClipboardIsBackAfterTheRestoreDelay() async throws {
        userCopies("Safari text")
        let pasteboard = pasteboard!
        var heldAtCmdV: String?
        let inserter = PasteInserter(pasteboard: pasteboard, postCmdV: {
            heldAtCmdV = pasteboard.string(forType: .string)
            return true
        })

        _ = await inserter.paste("the transcript")
        try await waitPastRestore()

        XCTAssertEqual([heldAtCmdV, pasteboard.string(forType: .string)], ["the transcript", "Safari text"])
    }

    func testACopyMadeBeforeTheRestoreWins() async throws {
        userCopies("Safari text")
        let inserter = PasteInserter(pasteboard: pasteboard, postCmdV: { true })

        _ = await inserter.paste("the transcript")
        userCopies("copied mid-flight")
        try await waitPastRestore()

        XCTAssertEqual(pasteboard.string(forType: .string), "copied mid-flight")
    }
}
