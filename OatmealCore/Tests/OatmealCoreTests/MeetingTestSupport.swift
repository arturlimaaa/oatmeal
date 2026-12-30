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

/// 100 ms buffers of digital silence.
func silence(seconds: Double) -> [AVAudioPCMBuffer] {
    pcmChunks(seconds: seconds) { _ in 0 }
}

/// An engine whose streams yield what the test pushes; `startError` makes `start` throw.
final class ScriptedEngine: TranscriptionEngine, @unchecked Sendable {
    var id: EngineID { .appleSpeech }
    private let lock = NSLock()
    private var startErrorValue: Error?
    private var started: [ScriptedStream] = []
    private var batchFinalsValue: [(text: String, start: Double, end: Double)] = []
    private var finishHoldValue: Task<Void, Never>?
    private var missingModelsValue: Set<String> = []
    private var installHoldValue: Task<Void, Never>?
    private var installTailValue: Task<Void, Never>?
    private var installErrorValue: Error?
    private var feedGateValue: FeedGate?

    var startError: Error? {
        get { lock.withLock { startErrorValue } }
        set { lock.withLock { startErrorValue = newValue } }
    }

    var streams: [ScriptedStream] { lock.withLock { started } }

    /// Finals every batch stream (`partials: false`) yields as soon as it starts, in CAF time.
    var batchFinals: [(text: String, start: Double, end: Double)] {
        get { lock.withLock { batchFinalsValue } }
        set { lock.withLock { batchFinalsValue = newValue } }
    }

    /// Streams started while this is set wait for it in `finish()`, which holds the coordinator in finalizing.
    var finishHold: Task<Void, Never>? {
        get { lock.withLock { finishHoldValue } }
        set { lock.withLock { finishHoldValue = newValue } }
    }

    /// Locale identifiers whose model is not installed: `start` throws until `prepare` installs it.
    var missingModels: Set<String> {
        get { lock.withLock { missingModelsValue } }
        set { lock.withLock { missingModelsValue = newValue } }
    }

    /// `prepare` reports 50%, waits for `installHold`, reports 90%, waits for `installTail`,
    /// then installs, or throws `installError`.
    var installHold: Task<Void, Never>? {
        get { lock.withLock { installHoldValue } }
        set { lock.withLock { installHoldValue = newValue } }
    }

    var installTail: Task<Void, Never>? {
        get { lock.withLock { installTailValue } }
        set { lock.withLock { installTailValue = newValue } }
    }

    var installError: Error? {
        get { lock.withLock { installErrorValue } }
        set { lock.withLock { installErrorValue = newValue } }
    }

    /// Streams started while this is set block in `feed` until it opens.
    var feedGate: FeedGate? {
        get { lock.withLock { feedGateValue } }
        set { lock.withLock { feedGateValue = newValue } }
    }

    func assetStatus(for locale: Locale) async -> AssetStatus {
        missingModels.contains(locale.identifier) ? .needsDownload : .ready
    }

    func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        progress(0.5)
        await installHold?.value
        progress(0.9)
        await installTail?.value
        if let installError { throw installError }
        _ = lock.withLock { missingModelsValue.remove(locale.identifier) }
    }

    func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
        try lock.withLock {
            if let startErrorValue { throw startErrorValue }
            if missingModelsValue.contains(locale.identifier) { throw TranscriptionError.speechModelNotInstalled }
            let stream = ScriptedStream(locale: locale, partials: partials, finishHold: finishHoldValue, feedGate: feedGateValue)
            if !partials { batchFinalsValue.forEach { stream.yield($0.text, from: $0.start, to: $0.end) } }
            started.append(stream)
            return stream
        }
    }
}

final class ScriptedStream: TranscriptionStream, @unchecked Sendable {
    let segments: AsyncThrowingStream<Segment, Error>
    let locale: Locale
    let partials: Bool
    private let continuation: AsyncThrowingStream<Segment, Error>.Continuation
    private let finishHold: Task<Void, Never>?
    private let feedGate: FeedGate?
    private let lock = NSLock()
    private var frames = 0

