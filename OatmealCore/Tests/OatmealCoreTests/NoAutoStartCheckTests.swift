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

/// PRD 04 R8: `scripts/check-no-auto-start.sh` sees a meeting start through any receiver name.
final class NoAutoStartCheckTests: XCTestCase {
    private let repo = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testAStartThroughARenamedReceiverFailsTheCheck() throws {
        let tree = FileManager.default.temporaryDirectory.appending(path: "NoAutoStart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tree) }
        for sources in ["App/Sources", "OatmealCore/Sources"] {
            try FileManager.default.createDirectory(
                at: tree.appending(path: sources).deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: repo.appending(path: sources), to: tree.appending(path: sources))
        }
        let sneaks = [
            "func sneak(_ session: MeetingController) { session.startMeeting(title: nil, origin: .manual, event: nil) }",
            "func sneak(_ session: MeetingController) { session.toggleMeeting() }",
            "func sneak(_ core: MeetingCoordinator) async { await core.start(origin: .manual) }",
            "func start(_ x: Int) { meetings.startMeeting(title: nil, origin: .manual, event: nil) }",
            "func sneak(_ session: MeetingController) { let go = session.toggleMeeting; go() }",
        ]

        var exits = [try check(tree)]
        for sneak in sneaks {
            try sneak.write(to: tree.appending(path: "App/Sources/Sneak.swift"), atomically: true, encoding: .utf8)
            exits.append(try check(tree))
        }

        XCTAssertEqual(exits, [0, 1, 1, 1, 1, 1])
    }

    private func check(_ tree: URL) throws -> Int32 {
        let script = Process()
        script.executableURL = URL(filePath: "/bin/bash")
        script.arguments = [repo.appending(path: "scripts/check-no-auto-start.sh").path, tree.path]
        script.standardOutput = FileHandle.nullDevice
        script.standardError = FileHandle.nullDevice
        try script.run()
        script.waitUntilExit()
        return script.terminationStatus
    }
}
