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

import Combine
import XCTest
@testable import OatmealCore

/// Owner decision 44: a meeting starts in the last meeting's language, and an EN | PT switch changes it,
/// transcribing the audio so far again in the new language.
@MainActor
final class MeetingLanguageTests: XCTestCase {
    private var harnesses: [MeetingHarness] = []
    private let english = Locale(identifier: "en-US")
    private let portuguese = Locale(identifier: "pt-BR")

    override func tearDown() async throws {
        harnesses.forEach { $0.cleanUp() }
        for key in ["meetingLanguage", "dictationLanguage"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func harness(
        engine: ScriptedEngine = ScriptedEngine(), mic: TestAudioSource = TestAudioSource(buffers: tone(seconds: 0.5)),
        locale: @escaping () -> Locale = { Locale(identifier: "en-US") }, rememberLocale: @escaping (Locale) -> Void = { _ in },
        speechModels: SpeechModelInstaller? = nil
    ) throws -> MeetingHarness {
        let harness = try MeetingHarness(
            engine: engine, mic: mic, locale: locale, rememberLocale: rememberLocale, speechModels: speechModels)
        harnesses.append(harness)
        return harness
    }

    // MARK: - AC1

    /// Each choice comes back whatever the Mac's preferred languages are, so at least one differs from their pick.
    func testTheLastMeetingsLanguageWinsOverTheMacsPreferredLanguages() {
        let settings = SettingsStore()
        settings.setDictationLanguage(.englishUS)

        let started = DictationLanguage.allCases.map { language -> DictationLanguage in
            settings.setMeetingLanguage(language)
            return settings.meetingLanguage
        }

        XCTAssertEqual(started, DictationLanguage.allCases)
    }

    func testWithNoPreviousMeetingAMeetingStartsInThePrimaryDictationLanguage() {
        let settings = SettingsStore()
        UserDefaults.standard.removeObject(forKey: "meetingLanguage")

        let started = DictationLanguage.allCases.map { language -> DictationLanguage in
            settings.setDictationLanguage(language)
            return settings.meetingLanguage
        }

        XCTAssertEqual(started, DictationLanguage.allCases)
    }

    /// A meeting's language is remembered when it starts and when the switch changes it.
    func testTheNextMeetingStartsInTheLanguageTheLastOneSwitchedTo() async throws {
        var last = english
        var remembered: [String] = []
        let h = try harness(locale: { last }, rememberLocale: {
            last = $0
            remembered.append($0.identifier)
        })
        await h.coordinator.start()
        h.coordinator.switchLanguage(to: portuguese)
        await h.coordinator.stop(.manual)

        await h.coordinator.start()
        let next = h.coordinator.meta?.locale
        await h.coordinator.stop(.manual)

        XCTAssertEqual(
            Started(remembered: remembered, next: next), Started(remembered: ["en-US", "pt-BR", "pt-BR"], next: "pt-BR"))
    }

    private struct Started: Equatable {
        var remembered: [String]
        var next: String?
    }

    // MARK: - AC3

    /// The earlier lines go, and one stream in the new language hears the meeting from its first frame,
    /// the recorded part and then the live part, each frame once. Typed notes stay.
    func testASwitchReplacesEarlierLinesWithOnesInTheNewLanguage() async throws {
        let engine = ScriptedEngine()
        let mic = TestAudioSource(buffers: tone(seconds: 0.5))
        let h = try harness(engine: engine, mic: mic)
        await h.coordinator.start()
        let live = try XCTUnwrap(engine.streams.first)
        live.yield(" Hello everyone.", from: 0, to: 0.4)
        try await eventually { h.coordinator.transcript.finals.count == 1 }
        let notes = FileLayout.typedNotes(in: try h.folder.url)
        try Data("- agenda".utf8).write(to: notes)

        h.coordinator.switchLanguage(to: portuguese)
        try await eventually { engine.streams.count == 2 }
        let switched = try XCTUnwrap(engine.streams.last)
        tone(seconds: 0.3).forEach(mic.push)
        mic.drain()
        try await eventually { switched.framesFed == 12_800 }
        switched.yield(" Bom dia a todos.", from: 0, to: 0.4)
        try await eventually { h.coordinator.transcript.finals.count == 1 }
        await h.coordinator.stop(.manual)

        let id = try XCTUnwrap(h.coordinator.meta?.id.uuidString)
        XCTAssertEqual(
            Switched(
                stream: switched.locale.identifier, meeting: h.coordinator.meta?.locale, state: h.coordinator.state,
                meNotice: h.coordinator.notices[.me], lines: try h.folder.readSegments().map(\.text),
                rows: try h.store.segmentRecords(of: id).map(\.text), notes: try String(contentsOf: notes, encoding: .utf8)),
            Switched(
                stream: "pt-BR", meeting: "pt-BR", state: .done, meNotice: nil, lines: ["Bom dia a todos."],
                rows: ["Bom dia a todos."], notes: "- agenda"))
    }

    /// A stop right after a switch, before the new stream starts, transcribes the recording in the new language.
    func testAStopRightAfterASwitchTranscribesTheRecordingInTheNewLanguage() async throws {
        let engine = ScriptedEngine()
        engine.batchFinals = [(" Bom dia a todos.", 0, 0.4)]
        let h = try harness(engine: engine)
        await h.coordinator.start()
        try XCTUnwrap(engine.streams.first).yield(" Hello everyone.", from: 0, to: 0.4)
        try await eventually { h.coordinator.transcript.finals.count == 1 }

        h.coordinator.switchLanguage(to: portuguese)
        await h.coordinator.stop(.manual)

        XCTAssertEqual(
            [try h.folder.readSegments().map(\.text), engine.streams.filter { !$0.partials }.map(\.locale.identifier)],
            [["Bom dia a todos."], ["pt-BR"]])
    }

    /// The CAF holds frames the recorder has not been handed yet, and buffers arrive while the catch-up is held:
    /// the new stream still hears every frame exactly once, across the CAF, the held buffers and live audio.
    func testTheCatchUpHandsOverToLiveAudioWithEachFrameOnce() async throws {
        let engine = ScriptedEngine()
        let mic = TestAudioSource(buffers: tone(seconds: 0.5))
        let h = try harness(engine: engine, mic: mic)
        await h.coordinator.start()
        mic.drain()
        let inFlight = tone(seconds: 0.3)
        inFlight.forEach(mic.write)
        let gate = FeedGate()
        engine.feedGate = gate

        h.coordinator.switchLanguage(to: portuguese)
        try await eventually { gate.reached }
        inFlight.forEach(mic.deliver)
        tone(seconds: 0.2).forEach(mic.push)
        mic.drain()
        gate.open()
        tone(seconds: 0.1).forEach(mic.push)
        mic.drain()
        await h.coordinator.stop(.manual)

        XCTAssertEqual(engine.streams.last?.framesFed, 17_600)
    }

    private struct Switched: Equatable {
        var stream: String
        var meeting: String?
        var state: MeetingState
        /// The replaced stream's end is not a paused transcript.
        var meNotice: String?
        var lines: [String]
        var rows: [String]
        var notes: String
    }

    // MARK: - AC4

    /// The meeting records while dictation's installer downloads the model, then the queued audio is transcribed.
    func testAMissingModelInstallsAndTheQueuedAudioTranscribes() async throws {
        let engine = ScriptedEngine()
        engine.missingModels = ["en-US"]
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        engine.installHold = Task { for await _ in gate {} }
        let speechModels = SpeechModelInstaller(engine: engine)
        let h = try harness(engine: engine, speechModels: speechModels)
        await h.coordinator.start()
        try await eventually { h.coordinator.notices[.me]?.contains("50%") == true }
        let during = Installing(
            state: h.coordinator.state, streams: engine.streams.count, notice: h.coordinator.notices[.me], lines: [])

        release.finish()
        try await eventually { engine.streams.first?.framesFed == 8_000 }
        engine.streams.first?.yield(" Hello everyone.", from: 0, to: 0.4)
        try await eventually { h.coordinator.transcript.finals.count == 1 }
        await h.coordinator.stop(.manual)

        XCTAssertEqual(
            [during, Installing(
                state: h.coordinator.state, streams: engine.streams.count, notice: h.coordinator.notices[.me],
                lines: try h.folder.readSegments().map(\.text))],
            [Installing(
                state: .recording, streams: 0,
                notice: "Downloading the English (US) speech model (50%). Audio keeps recording and is transcribed once it is installed.",
                lines: []),
             Installing(state: .done, streams: 1, notice: nil, lines: ["Hello everyone."])])
    }

    /// Stopping before the model lands waits for it, then transcribes the recording instead of failing the meeting.
    func testAStopDuringTheInstallTranscribesTheRecordingOnceTheModelLands() async throws {
        let engine = ScriptedEngine()
        engine.missingModels = ["en-US"]
        engine.batchFinals = [(" Hello everyone.", 0.1, 0.4)]
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        engine.installHold = Task { for await _ in gate {} }
        let speechModels = SpeechModelInstaller(engine: engine)
        let h = try harness(engine: engine, speechModels: speechModels)
        await h.coordinator.start()
        try await eventually { h.coordinator.notices[.me] != nil }

        let stopping = Task { await h.coordinator.stop(.manual) }
        try await eventually { h.coordinator.state == .finalizing }
        release.finish()
        await stopping.value

        XCTAssertEqual(
            Installing(
                state: h.coordinator.state, streams: engine.streams.filter { !$0.partials }.count,
                notice: h.coordinator.notices[.me], lines: try h.folder.readSegments().map(\.text)),
            Installing(state: .done, streams: 1, notice: nil, lines: ["Hello everyone."]))
    }

    /// A switch away from a language whose model failed to install runs the transcript again, without the pause.
    func testASwitchAfterAFailedInstallClearsThePausedTranscript() async throws {
        let engine = ScriptedEngine()
        engine.missingModels = ["pt-BR"]
        engine.installError = CocoaError(.featureUnsupported)
        let h = try harness(engine: engine, speechModels: SpeechModelInstaller(engine: engine))
        await h.coordinator.start()
        h.coordinator.switchLanguage(to: portuguese)
        try await eventually { h.coordinator.notices[.me]?.hasPrefix("Live transcript paused") == true }

        h.coordinator.switchLanguage(to: english)
        try await eventually { engine.streams.count == 2 && engine.streams[1].framesFed > 0 }

        XCTAssertEqual(
            Resumed(notice: h.coordinator.notices[.me], status: h.coordinator.meta?.meStatus, stored: try h.folder.readMeta()?.meStatus),
            Resumed(notice: nil, status: .ok, stored: .ok))
    }

    /// Switching back while a download runs, then that download failing, leaves no failure from the abandoned language.
    func testADownloadThatFailsAfterSwitchingBackPausesNothing() async throws {
        let engine = ScriptedEngine()
        engine.missingModels = ["pt-BR"]
        engine.installError = CocoaError(.featureUnsupported)
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        engine.installHold = Task { for await _ in gate {} }
        let h = try harness(engine: engine, speechModels: SpeechModelInstaller(engine: engine))
        var paused: [String] = []
        let watch = h.coordinator.$notices.sink { paused += $0.values.filter { $0.hasPrefix("Live transcript paused") } }
        defer { watch.cancel() }
        await h.coordinator.start()
        h.coordinator.switchLanguage(to: portuguese)
        try await eventually { h.coordinator.notices[.me]?.hasPrefix("Downloading") == true }
        h.coordinator.switchLanguage(to: english)

        release.finish()
        try await eventually { engine.streams.count == 2 && engine.streams[1].framesFed > 0 }

        XCTAssertEqual(
            Resumed(paused: paused, notice: h.coordinator.notices[.me], status: h.coordinator.meta?.meStatus,
                    stored: try h.folder.readMeta()?.meStatus),
            Resumed(paused: [], notice: nil, status: .ok, stored: .ok))
    }

    private struct Resumed: Equatable {
        var paused: [String] = []
        var notice: String?
        var status: ChannelStatus?
        var stored: ChannelStatus?
    }

    /// The download's progress never covers another Me banner, such as the mic stopping mid-download.
    func testADownloadNeverCoversTheMicStoppedBanner() async throws {
        let engine = ScriptedEngine()
        engine.missingModels = ["en-US"]
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        engine.installHold = Task { for await _ in gate {} }
        let (tail, finish) = AsyncStream.makeStream(of: Void.self)
        engine.installTail = Task { for await _ in tail {} }
        let speechModels = SpeechModelInstaller(engine: engine)
        let mic = TestAudioSource(buffers: tone(seconds: 0.5))
        let h = try harness(engine: engine, mic: mic, speechModels: speechModels)
        await h.coordinator.start()
        try await eventually { h.coordinator.notices[.me]?.contains("50%") == true }
        mic.onEngineDied?("Mic disconnected")
        try await eventually { h.coordinator.notices[.me]?.hasPrefix("Microphone stopped") == true }

        release.finish()
        try await eventually { speechModels.states["en-US"] == .installing(0.9) }
        let during = h.coordinator.notices[.me]
        finish.finish()
        try await eventually { engine.streams.first.map { $0.framesFed > 0 } == true }

        let stopped = "Microphone stopped: Mic disconnected. Audio up to here is kept."
        XCTAssertEqual([during, h.coordinator.notices[.me]], [stopped, stopped])
    }

    private struct Installing: Equatable {
        var state: MeetingState
        var streams: Int
        var notice: String?
        var lines: [String]
    }

    // MARK: - AC5

    func testRetryTranscribesInTheMeetingsLanguageNotTheNextMeetingsOne() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine, locale: { Locale(identifier: "en-US") })
        await h.coordinator.start()
        h.coordinator.switchLanguage(to: portuguese)
        try await eventually { engine.streams.count == 2 }
        engine.startError = TranscriptionError.speechLocaleUnsupported
        engine.streams.last?.fail(CocoaError(.featureUnsupported))
        await h.coordinator.stop(.manual)
        let stopped = h.coordinator.state
        engine.startError = nil
        engine.batchFinals = [(" Bom dia.", 0.1, 0.4)]

        await h.coordinator.retry()

        XCTAssertEqual(
            Retried(
                stopped: stopped, retried: h.coordinator.state, locale: engine.streams.last?.locale.identifier,
                partials: engine.streams.last?.partials),
            Retried(
                stopped: .failed(.transcription("Me: this Mac can't transcribe this language on device")), retried: .done,
                locale: "pt-BR", partials: false))
    }

    private struct Retried: Equatable {
        var stopped: MeetingState
        var retried: MeetingState
        var locale: String?
        var partials: Bool?
    }

    func testLaunchRecoveryTranscribesInTheMeetingsLanguage() async throws {
        let engine = ScriptedEngine()
        engine.batchFinals = [(" Bom dia.", 0.1, 0.4)]
        let h = try harness(engine: engine, locale: { Locale(identifier: "en-US") })
        let id = UUID()
        let folder = MeetingFolder(url: try FileLayout.makeMeetingFolder(id: id, in: h.meetingsRoot))
        var meta = MeetingMeta(id: id, startedAt: Date(), title: "Daily", locale: "pt-BR", keepAudio: false)
        meta.record(.recording)
        try folder.writeMeta(meta)
        let writer = try CAFWriter(url: folder.audio(.me), format: pcm16kMono)
        try tone(seconds: 0.5).forEach(writer.write)
        writer.close()

        await h.coordinator.recoverInterruptedMeetings()

        XCTAssertEqual(
            [engine.streams.map(\.locale.identifier), folder.readSegments().map(\.text)], [["pt-BR"], ["Bom dia."]])
    }
}
