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

/// Settings › General › Diagnostics log (PRD 05): no transcript text ever reaches the file.
final class DiagnosticsLogTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DiagnosticsLogTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Reveal Log: the file starts with the version line, then one timestamped line per entry with its category.
    func testRevealSavesTheVersionLineThenTimestampedCategoryLines() throws {
        let marker = "reveal \(UUID().uuidString)"
        Log.ui.info("\(marker, privacy: .public)")
        let file = folder.appendingPathComponent("Logs/diagnostics.log")

        let saved = try DiagnosticsLog.save(to: file, isEnabled: { true })

        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        let shown = [lines.first, lines.first { $0.hasSuffix(marker) }].map { line in
            line?.replacingOccurrences(of: "^Oatmeal [^,]+, ", with: "Oatmeal <version>, ", options: .regularExpression)
                .replacingOccurrences(of: #"^\d{2}:\d{2}:\d{2}\.\d{3} "#, with: "<time> ", options: .regularExpression)
        }
        XCTAssertEqual(saved, file)
        XCTAssertEqual(shown, ["Oatmeal <version>, \(ProcessInfo.processInfo.operatingSystemVersionString)", "<time> ui \(marker)"])
    }

    /// Nothing is saved, so nothing is shown, if the log was turned off while the slow read ran.
    func testRevealSavesNothingWhenTheLogWentOffDuringTheRead() throws {
        var enabled = true
        let file = folder.appendingPathComponent("diagnostics.log")

        let saved = try DiagnosticsLog.save(to: file, isEnabled: { enabled }, read: { enabled = false; return "Oatmeal 1.0\n" })

        XCTAssertEqual([saved?.path, try? String(contentsOf: file, encoding: .utf8)], [nil, nil])
    }

    /// Off means no file on disk, not just no new one.
    func testTurningTheLogOffDeletesTheFileAndTurningItOnKeepsIt() throws {
        let file = folder.appendingPathComponent("diagnostics.log")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("Oatmeal 1.0\n".utf8).write(to: file)
        DiagnosticsLog.settingChanged(to: true, file: file)
        let keptWhenOn = FileManager.default.fileExists(atPath: file.path)

        DiagnosticsLog.settingChanged(to: false, file: file)

        XCTAssertEqual([keptWhenOn, FileManager.default.fileExists(atPath: file.path)], [true, false])
    }

    /// Whether os itself redacts depends on the process, so the file's own rule is
    /// tested on the values the store can hand back.
    func testAStringReachesTheFileOnlyWhereItsCallSiteMarkedItPublic() {
        let rendered = [
            DiagnosticsLog.argument(placeholder: "%s", string: "violet harbor", number: nil),
            DiagnosticsLog.argument(placeholder: "%{private}s", string: "violet harbor", number: nil),
            DiagnosticsLog.argument(placeholder: "%{public}s", string: "parakeet", number: nil),
            DiagnosticsLog.argument(placeholder: "%ld", string: nil, number: 42),
        ]

        XCTAssertEqual(rendered, ["<private>", "<private>", "parakeet", "42"])
    }

    /// os withholds non-public strings in this process, so this proves the private entries reach the file as
    /// `<private>`; the file's own rule is the test above. One read: each takes logd several seconds.
    func testOnlyPublicStringsAndNumbersReachTheFile() throws {
        let run = UUID().uuidString
        let heard = "violet harbor \(run)"
        Log.transcription.info("heard \(run, privacy: .public): \(heard)")
        Log.transcription.error("rejected \(run, privacy: .public): \(heard, privacy: .private)")
        Log.transcription.info("engine \(run, privacy: .public) parakeet took \(42) ms")

        let lines = try DiagnosticsLog.contents().split(separator: "\n")
        let shown = lines.filter { $0.contains(run) || $0.contains("violet harbor") }.map { String($0.drop { $0 != " " }.dropFirst()) }
        XCTAssertEqual(shown, [
            "transcription heard \(run): <private>",
            "transcription rejected \(run): <private>",
            "transcription engine \(run) parakeet took 42 ms",
        ])
    }
}