    init(
        locale: Locale = Locale(identifier: "en-US"), partials: Bool = true, finishHold: Task<Void, Never>? = nil,
        feedGate: FeedGate? = nil
    ) {
        (segments, continuation) = AsyncThrowingStream.makeStream(of: Segment.self)
        self.locale = locale
        self.partials = partials
        self.finishHold = finishHold
        self.feedGate = feedGate
    }

    /// Every frame fed so far, so a test can tell that no audio was lost or fed twice.
    var framesFed: Int { lock.withLock { frames } }

    func feed(_ buffer: AVAudioPCMBuffer) {
        feedGate?.pass()
        lock.withLock { frames += Int(buffer.frameLength) }
    }

    func finish() async throws {
        await finishHold?.value
        continuation.finish()
    }
    func cancel() { continuation.finish(throwing: CancellationError()) }

    func yield(_ text: String, from start: Double, to end: Double, final isFinal: Bool = true) {
        continuation.yield(Segment(start: start, end: end, text: text, isFinal: isFinal, confidence: nil, engineID: .appleSpeech))
    }

    func fail(_ error: Error) { continuation.finish(throwing: error) }
}

/// Holds a feeding thread, such as a catch-up's, until the test opens it.
final class FeedGate: @unchecked Sendable {
    private let lock = NSLock()
    private let opened = DispatchSemaphore(value: 0)
    private var isOpen = false
    private var reachedValue = false

    /// True once a feed waits here.
    var reached: Bool { lock.withLock { reachedValue } }

    func pass() {
        let wait = lock.withLock { () -> Bool in
            reachedValue = true
            return !isOpen
        }
        guard wait else { return }
        opened.wait()
        opened.signal()
    }

    func open() {
        lock.withLock { isOpen = true }
        opened.signal()
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_792_000_000)) { current = start }

    var now: Date {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

/// A coordinator over a temporary meetings folder and database.
@MainActor
final class MeetingHarness {
    let root: URL
    let store: HistoryStore
    let clock = TestClock()
    let mic: TestAudioSource
    let coordinator: MeetingCoordinator

    init(
        engine: any TranscriptionEngine = ScriptedEngine(), mic: TestAudioSource = TestAudioSource(buffers: tone(seconds: 0.5)),
        them: (any SystemAudioMeetingCapture)? = nil, keepAudio: Bool = false, openTimeout: TimeInterval = 2,
        probe: (@MainActor () async throws -> SystemAudioProbe.Result?)? = nil,
        locale: @escaping () -> Locale = { Locale(identifier: "en-US") },
        rememberLocale: @escaping (Locale) -> Void = { _ in }, speechModels: SpeechModelInstaller? = nil
    ) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Meetings-\(UUID().uuidString)", isDirectory: true)
        store = try HistoryStore(databaseURL: root.appendingPathComponent("history.sqlite"))
        self.mic = mic
        let clock = clock
        coordinator = MeetingCoordinator(
            store: store, engine: engine, locale: locale, rememberLocale: rememberLocale, speechModels: speechModels,
            microphone: { mic }, systemAudio: them.map { them in { them } },
            meetingsRoot: root.appendingPathComponent("meetings", isDirectory: true),
            keepAudio: { keepAudio }, now: { clock.now }, openTimeout: openTimeout, systemAudioProbe: probe)
    }

    var meetingsRoot: URL { root.appendingPathComponent("meetings", isDirectory: true) }

    /// The current meeting's folder, found through its index row.
    var folder: MeetingFolder {
        get throws {
            let id = try XCTUnwrap(coordinator.meta?.id.uuidString)
            let record = try XCTUnwrap(try store.meetingRecord(id: id))
            return MeetingFolder(url: URL(fileURLWithPath: record.folder, isDirectory: true))
        }
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Polls until `condition` holds, so a test waits on the main actor without sleeping blind.
@MainActor
func eventually(timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { throw ConditionTimedOut(seconds: timeout) }
        try await Task.sleep(for: .milliseconds(10))
    }
}

struct ConditionTimedOut: Error {
    let seconds: TimeInterval
}
