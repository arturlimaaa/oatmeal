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

/// The diagnostics log keeps every `privacy: .public` string, so code that holds
/// server or transcript text must never log an error, message or detail publicly:
/// a provider's error can echo what it was sent.
final class PublicLogTextTests: XCTestCase {
    func testTranscriptionAndNotesNeverLogServerTextPublicly() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let interpolation = try NSRegularExpression(pattern: #"\\\(([^\\]*?), privacy: \.public\)"#)
        let serverText = try NSRegularExpression(pattern: #"\b(error|message|detail)\b"#)
        var offenders: [String] = []
        for folder in ["Transcription", "Notes"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: sources.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                for (number, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() where line.contains("Log.") {
                    let range = NSRange(line.startIndex..., in: line)
                    for match in interpolation.matches(in: line, range: range) {
                        let expression = (line as NSString).substring(with: match.range(at: 1))
                        if serverText.firstMatch(in: expression, range: NSRange(expression.startIndex..., in: expression)) != nil {
                            offenders.append("\(file.lastPathComponent):\(number + 1)")
                        }
                    }
                }
            }
        }

        XCTAssertEqual(offenders, [])
    }
}
