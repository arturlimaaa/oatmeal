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
import OatmealCore

let usage = """
    usage: oatmeal-trace <trace.jsonl> [--seconds N] [--no-calendar]

    Records meeting-detection snapshots (PRD 04 R2) on every signal change and every second.
    Each line goes to stdout and is appended to <trace.jsonl>. Stops after N seconds, or on Ctrl-C.
    Event titles are written as <event-N> and event ids as eN, so a trace can be committed as is.
    Without --no-calendar it asks for Calendar access; macOS shows that prompt for your terminal app.

    """

/// Writes one snapshot line per signal change and per second, the same stream the live detection loop folds.
@MainActor
final class Recorder {
    private let file: FileHandle
    private let monitor: SignalMonitor
    private let calendarOn: Bool
    private let encoder = TraceLine.encoder()
    private var eventNumbers: [String: Int] = [:]

    init(file: FileHandle, calendar: CalendarService?) {
        self.file = file
        self.monitor = SignalMonitor(calendar: calendar)
        self.calendarOn = calendar != nil
    }

    func start(stopAfter seconds: TimeInterval?) {
        monitor.start { self.write() }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { self.write() } }
        // Each line is written straight to the file descriptor, so exiting loses nothing.
        if let seconds { Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in exit(0) } }
    }

    private func write() {
        var signals = monitor.signals
        signals.events = signals.events.map(redact)
        var settings = DetectionSettings()
        settings.calendar = calendarOn
        // Oatmeal's PID when it runs, so its dictation is attributed to itself. This process never holds the mic.
        let ownPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.arturlimaaa.oatmeal").first?.processIdentifier
            ?? getpid()
        // ponytail: session is always idle because this process cannot see Oatmeal's meeting state. Do not record a meeting in Oatmeal while tracing.
        let line = TraceLine.snapshot(DetectionSnapshot(t: Date(), ownPID: ownPID, signals: signals, session: .idle, settings: settings))
        guard var data = try? encoder.encode(line) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
        file.write(data)
    }

    private func redact(_ event: CalendarEventSnapshot) -> CalendarEventSnapshot {
        let number = eventNumbers[event.id] ?? eventNumbers.count + 1
        eventNumbers[event.id] = number
        var redacted = event
        redacted.id = "e\(number)"
        redacted.title = "<event-\(number)>"
        return redacted
    }
}

func exitWithUsage() -> Never {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(64)
}

var arguments = Array(CommandLine.arguments.dropFirst())
let noCalendar = arguments.contains("--no-calendar")
arguments.removeAll { $0 == "--no-calendar" }
var seconds: TimeInterval?
if let flag = arguments.firstIndex(of: "--seconds") {
    guard flag + 1 < arguments.count, let value = TimeInterval(arguments[flag + 1]), value > 0 else { exitWithUsage() }
    seconds = value
    arguments.removeSubrange(flag...flag + 1)
}
guard arguments.count == 1, !arguments[0].hasPrefix("-") else { exitWithUsage() }
let path = arguments[0]
guard FileManager.default.fileExists(atPath: path) || FileManager.default.createFile(atPath: path, contents: nil),
      let file = FileHandle(forWritingAtPath: path) else {
    FileHandle.standardError.write(Data("oatmeal-trace: cannot open \(path) for writing\n".utf8))
    exit(73)
}
file.seekToEndOfFile()

MainActor.assumeIsolated {
    guard !noCalendar else { return Recorder(file: file, calendar: nil).start(stopAfter: seconds) }
    let calendar = CalendarService()
    calendar.requestFullAccess { granted in
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if !granted {
                    FileHandle.standardError.write(Data("oatmeal-trace: no Calendar access, recording with calendar off\n".utf8))
                }
                Recorder(file: file, calendar: granted ? calendar : nil).start(stopAfter: seconds)
            }
        }
    }
}
RunLoop.main.run()
