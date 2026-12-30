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

import AVFoundation
import XCTest
@testable import OatmealCore

/// Real meetings through the on-device engine, with both channels fed from files
/// instead of devices. The hardware loopback through speakers is an operator check.
@MainActor
final class MeetingSessionLoopbackTests: XCTestCase {
    private var scratch: URL!

    override func setUp() async throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Loopback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Me speaks, Them answers, Me speaks again; merged finals keep that order in
    /// segments.jsonl and in SQLite (PRD 02 R9, R12). Them opens a second after Me,
    /// as it does after the mic's first buffer, and its words still land on time.
    /// Timing is checked on the segment's end: a final's start can absorb a second
    /// or more of the silence before it.
    func testInterleavedFixtureOrdersSegments() async throws {
        try await requireSpeechAssets("en-US")
        let first = try buffers(of: say("My first point is about the budget."))
        let answer = try buffers(of: say("Their answer is about the schedule."))
        let last = try buffers(of: say("My last point is about the hiring plan."))
        let pause = silence(seconds: 1)
        let timeline = mach_absolute_time()
        let answerAt = duration(first) + 1
        let me = TestAudioSource(buffers: first + pause + quiet(as: answer) + pause + last, timelineStart: timeline)
        let them = TestAudioSource(
            buffers: silence(seconds: answerAt - 1) + answer + pause + quiet(as: last),
            timelineStart: timeline + AVAudioTime.hostTime(forSeconds: 1))
        let h = try MeetingHarness(engine: AppleSpeechEngine(), mic: me, them: them)
        defer { h.cleanUp() }

        await h.coordinator.start()
        await h.coordinator.stop(.manual)

        let id = try XCTUnwrap(h.coordinator.meta?.id.uuidString)
        let lines = try h.folder.readSegments().sorted(by: MeetingSegment.precedes)
        let rows = try h.store.segmentRecords(of: id)
        print("loopback segments: \(lines.map { "\($0.channel) \($0.start)-\($0.end) \($0.text)" })")
        let answerEnd = lines.first { $0.channel == .them }?.end ?? -1
        XCTAssertEqual(
            [String(describing: h.coordinator.state), "answer on time: \(abs(answerEnd - answerAt - duration(answer)) < 0.5)"]
                + keywords(lines.map { ($0.channel.rawValue, $0.text) })
                + keywords(rows.map { ($0.channel, $0.text) }),
            ["done", "answer on time: true",
             "me:budget", "them:schedule", "me:hiring", "me:budget", "them:schedule", "me:hiring"],
            "\(lines)")
    }

    /// Operator step M-9 without speakers (owner decision 44): Portuguese spoken into a meeting started in English,
    /// then switched to Portuguese halfway, ends with Portuguese lines from the first sentence on. The stop waits until
    /// the live stream shows the first sentence, so the switch's catch-up from the CAF is what transcribed it.
    func testASwitchToPortugueseTranscribesWhatWasSaidBeforeIt() async throws {
        try await requireSpeechAssets("en-US")
        try await requireSpeechAssets("pt-BR")
        let fixture = try SayFixture("pt-BR")
        let speech = try buffers(of: fixture.audio)
        let half = speech.count / 2
        let mic = TestAudioSource(buffers: Array(speech[..<half]))
        let h = try MeetingHarness(engine: AppleSpeechEngine(), mic: mic)
        defer { h.cleanUp() }
        await h.coordinator.start()
        mic.drain()

        h.coordinator.switchLanguage(to: Locale(identifier: "pt-BR"))
        speech[half...].forEach(mic.push)
        mic.drain()
        // With no audio after the fixture, the live stream holds it as volatile text until the stop finishes it.
        try await eventually(timeout: 60) {
            h.coordinator.transcript.rows.first?.segment.text.lowercased().hasPrefix("bom dia") == true
        }
        await h.coordinator.stop(.manual)

        let text = try h.folder.readSegments().map(\.text).joined(separator: " ")
        XCTAssertEqual(
            [String(describing: h.coordinator.state), "starts in Portuguese: \(text.lowercased().hasPrefix("bom dia"))",
             "WER at most 0.25: \(wordErrorRate(reference: fixture.reference, hypothesis: text) <= 0.25)"],
            ["done", "starts in Portuguese: true", "WER at most 0.25: true"], text)
    }

    private func keywords(_ segments: [(channel: String, text: String)]) -> [String] {
        segments.compactMap { segment in
            ["budget", "schedule", "hiring"].first { segment.text.lowercased().contains($0) }
                .map { "\(segment.channel):\($0)" }
        }
    }

    private func quiet(as speech: [AVAudioPCMBuffer]) -> [AVAudioPCMBuffer] {
        silence(seconds: duration(speech))
    }

    private func duration(_ buffers: [AVAudioPCMBuffer]) -> Double {
        Double(buffers.reduce(0) { $0 + Int($1.frameLength) }) / 16_000
    }

    private func say(_ text: String) throws -> URL {
        let url = scratch.appendingPathComponent("\(UUID().uuidString).wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000", "--channels=1", text]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0, "say failed: is the Samantha voice installed?")
        return url
    }
}

/// What `kill -9` mid-meeting leaves behind, recovered at the next launch (PRD 02 R14).
@MainActor
final class MeetingRecoveryTests: XCTestCase {
    func testTruncatedCAFRecoversExpectedWords() async throws {
        try await requireSpeechAssets("en-US")

        let (recovered, text) = try await recoverKilledStandup(tornLastLine: false)

        XCTAssertEqual(recovered, Self.expected, text)
    }

