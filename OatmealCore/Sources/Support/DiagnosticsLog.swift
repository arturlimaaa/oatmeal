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

import Foundation
import OSLog

/// Copies this run's Oatmeal log entries into a file a user can attach to a bug
/// report (Settings › General). A string argument reaches the file only where its
/// call site marked it public. os withholds non-public strings from the store, at
/// least in the test process; `argument` redacts them too in case it hands one back.
/// Reading the store makes logd scan its archive for several seconds, so the
/// file is written on request, never on a timer.
public enum DiagnosticsLog {
    public static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Oatmeal/diagnostics.log")

    /// The file's text: a version header, then this run's entries, one line each, oldest first.
    /// The caller saves it, so it can check the user still wants a file once this slow read ends.
    /// ponytail: this process only (the store's scope), so a crash's run is gone after relaunch; `log show` covers that.
    public static func contents() throws -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let header = "Oatmeal \(version), \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        return try header + entries().map { line($0) + "\n" }.joined()
    }

    /// Reveal Log: reads this run's log, then saves it to `file` and returns it. Saves nothing and returns nil
    /// if `isEnabled` went false during the slow read; a failed read or write throws.
    public static func save(
        to file: URL = DiagnosticsLog.file, isEnabled: () -> Bool, read: () throws -> String = { try contents() }
    ) throws -> URL? {
        let text = Result(catching: read)
        guard isEnabled() else { return nil }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.get().utf8).write(to: file, options: .atomic)
        return file
    }

    /// The Settings toggle moved. Off means no file on disk, not just no new one.
    public static func settingChanged(to enabled: Bool, file: URL = DiagnosticsLog.file) {
        guard !enabled else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// No date cut-off: the store dates entries on its own clock, which can run milliseconds behind `Date()`.
    private static func entries() throws -> [OSLogEntryLog] {
        try OSLogStore(scope: .currentProcessIdentifier)
            .getEntries(matching: NSPredicate(format: "subsystem == %@", Log.subsystem))
            .compactMap { $0 as? OSLogEntryLog }
    }

    private static func line(_ entry: OSLogEntryLog) -> String {
        let message = entry.components.map { component in
            let category = component.argumentCategory
            return component.formatSubstring + argument(
                placeholder: component.placeholder,
                string: category == .string ? component.argumentStringValue : nil,
                number: [.int64, .uInt64, .double].contains(category) ? component.argumentNumberValue : nil)
        }.joined()
        return "\(entry.date.ISO8601Format(.iso8601.time(includingFractionalSeconds: true))) \(entry.category) \(message)"
    }

    /// Numbers are public in os's own default; strings only where marked `public`.
    static func argument(placeholder: String, string: String?, number: NSNumber?) -> String {
        if placeholder.isEmpty { return "" }
        if let number { return number.stringValue }
        if let string, placeholder.contains("public") { return string }
        return "<private>"
    }
}