    /// A kill mid-append leaves a last line with no newline. The next append must
    /// start a line of its own, or it is lost with the torn one.
    func testRecoveryAfterATornLastLineKeepsEveryRecoveredSegment() async throws {
        try await requireSpeechAssets("en-US")

        let (recovered, text) = try await recoverKilledStandup(tornLastLine: true)

        XCTAssertEqual(recovered, Self.expected, text)
    }

    private static let expected = Recovered(
        status: .done, audioKept: false, mornings: 1, words: ["shipped", "latency", "invoice"], rowsMatchLines: true,
        typedNotes: "- ask Marcus about the invoice")

    private func recoverKilledStandup(tornLastLine: Bool) async throws -> (Recovered, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let meetings = root.appendingPathComponent("meetings", isDirectory: true)
        let id = UUID()
        let folder = MeetingFolder(url: try FileLayout.makeMeetingFolder(id: id, in: meetings))
        try killedMidWrite(SayFixture("en-US").audio, cutAt: 0.9, to: folder.audio(.me))
        var meta = MeetingMeta(id: id, startedAt: Date(), title: "Standup", locale: "en-US", keepAudio: false)
        meta.record(.recording)
        meta.anchors[.me] = [ClockAnchor(stream: 0, meeting: 0)]
        try folder.writeMeta(meta)
        // Typed during the meeting; notes.md is rewritten on every edit (PRD 03 R1).
        try Data("- ask Marcus about the invoice".utf8).write(to: FileLayout.typedNotes(in: folder.url))
        // The live stream stored the first sentence, which ends in the pause at 1.96 to 2.18 s.
        try folder.append(MeetingSegment(
            channel: .me, start: 0.1, end: 2.07, text: "Good morning, this is Priya Raman.", engineID: .appleSpeech, confidence: nil))
        if tornLastLine {
            let handle = try FileHandle(forWritingTo: folder.segmentsURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(#"{"channel":"me","start":2.2,"end":5.3,"te"#.utf8))
            try handle.close()
        }
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let coordinator = MeetingCoordinator(
            store: store, engine: AppleSpeechEngine(), locale: { Locale(identifier: "en-US") },
            microphone: { TestAudioSource() }, systemAudio: nil, meetingsRoot: meetings)

        await coordinator.recoverInterruptedMeetings()

        let text = folder.readSegments().map(\.text).joined(separator: " ").lowercased()
        let recovered = Recovered(
            status: folder.readMeta()?.status,
            audioKept: FileManager.default.fileExists(atPath: folder.audio(.me).path),
            mornings: text.components(separatedBy: "morning").count - 1,
            words: ["shipped", "latency", "invoice"].filter { text.contains($0) },
            rowsMatchLines: try store.segmentRecords(of: id.uuidString).count == folder.readSegments().count,
            typedNotes: try store.noteRecord(meetingID: id.uuidString)?.body)
        return (recovered, text)
    }

    func testOlderInterruptedMeetingsFailWithAudioKept() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let meetings = root.appendingPathComponent("meetings", isDirectory: true)
        let older = try interruptedMeeting(in: meetings, startedAt: Date(timeIntervalSince1970: 1_000))
        _ = try interruptedMeeting(in: meetings, startedAt: Date(timeIntervalSince1970: 2_000))
        let store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        let engine = ScriptedEngine()
        engine.startError = TranscriptionError.speechModelNotInstalled
        let coordinator = MeetingCoordinator(
            store: store, engine: engine, locale: { Locale(identifier: "en-US") },
            microphone: { TestAudioSource() }, systemAudio: nil, meetingsRoot: meetings)

        await coordinator.recoverInterruptedMeetings()

        XCTAssertEqual(
            [older.readMeta()?.state, coordinator.state],
            [.failed(.interrupted), .failed(.transcription("Me: the on-device speech model for this language is not installed"))])
        XCTAssertTrue(FileManager.default.fileExists(atPath: older.audio(.me).path))
    }

    private struct Recovered: Equatable {
        var status: MeetingMeta.Status?
        var audioKept: Bool
        var mornings: Int
        var words: [String]
        var rowsMatchLines: Bool
        var typedNotes: String?
    }

    private func interruptedMeeting(in meetings: URL, startedAt: Date) throws -> MeetingFolder {
        let id = UUID()
        let folder = MeetingFolder(url: try FileLayout.makeMeetingFolder(id: id, now: startedAt, in: meetings))
        var meta = MeetingMeta(id: id, startedAt: startedAt, title: "t", locale: "en-US", keepAudio: false)
        meta.record(.recording)
        try folder.writeMeta(meta)
        try killedMidWrite(SayFixture("en-US").audio, cutAt: 0.5, to: folder.audio(.me))
        return folder
    }

    /// The CAF as it sits on disk while its writer is still open, cut mid-sample:
    /// what a kill leaves for a growing CAF (`CAFWriter`).
    private func killedMidWrite(_ audio: URL, cutAt fraction: Double, to url: URL) throws {
        let whole = url.deletingLastPathComponent().appendingPathComponent("whole.caf")
        let writer = try CAFWriter(url: whole, format: pcm16kMono)
        try buffers(of: audio).forEach(writer.write)
        let bytes = try Data(contentsOf: whole)
        try bytes.prefix(Int(Double(bytes.count) * fraction) | 1).write(to: url)
        writer.close()
        try FileManager.default.removeItem(at: whole)
    }
}
