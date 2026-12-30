// Copyright 2026 Google LLC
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
// Modified by Artur Lima for Oatmeal, 2026.

import AVFoundation
import XCTest
@testable import OatmealCore

@MainActor
final class DictationCoordinatorTests: XCTestCase {

    // MARK: Fakes

    final class FakeCapture: AudioCapturing, AudioBufferSource {
        var onLevel: ((Float) -> Void)?
        var onDeviceChange: ((String) -> Void)?
        var onWriteFailure: (() -> Void)?
        var onEngineDied: ((String) -> Void)?
        var startError: Error?
        var result = AudioCaptureResult(framesWritten: 16_000, durationSeconds: 1.0)
        private(set) var started = false
        private(set) var stopCount = 0

        /// A test delivers capture buffers with `buffers.send`.
        let buffers = BufferFanOut()

        func addBufferSubscriber(_ onBuffer: @escaping (AVAudioPCMBuffer, UInt64) -> Void) -> UUID {
            buffers.add(onBuffer)
        }

        func removeBufferSubscriber(_ id: UUID) { buffers.remove(id) }

        func start(writingTo url: URL) throws {
            if let startError { throw startError }
            started = true
        }
        /// Lets a test advance the injected clock DURING audio finalize, which
        /// is the window that separates key-up from transcription start.
        var onStop: (() -> Void)?
        /// Keeps `stop()` busy, like a real engine draining its tail, until the test
        /// finishes the stream this task drains.
        var stopHold: Task<Void, Never>?
        func stop() async -> AudioCaptureResult {
            stopCount += 1
            onStop?()
            await stopHold?.value
            return result
        }
    }

    struct FakeTranscription: TranscriptionServicing {
        var result: Result<TranscriptionResult, TranscriptionError> =
            .success(TranscriptionResult(rawTranscript: "raw", cleanedTranscript: "clean",
                                         modelID: "test", providerID: .gemini))
        /// Adds latency only. A test that must act mid-flight uses `hold`, which no load can outrun.
        var delayNanos: UInt64 = 0
        /// Keeps the round-trip in flight until the test finishes the stream this task drains.
        var hold: Task<Void, Never>?
        func transcribe(audioURL: URL, durationSeconds: Double, context: DictationContext) async throws -> TranscriptionResult {
            await hold?.value
            if delayNanos > 0 {
                try? await Task.sleep(nanoseconds: delayNanos)
            }
            switch result {
            case .success(let r): return r
            case .failure(let e): throw e
            }
        }
    }

    final class FakeInserter: TextInserting {
        var outcome: InsertionOutcome = .inserted
        private(set) var insertedText: String?
        func insert(_ text: String, context: DictationContext) async -> InsertionOutcome {
            insertedText = text
            return outcome
        }
    }

    private var capture: FakeCapture!
    private var inserter: FakeInserter!
    private var fakeNow = Date()
    private var sandbox: URL!

    override func setUp() {
        super.setUp()
        // Never touch the user's real recordings from tests.
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("gt-tests-\(UUID().uuidString)", isDirectory: true)
        FileLayout.overrideRoot = sandbox
    }

    override func tearDown() {
        FileLayout.overrideRoot = nil
        if let sandbox {
            try? FileManager.default.removeItem(at: sandbox)
        }
        super.tearDown()
    }

    private func makeCoordinator(
        transcription: TranscriptionServicing = FakeTranscription(),
        engine: (any TranscriptionEngine)? = nil,
        language: @escaping @MainActor (HotkeyRole) -> DictationLanguage = { _ in .englishUS },
        dictionary: @escaping @Sendable (String) -> String = { $0 },
        noiseHandling: Bool = false,
        secureInput: Bool = false
    ) -> DictationCoordinator {
        capture = FakeCapture()
        inserter = FakeInserter()
        fakeNow = Date()
        let coordinator = DictationCoordinator(
            audioFactory: { [capture] in capture! },
            transcription: transcription,
            insertion: inserter,
            streamingEngine: { engine },
            language: language,
            dictionary: dictionary,
            now: { [weak self] in self?.fakeNow ?? Date() },
            // Explicit, never read from UserDefaults: a developer with the
            // experiment switched on must not get different test results.
            noiseHandlingEnabled: { noiseHandling },
            // Never read the host's real secure-input state: it is system-wide,
            // and a stuck loginwindow or Terminal's Secure Keyboard Entry would
            // fail every begin-a-session test for reasons unrelated to the code.
            secureInputActive: { secureInput }
        )
        lastCoordinator = coordinator
        return coordinator
    }

    private var lastCoordinator: DictationCoordinator?

    /// Drain the deferred engine start (begin queues it one main-actor tick out
    /// so the pill can paint before the engine blocks — the latency fix).
    private func pump() async {
        for _ in 0..<8 { await Task.yield() }
    }

    private func settle() async {
        // Drain the finalize Task chain — poll for a terminal state rather than a
        // fixed yield count (which flaked under cold-start scheduling variance).
        for _ in 0..<200 {
            if lastCoordinator?.state.isTerminal ?? true { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    // MARK: Tests

    /// Releasing the key mid-word must not clip the ending: capture carries
    /// past key-up while speech is still present, then stops once it's quiet.
    func testStillSpeakingAtKeyUpCarriesCapture() async {
        let c = makeCoordinator()
        c.handle(.begin)
        await pump()
        capture.onLevel?(0.6) // mid-word at the moment of release
        await pump()
        c.handle(.finalize)
        await pump()
        XCTAssertEqual(capture.stopCount, 0, "still talking — the mic stays open")
        capture.onLevel?(0.0) // they finish
        await settle()
        XCTAssertEqual(capture.stopCount, 1)
        XCTAssertEqual(c.state, .done(.inserted))
    }

    /// The common case pays nothing: a quiet release stops immediately.
    func testQuietReleaseStopsImmediately() async {
        let c = makeCoordinator()
        c.handle(.begin)
        await pump()
        capture.onLevel?(0.01)
        await pump()
        c.handle(.finalize)
        await pump()
        XCTAssertEqual(capture.stopCount, 1, "already quiet — no carry-over latency")
    }

    /// pipelineSeconds is documented as key-up to terminal state, and M4 will be
    /// judged against it. It must therefore start at key-up and include audio
    /// finalize, not start after finalize returns.
    ///
    /// The 100s of recording is what makes this test discriminating: it moves
    /// the injected clock away from wall-clock, so a stray `Date()` anywhere in
    /// the span reports ~103s instead of the 3s that actually elapsed.
    func testPipelineSecondsMeasuresFromKeyUp() async {
        let c = makeCoordinator()
        var lastMeta: SessionMeta?
        c.onSessionUpdate = { meta, _ in lastMeta = meta }
        c.handle(.begin)
        await pump()
        fakeNow = fakeNow.addingTimeInterval(100)
        capture.onStop = { [weak self] in
            guard let self else { return }
            self.fakeNow = self.fakeNow.addingTimeInterval(3)
        }

        c.handle(.finalize)
        await settle()

        XCTAssertEqual(lastMeta?.pipelineSeconds ?? 0, 3, accuracy: 0.1)
    }

    func testHappyPathInserts() async {
        let c = makeCoordinator()
        c.handle(.begin)
        await pump()
        XCTAssertEqual(c.state, .recording(locked: false))
        XCTAssertTrue(capture.started)

        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .done(.inserted))
        XCTAssertEqual(inserter.insertedText, "clean")
        XCTAssertEqual(c.lastResult, "clean")
    }

    func testLockInMarksHandsFree() async {
        let c = makeCoordinator()
        c.handle(.begin)
        c.handle(.lockIn) // arrives during warming — latched, applied on engineStarted
        await pump()
        XCTAssertEqual(c.state, .recording(locked: true))
    }

    func testZeroFramesOnRealHoldIsNoAudioFailure() async {
        let c = makeCoordinator()
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 0, durationSeconds: 0)
        fakeNow += 2.0 // a deliberate 2s hold with zero buffers = engine race (F21)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .failed(.noAudio))
        XCTAssertNil(inserter.insertedText)
    }

    func testZeroFramesOnQuickBlipIsSilent() async {
        let c = makeCoordinator()
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 0, durationSeconds: 0)
        c.handle(.finalize) // released almost immediately — first buffer never landed
        await settle()
        XCTAssertEqual(c.state, .done(.silent), "an accidental blip is not a mic failure")
    }

    // Storage policy: what History doesn't show, we don't store.

    func testSilentSessionDiscardsArtifacts() async {
        let c = makeCoordinator()
        var discarded: UUID?
        c.onSessionDiscard = { discarded = $0 }
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 3_000, durationSeconds: 0.19)
        fakeNow += 2.0
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .done(.silent))
        XCTAssertNotNil(discarded, "micro-clip artifacts must be discarded")
    }

    func testShortCancelDiscardsButLongCancelKeeps() async throws {
        let c = makeCoordinator()
        var discarded: UUID?
        c.onSessionDiscard = { discarded = $0 }
        var lastMeta: SessionMeta?
        c.onSessionUpdate = { meta, _ in lastMeta = meta }
        // Short cancel → discard.
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 16_000, durationSeconds: 1.0)
        c.handle(.cancel)
        try await waitUntil { discarded != nil } // keep or discard waits for the off-main stop
        XCTAssertNotNil(discarded, "1s cancel leaves no trace")
        // Long cancel → kept (recoverable from History).
        discarded = nil
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 16_000 * 60, durationSeconds: 60)
        c.handle(.cancel)
        try await waitUntil { lastMeta?.status == .cancelled }
        XCTAssertEqual("\(lastMeta?.status.rawValue ?? "nil") discarded=\(discarded != nil)", "cancelled discarded=false",
                       "a 60s cancelled recording stays recoverable")
    }

    func testMicroClipNeverUploads() async {
        var t = FakeTranscription()
        t.result = .failure(.network("should never be called")) // upload would fail loudly
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 3_000, durationSeconds: 0.19)
        fakeNow += 2.0
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .done(.silent), "0.19s can't contain a word — classified locally")
    }

    func testEngineStartFailureNamesTheMissingMic() async {
        let c = makeCoordinator()
        capture.startError = AudioCaptureEngine.CaptureError.noInputDevice
        var discarded: UUID?
        c.onSessionDiscard = { discarded = $0 }
        c.handle(.begin)
        await pump()
        // Honest taxonomy: no input device ≠ "mic didn't start"; and zero frames
        // means nothing storable — no dead-end Failed row (production pass 2).
        XCTAssertEqual(c.state, .failed(.noMicrophone))
        XCTAssertNotNil(discarded)
    }

    func testTranscriptionAuthFailure() async {
        var t = FakeTranscription()
        t.result = .failure(.auth)
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .failed(.auth))
    }

    // Production pass 2 P0: Esc during transcription must honor the keep rule
    // using the PERSISTED duration — capture is gone by then, and reading 0
    // destroyed recordings of any length.

    func testEscDuringTranscribingKeepsLongRecording() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var t = FakeTranscription()
        t.hold = Task { for await _ in gate {} } // still in flight when cancel lands
        let c = makeCoordinator(transcription: t)
        capture.result = AudioCaptureResult(framesWritten: 16_000 * 60, durationSeconds: 60)
        var discarded: UUID?
        c.onSessionDiscard = { discarded = $0 }
        var lastMeta: SessionMeta?
        c.onSessionUpdate = { meta, _ in lastMeta = meta }

        c.handle(.begin)
        c.handle(.finalize)
        try await waitUntil { c.state == .transcribing }
        XCTAssertEqual(c.state, .transcribing)
        c.handle(.cancel)

        XCTAssertEqual(c.state, .cancelled)
        XCTAssertNil(discarded, "a 60s recording must survive an in-flight Esc")
        XCTAssertEqual(lastMeta?.status, .cancelled)
        XCTAssertEqual(lastMeta?.audioDurationSeconds, 60)
    }

    func testEscDuringTranscribingStillDiscardsShortRecording() async throws {
        var t = FakeTranscription()
        t.delayNanos = 2_000_000_000
        let c = makeCoordinator(transcription: t)
        capture.result = AudioCaptureResult(framesWritten: 16_000 * 3, durationSeconds: 3)
        var discarded: UUID?
        c.onSessionDiscard = { discarded = $0 }

        c.handle(.begin)
        c.handle(.finalize)
        c.handle(.cancel)
        try await waitUntil { discarded != nil } // capture is still stopping: keep or discard waits for its duration

        XCTAssertEqual(c.state, .cancelled)
        XCTAssertNotNil(discarded, "a 3s deliberate cancel still discards")
    }

    // Production pass 2 P0: a second finalize while in flight must be a pure
    // no-op — it used to stop capture again and clobber meta to failed/no_audio.

    func testSecondFinalizeWhileInFlightIsIgnored() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        var t = FakeTranscription()
        t.hold = Task { for await _ in gate {} }
        let c = makeCoordinator(transcription: t)
        var statuses: [SessionMeta.Status] = []
        c.onSessionUpdate = { meta, _ in statuses.append(meta.status) }

        c.handle(.begin)
        c.handle(.finalize)
        try await waitUntil { c.state == .transcribing }
        XCTAssertEqual(c.state, .transcribing)
        c.handle(.finalize) // pill Stop double-click / second oatmeal://stop
        XCTAssertEqual(c.state, .transcribing)
        await pump()
        XCTAssertEqual(capture.stopCount, 1, "second finalize must not stop capture again")

        release.finish()
        await settle()
        XCTAssertEqual(c.state, .done(.inserted))
        XCTAssertFalse(statuses.contains(.failed), "no false Failed row from the double stop")
    }

    // Production pass 2 P0: a rolled fn+letter chord during a hands-free session
    // must STOP it (the fn press is a stop gesture), never silently destroy it.

    func testAccidentalChordFinalizesHandsFreeSession() async {
        let c = makeCoordinator()
        c.handle(.begin)
        c.handle(.lockIn)
        await pump()
        XCTAssertEqual(c.state, .recording(locked: true))
        c.handle(.abortAccidental)
        await settle()
        XCTAssertEqual(c.state, .done(.inserted), "chord acts as stop — words land")
    }

    func testAccidentalChordStillCancelsOwnYoungSession() async {
        let c = makeCoordinator()
        c.handle(.begin)
        await pump()
        XCTAssertEqual(c.state, .recording(locked: false))
        c.handle(.abortAccidental)
        XCTAssertEqual(c.state, .cancelled)
    }

    func testAccidentalChordIgnoredWhileInFlight() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        var t = FakeTranscription()
        t.hold = Task { for await _ in gate {} }
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        c.handle(.finalize)
        c.handle(.abortAccidental)
        try await waitUntil { c.state == .transcribing } // capture teardown (tail drain) completes off the main path
        XCTAssertEqual(c.state, .transcribing, "transcript is sacred")
        release.finish()
        await settle()
        XCTAssertEqual(c.state, .done(.inserted))
    }

    /// Esc while the first dictation's capture is
    /// still stopping, then a new press. The old stop must not finish the new one.
    func testCancelledFinalizeLeavesTheNextSessionAlone() async throws {
        let c = makeCoordinator()
        var discarded: UUID?
        c.onSessionDiscard = { discarded = $0 }
        c.handle(.begin)
        await pump()
        let (gate, release) = AsyncStream<Void>.makeStream()
        capture.stopHold = Task { for await _ in gate {} }
        c.handle(.finalize)
        await pump()
        c.handle(.cancel)
        c.handle(.begin)
        await pump()
        let folder = try XCTUnwrap(c.activeSessionFolder)

        release.finish()
        try await waitUntil { discarded != nil } // the old stop landed and discarded its 1 s recording

        XCTAssertEqual(
            "\(c.state) inserted=\(inserter.insertedText ?? "nil") meta=\(SessionMeta.read(from: folder)?.status.rawValue ?? "missing") discarded=\(discarded != nil)",
            "recording(locked: false) inserted=nil meta=recording discarded=true")
    }

    /// The same race through Esc while recording: the cancel's teardown must
    /// discard its own short recording, not the next one's.
    func testCancelledRecordingLeavesTheNextSessionAlone() async throws {
        let c = makeCoordinator()
        c.handle(.begin)
        await pump()
        let first = try XCTUnwrap(c.activeSessionFolder)
        let (gate, release) = AsyncStream<Void>.makeStream()
        capture.stopHold = Task { for await _ in gate {} }
        c.handle(.cancel)
        c.handle(.begin)
        await pump()
        let second = try XCTUnwrap(c.activeSessionFolder)

        let exists = { (folder: URL) in FileManager.default.fileExists(atPath: folder.path) }
        release.finish()
        try await waitUntil { !exists(first) } // the old stop landed
        XCTAssertEqual(
            "first=\(exists(first)) second=\(exists(second)) active=\(c.activeSessionFolder == second) \(c.state)",
            "first=false second=true active=true recording(locked: false)")
    }

    /// Esc while capture is still stopping knew no
    /// duration yet, read 0, and deleted a recording long enough to keep.
    func testEscWhileFinalizingKeepsALongRecording() async throws {
        let c = makeCoordinator()
        var lastMeta: SessionMeta?
        c.onSessionUpdate = { meta, _ in lastMeta = meta }
        c.handle(.begin)
        await pump()
        let folder = try XCTUnwrap(c.activeSessionFolder)
        capture.result = AudioCaptureResult(framesWritten: 192_000, durationSeconds: 12)
        let (gate, release) = AsyncStream<Void>.makeStream()
        capture.stopHold = Task { for await _ in gate {} }
        c.handle(.finalize)
        await pump()

        c.handle(.cancel)
        release.finish()
        try await waitUntil { lastMeta?.status == .cancelled } // the stop landed and completed the cancel

        XCTAssertEqual(
            "kept=\(FileManager.default.fileExists(atPath: folder.path)) \(lastMeta?.status.rawValue ?? "nil") \(lastMeta?.audioDurationSeconds ?? 0)s",
            "kept=true cancelled 12.0s")
    }

    /// Each dictation gets its own capture, so a stopping one can still call back
    /// after the next press.
    private func makeCoordinator(captures: [FakeCapture]) -> DictationCoordinator {
        var pending = captures
        inserter = FakeInserter()
        return DictationCoordinator(
            audioFactory: { pending.removeFirst() },
            transcription: FakeTranscription(),
            insertion: inserter,
            noiseHandlingEnabled: { false },
            secureInputActive: { false })
    }

    func testAStoppingCapturesCallbacksLeaveTheNextSessionAlone() async {
        let first = FakeCapture()
        let second = FakeCapture()
        let c = makeCoordinator(captures: [first, second])
        c.handle(.begin)
        await pump()
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        first.stopHold = Task { for await _ in gate {} }
        c.handle(.cancel)
        c.handle(.begin)
        await pump()

        first.onLevel?(0.9)
        first.onDeviceChange?("AirPods connected")
        first.onWriteFailure?()
        first.onEngineDied?("Microphone disconnected")
        await pump()

        XCTAssertEqual("\(c.state) level=\(c.micLevel) hint=\(c.coachingHint ?? "nil")",
                       "recording(locked: false) level=0.0 hint=nil")
    }

    /// The trailing-speech watcher replaces the level callback, so it needs the same check.
    func testAStoppingCapturesTrailingLevelsLeaveTheNextSessionAlone() async {
        let first = FakeCapture()
        let second = FakeCapture()
        let c = makeCoordinator(captures: [first, second])
        c.handle(.begin)
        await pump()
        first.onLevel?(0.6)
        await pump()
        c.handle(.finalize) // still talking: the trailing watcher takes over first's levels
        await pump()
        c.handle(.cancel)
        c.handle(.begin)
        await pump()
        second.onLevel?(0.01)
        await pump()

        first.onLevel?(0.9)
        await pump()
        c.handle(.finalize)
        await pump()

        XCTAssertEqual(second.stopCount, 1, "a quiet release stops at once; the old capture's level must not hold the mic open")
    }

    func testCancelStopsCapture() async {
        let c = makeCoordinator()
        c.handle(.begin)
        c.handle(.cancel)
        XCTAssertEqual(c.state, .cancelled, "feedback is immediate, teardown is not")
        await pump()
        XCTAssertEqual(capture.stopCount, 1)
        XCTAssertNil(inserter.insertedText)
    }

    /// Hold, tap Space, let go, then Esc: the tap sends begin, lockIn, cancel (EventTapEngineTests).
    func testEscAfterTheSpaceLockInsertsNothing() async {
        let c = makeCoordinator()
        c.handle(.begin)
        c.handle(.lockIn)
        await pump()
        let locked = c.state

        c.handle(.cancel)
        await settle()

        XCTAssertEqual("\(locked) \(c.state) inserted=\(inserter.insertedText ?? "nil")",
                       "recording(locked: true) cancelled inserted=nil")
    }

    func testShortTapHintSetsCoaching() {
        let c = makeCoordinator()
        c.handle(.begin)
        c.handle(.shortTapHint)
        XCTAssertEqual(c.state, .cancelled)
        XCTAssertEqual(c.coachingHint, "Hold to talk · tap Space while holding for hands-free")
    }

    // A quick tap must never destroy an in-flight session.

    func testTapDuringTranscriptionDoesNotCancelIt() async {
        var t = FakeTranscription()
        t.delayNanos = 60_000_000 // 60ms in flight
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        c.handle(.finalize)
        // The phantom tap lands while the transcript is in flight:
        c.handle(.begin)        // ignored (session active)
        c.handle(.shortTapHint) // must NOT cancel
        await settle()
        XCTAssertEqual(c.state, .done(.inserted), "the in-flight transcript is sacred")
        XCTAssertEqual(inserter.insertedText, "clean")
    }

    func testTapStopsUIStartedHandsFree() async {
        let c = makeCoordinator()
        c.handle(.begin)
        c.handle(.lockIn) // UI-started hands-free (dot/menu)
        await pump()      // engine comes up, latched lock applies
        c.handle(.shortTapHint) // natural quick tap = stop
        await settle()
        XCTAssertEqual(c.state, .done(.inserted), "a tap finalizes hands-free instead of cancelling it")
    }

    func testCancelDuringInsertingRejectedCleanly() async {
        let c = makeCoordinator()
        c.handle(.begin)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .done(.inserted))
        // A stray cancel after completion must not corrupt anything.
        c.handle(.cancel)
        XCTAssertEqual(c.state, .done(.inserted))
    }

    // Permanent API failures are terminal, not retryable-forever.

    func testBadRequestSurfacesAsItsOwnFailure() async {
        var t = FakeTranscription()
        t.result = .failure(.badRequest("malformed request"))
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        c.handle(.finalize)
        await settle()
        // Surfaced as its own failure now — not buried under .validation.
        XCTAssertEqual(c.state, .failed(.badRequest))
    }

    /// The selected on-device engine is not ready: the pill names why, and
    /// nothing falls back to cloud (architecture doc section 9).
    func testMissingSpeechModelSurfacesAsItsOwnFailure() async {
        var t = FakeTranscription()
        t.result = .failure(.speechModelNotInstalled)
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .failed(.speechModelNotInstalled))
    }

    func testUnsupportedSpeechLocaleSurfacesAsItsOwnFailure() async {
        var t = FakeTranscription()
        t.result = .failure(.speechLocaleUnsupported)
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .failed(.speechLocaleUnsupported))
    }

    // Silence is judged by audio energy, not duration (F9a vs F9b — dogfood bug).

    func testQuietLongHoldIsNoSpeechNotFailed() async {
        var t = FakeTranscription()
        t.result = .failure(.emptyTranscript)
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 48_000, durationSeconds: 3.0, peakLevel: 0.01)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .done(.silent), "a quiet 3s hold is 'no speech', never Failed")
    }

    func testLoudShortUtteranceWithEmptyTranscriptIsAFailure() async {
        // A loud 1s "Hi!" that comes back empty is a dropped transcript.
        var t = FakeTranscription()
        t.result = .failure(.emptyTranscript)
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 16_000, durationSeconds: 1.0, peakLevel: 0.6)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .failed(.validation), "speech energy + no transcript = retryable failure")
    }

    func testEmptyTranscriptWithSpeechEnergyIsARealFailure() async {
        var t = FakeTranscription()
        t.result = .failure(.emptyTranscript)
        let c = makeCoordinator(transcription: t)
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 48_000, durationSeconds: 3.0, peakLevel: 0.5)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .failed(.validation), "speech energy + no transcript = retryable failure")
    }

    /// The shelf reads the code this failure stores.
    func testEmptyTranscriptWithSpeechEnergyLandsInHistoryAsNoSpeech() async {
        var t = FakeTranscription()
        t.result = .failure(.emptyTranscript)
        let c = makeCoordinator(transcription: t)
        var row: DictationRecord?
        c.onSessionUpdate = { row = DictationRecord(meta: $0, folder: $1) }
        c.handle(.begin)
        capture.result = AudioCaptureResult(framesWritten: 48_000, durationSeconds: 3.0, peakLevel: 0.5)
        c.handle(.finalize)
        await settle()

        XCTAssertEqual(row?.attentionTitle, "No speech heard")
    }

    func testClipboardFallbackOutcome() async {
        let c = makeCoordinator()
        c.handle(.begin)
        inserter.outcome = .fellBackToClipboard
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .done(.copiedToClipboard))
    }

    func testBeginWhileActiveIsIgnored() {
        let c = makeCoordinator()
        c.handle(.begin)
        let stateBefore = c.state
        c.handle(.begin)
        XCTAssertEqual(c.state, stateBefore)
    }

    func testNewSessionAfterCompletion() async {
        let c = makeCoordinator()
        c.handle(.begin)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .done(.inserted))
        // FakeCapture is reused by the factory; reset its state via a new begin.
        c.handle(.begin)
        await pump()
        XCTAssertEqual(c.state, .recording(locked: false))
    }
}


// MARK: - Noise-aware energy gates

@MainActor
extension DictationCoordinatorTests {

    /// Feed the level stream a room, plus enough separation for the session to
    /// have earned a relative judgement.
    private func hearRoom(_ level: Float, samples: Int = 12, speech: Float? = nil) async {
        for _ in 0..<samples { capture.onLevel?(level) }
        if let speech { capture.onLevel?(speech) }
        await pump()
        capture.onLevel?(level) // the room is what's playing at the moment of release
        await pump()
    }

    /// The guarantee that makes the experiment safe to ship: with the flag off,
    /// a loud room behaves exactly as it does in the shipped build — the trailing
    /// loop reads room tone as speech and keeps the mic open.
    func testFlagOffBehavesExactlyAsToday() async {
        let c = makeCoordinator(noiseHandling: false)
        c.handle(.begin)
        await pump()
        await hearRoom(0.15, speech: 0.9)
        c.handle(.finalize)
        await pump()
        XCTAssertEqual(capture.stopCount, 0, "today, room tone alone holds the mic open past key-up")
        capture.onLevel?(0.0)
        await settle()
        XCTAssertEqual(capture.stopCount, 1)
    }

    /// The fix: the same room, the same levels, but judged against the room
    /// rather than a constant — so releasing the key in a café stops the mic
    /// instead of burning the full 1.5s cap on babble.
    func testNoisyRoomTrailingCaptureStopsEarly() async {
        let c = makeCoordinator(noiseHandling: true)
        c.handle(.begin)
        await pump()
        await hearRoom(0.15, speech: 0.9)
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(capture.stopCount, 1, "room tone is not speech once we know what the room sounds like")
    }

    /// The trust gate. A session that never showed speech clearly above the room
    /// has not earned a relative judgement, so we keep today's behaviour and pay
    /// the cap rather than risk clipping a word.
    func testNoisyRoomWithoutSeparationStillRunsToCap() async {
        let c = makeCoordinator(noiseHandling: true)
        c.handle(.begin)
        await pump()
        await hearRoom(0.15) // no loud speech: separation never reached 12dB
        c.handle(.finalize)
        await pump()
        XCTAssertEqual(capture.stopCount, 0, "without proven separation the energy signal is not trusted")
        capture.onLevel?(0.0)
        await settle()
        XCTAssertEqual(capture.stopCount, 1)
    }

    /// Strictly safer, and unflagged: a quiet absolute peak that nonetheless rose
    /// far above a very quiet room is someone speaking softly, not a dead mic.
    /// This clause may only ever PREVENT a discard.
    func testQuietSpeechAboveAQuietRoomIsNotDiscarded() async {
        let c = makeCoordinator(noiseHandling: false)
        var discarded: [UUID] = []
        c.onSessionDiscard = { discarded.append($0) }
        capture.result = AudioCaptureResult(
            framesWritten: 16_000, durationSeconds: 1.0, peakLevel: 0.03
        )
        c.handle(.begin)
        await pump()
        for _ in 0..<12 { capture.onLevel?(0.005) }
        capture.onLevel?(0.03)
        await pump()
        capture.onLevel?(0.005)
        await pump()
        c.handle(.finalize)
        await settle()
        XCTAssertTrue(discarded.isEmpty, "24dB above the room is speech, whatever the absolute peak says")
        XCTAssertEqual(c.state, .done(.inserted))
    }

    /// Nothing measured the loudness at all ⇒ upload. A wasted round-trip costs a
    /// fraction of a cent; a discarded session costs the words.
    func testUnmeasuredPeakIsTreatedAsSpeech() async {
        let c = makeCoordinator(noiseHandling: false)
        var discarded: [UUID] = []
        c.onSessionDiscard = { discarded.append($0) }
        capture.result = AudioCaptureResult(
            framesWritten: 16_000, durationSeconds: 1.0,
            peakLevel: 0, writtenPeakLevel: 0, peakIsTrustworthy: false
        )
        c.handle(.begin)
        await pump()
        c.handle(.finalize)
        await settle()
        XCTAssertTrue(discarded.isEmpty, "unknown loudness must never be read as silence")
        XCTAssertEqual(c.state, .done(.inserted))
    }

    /// An empty transcript in a loud room is not a failure — and the recording is
    /// KEPT, because a high absolute peak means the judgement could be wrong and
    /// Retry has to still exist when it is.
    func testEmptyTranscriptInLoudRoomIsSilentButKeepsTheRecording() async {
        var transcription = FakeTranscription()
        transcription.result = .failure(.emptyTranscript)
        let c = makeCoordinator(transcription: transcription, noiseHandling: true)
        var discarded: [UUID] = []
        var updates: [SessionMeta] = []
        c.onSessionDiscard = { discarded.append($0) }
        c.onSessionUpdate = { meta, _ in updates.append(meta) }
        capture.result = AudioCaptureResult(
            framesWritten: 16_000, durationSeconds: 1.0, peakLevel: 0.5
        )
        c.handle(.begin)
        await pump()
        for _ in 0..<12 { capture.onLevel?(0.4) }
        capture.onLevel?(0.5)
        await pump()
        capture.onLevel?(0.0) // quiet release so no trailing capture
        await pump()
        c.handle(.finalize)
        await settle()
        XCTAssertEqual(c.state, .done(.silent), "the model is right: there was no speech above that room")
        XCTAssertEqual(c.lastSilenceReason, .tooNoisy)
        XCTAssertTrue(discarded.isEmpty, "keep the audio — Retry must remain possible")

        // Asserting the discard did NOT happen is only half the promise. The pill
        // says "saved to History", so the row must actually be REACHABLE: .silent
        // is excluded by HistoryStore's visible filter AND is purge-eligible in
        // RetentionPolicy, so writing it would delete the audio behind a message
        // claiming we kept it.
        let meta = try! XCTUnwrap(updates.last, "a row must be written at all")
        XCTAssertEqual(meta.status, .failed, ".silent rows are invisible in History and get purged")
        XCTAssertEqual(meta.errorCode, "tooNoisy")
    }

    /// With the flag off, that same empty transcript stays a real failure — the
    /// experiment is the only thing that changes the classification.
    func testEmptyTranscriptInLoudRoomStillFailsWithFlagOff() async {
        var transcription = FakeTranscription()
        transcription.result = .failure(.emptyTranscript)
        let c = makeCoordinator(transcription: transcription, noiseHandling: false)
        capture.result = AudioCaptureResult(
            framesWritten: 16_000, durationSeconds: 1.0, peakLevel: 0.5
        )
        c.handle(.begin)
        await pump()
        for _ in 0..<12 { capture.onLevel?(0.4) }
        capture.onLevel?(0.0)
        await pump()
        c.handle(.finalize)
        await settle()
        XCTAssertNotEqual(c.state, .done(.silent))
    }

    // MARK: Streaming (PRD 01 M1)

    /// One live stream. A test pushes segments with `emit`; `finish` delivers
    /// `finalsAtFinish`, then ends or throws `finishError`.
    final class FakeStream: TranscriptionStream, @unchecked Sendable {
        let segments: AsyncThrowingStream<Segment, Error>
        private let continuation: AsyncThrowingStream<Segment, Error>.Continuation
        var finalsAtFinish: [Segment] = []
        var finishError: Error?
        private(set) var cancelled = false
        private let lock = NSLock()
        private var fedBuffers: [Fed] = []
        /// What `feed` received, in order. Written on the feeding task.
        var fed: [Fed] { lock.withLock { fedBuffers } }

        struct Fed: Equatable {
            let frames: AVAudioFrameCount
            let silent: Bool
        }

        init() {
            (segments, continuation) = AsyncThrowingStream.makeStream(of: Segment.self)
        }

        func emit(_ segment: Segment) { continuation.yield(segment) }

        func feed(_ buffer: AVAudioPCMBuffer) {
            let audio = buffer.audioBufferList.pointee.mBuffers
            let silent = UnsafeRawBufferPointer(start: audio.mData, count: Int(audio.mDataByteSize)).allSatisfy { $0 == 0 }
            lock.withLock { fedBuffers.append(Fed(frames: buffer.frameLength, silent: silent)) }
        }

        func finish() async throws {
            finalsAtFinish.forEach { continuation.yield($0) }
            if let finishError {
                continuation.finish(throwing: finishError)
                throw finishError
            }
            continuation.finish()
        }

        func cancel() {
            cancelled = true
            continuation.finish(throwing: CancellationError())
        }
    }

    /// The asset-status source too: `startError` stands in for a missing model.
    final class FakeEngine: TranscriptionEngine, @unchecked Sendable {
        let id: EngineID
        /// The streams started with partials, in start order. They feed the pill.
        let pills = DictationCoordinator.partialLeads.map { _ in FakeStream() }
        var pill: FakeStream { pills[0] }
        /// The finals-only stream, whose text is inserted.
        let text = FakeStream()
        var startError: Error?
        private(set) var startedLocales: [String] = []
        private(set) var pillsStarted = 0

        init(id: EngineID = .appleSpeech) {
            self.id = id
        }

        func assetStatus(for locale: Locale) async -> AssetStatus { startError == nil ? .ready : .needsDownload }
        func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {}

        func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
            startedLocales.append(locale.identifier)
            if let startError { throw startError }
            guard partials else { return text }
            defer { pillsStarted += 1 }
            return pills[pillsStarted]
        }
    }

    /// Batch decode that records the context of every call.
    final class RecordingTranscription: TranscriptionServicing, @unchecked Sendable {
        var result: Result<TranscriptionResult, Error> = .success(
            TranscriptionResult(rawTranscript: "batch", cleanedTranscript: "batch", modelID: "test", providerID: .local))
        private(set) var contexts: [DictationContext] = []

        func transcribe(audioURL: URL, durationSeconds: Double, context: DictationContext) async throws -> TranscriptionResult {
            contexts.append(context)
            return try result.get()
        }
    }

    private func segment(_ text: String, final: Bool) -> Segment {
        Segment(start: 0, end: 1, text: text, isFinal: final, confidence: nil, engineID: .appleSpeech)
    }

    func testPartialTextPublishedWhileRecording() async {
        let engine = FakeEngine()
        let c = makeCoordinator(engine: engine)
        c.handle(.begin)
        await pump()

        engine.pill.emit(segment(" Hello", final: true))
        engine.pill.emit(segment(" wor", final: false))
        await pump()

        XCTAssertEqual(c.partialText, "Hello wor")
    }

    /// Streams word the same audio differently, so taking turns made the pill
    /// flicker. The first stream to show words keeps the pill, and the others stop.
    func testFirstPillStreamWithWordsKeepsThePill() async {
        let engine = FakeEngine()
        let c = makeCoordinator(engine: engine)
        c.handle(.begin)
        await pump()

        engine.pills[0].emit(segment("", final: false))
        engine.pills[1].emit(segment(" Hello", final: false))
        await pump()
        engine.pills[1].emit(segment(" Hello wor", final: false))
        await pump()

        XCTAssertEqual("\(c.partialText), cancelled \(engine.pills.map(\.cancelled))", "Hello wor, cancelled [true, false, true]")
    }

    func testReleaseEndsTheSurvivingPillStream() async {
        let engine = FakeEngine()
        let c = makeCoordinator(engine: engine)
        c.handle(.begin)
        await pump()
        engine.pills[1].emit(segment(" Hello", final: false))
        await pump()

        c.handle(.finalize)
        await settle()

        XCTAssertTrue(engine.pills[1].cancelled)
    }

    func testEscEndsTheSurvivingPillStream() async {
        let engine = FakeEngine()
        let c = makeCoordinator(engine: engine)
        c.handle(.begin)
        await pump()
        engine.pills[1].emit(segment(" Hello", final: false))
        await pump()

        c.handle(.cancel)
        await pump()

        XCTAssertTrue(engine.pills[1].cancelled)
    }

    /// Apple's volatile results come once per second of audio. Pill streams that
    /// first hear 1/3 s and 2/3 s of silence take turns, so the pill updates three times as often.
    func testEachLaterPillStreamHearsItsLeadOfSilenceBeforeTheCapture() async throws {
        let engine = FakeEngine()
        let c = makeCoordinator(engine: engine)
        c.handle(.begin)
        await pump()

        capture.buffers.send(try speech(frames: 1_600), hostTime: 0)
        // The last pill stream is fed last.
        try await waitUntil { engine.pills[2].fed.count == 2 }

        let speech = FakeStream.Fed(frames: 1_600, silent: false)
        XCTAssertEqual(engine.pills.map(\.fed) + [engine.text.fed], [
            [speech], [FakeStream.Fed(frames: 5_333, silent: true), speech],
            [FakeStream.Fed(frames: 10_667, silent: true), speech], [speech],
        ])
    }

    /// Parakeet decodes in-process on the Neural Engine, and its stagger was never measured.
    func testParakeetStartsOnePillStream() async {
        let engine = FakeEngine(id: .parakeet)
        let c = makeCoordinator(engine: engine)

        c.handle(.begin)
        await pump()

        XCTAssertEqual(engine.pillsStarted, 1)
    }

    /// 16 kHz mono Int16, as `AudioCaptureEngine` delivers.
    private func speech(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.int16ChannelData![0][i] = 1_000 }
        return buffer
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 2_000_000) }
    }

    func testOnlyFinalTextIsInserted() async {
        let engine = FakeEngine()
        let c = makeCoordinator(transcription: RecordingTranscription(), engine: engine)
        c.handle(.begin)
        await pump()
        engine.pill.emit(segment(" helo", final: false))
        engine.text.emit(segment(" helo", final: false))
        engine.text.finalsAtFinish = [segment(" hello", final: true)]

        c.handle(.finalize)
        await settle()

        XCTAssertEqual(inserter.insertedText, "hello")
    }

    /// The History row the app mirrors from onSessionUpdate names the on-device provider; meta.json names the model.
    func testStreamedDictationRecordsTheOnDeviceProviderAndModel() async throws {
        let engine = FakeEngine()
        let store = try HistoryStore(databaseURL: sandbox.appendingPathComponent("history.sqlite"))
        let c = makeCoordinator(engine: engine)
        var lastMeta: SessionMeta?
        c.onSessionUpdate = { meta, folder in
            lastMeta = meta
            store.upsert(meta: meta, folder: folder)
        }
        c.handle(.begin)
        await pump()
        engine.text.finalsAtFinish = [segment(" hello", final: true)]

        c.handle(.finalize)
        await settle()

        XCTAssertEqual([store.records().first?.providerID, lastMeta?.modelID], ["local", "appleSpeech/en-US"])
    }

    func testStreamedFinalsGoThroughTheDictionary() async {
        let engine = FakeEngine()
        let c = makeCoordinator(engine: engine, dictionary: { $0.replacingOccurrences(of: "cubernetes", with: "Kubernetes") })
        c.handle(.begin)
        await pump()
        engine.text.finalsAtFinish = [segment(" deploy to cubernetes", final: true)]

        c.handle(.finalize)
        await settle()

        XCTAssertEqual(inserter.insertedText, "deploy to Kubernetes")
    }

    func testStreamFailureFallsBackToBatchDecode() async {
        let engine = FakeEngine()
        engine.text.finishError = CocoaError(.featureUnsupported)
        let c = makeCoordinator(transcription: RecordingTranscription(), engine: engine)
        c.handle(.begin)
        await pump()

        c.handle(.finalize)
        await settle()

        XCTAssertEqual(inserter.insertedText, "batch")
    }

    func testStreamEndingWithoutFinalInsertsNothing() async {
        let engine = FakeEngine()
        let batch = RecordingTranscription()
        batch.result = .failure(TranscriptionError.emptyTranscript)
        let c = makeCoordinator(transcription: batch, engine: engine)
        c.handle(.begin)
        await pump()
        engine.text.emit(segment(" helo", final: false))
        capture.result = AudioCaptureResult(framesWritten: 48_000, durationSeconds: 3.0, peakLevel: 0.5)

        c.handle(.finalize)
        await settle()

        XCTAssertEqual([inserter.insertedText ?? "nothing inserted", "\(batch.contexts.count) batch decode"],
                       ["nothing inserted", "1 batch decode"])
    }

    /// The language is fixed at key-down, for the live streams and for the batch
    /// fallback alike (architecture decision 17).
    func testLocaleIsReadOnceAtBegin() async {
        var language = DictationLanguage.portugueseBR
        let engine = FakeEngine()
        engine.text.finishError = CocoaError(.featureUnsupported)
        let batch = RecordingTranscription()
        let c = makeCoordinator(transcription: batch, engine: engine, language: { _ in language })
        var lastMeta: SessionMeta?
        c.onSessionUpdate = { meta, _ in lastMeta = meta }
        c.handle(.begin)
        await pump()

        language = .englishUS
        c.handle(.finalize)
        await settle()

        // The finals stream and every pill stream, the batch decode, and the meta.
        XCTAssertEqual(engine.startedLocales + batch.contexts.map { $0.locale?.identifier ?? "none" } + [lastMeta?.locale ?? "none"],
                       Array(repeating: "pt-BR", count: 1 + DictationCoordinator.partialLeads.count + 2))
    }

    func testSecondKeyDictatesInTheOtherLanguage() async {
        let engine = FakeEngine()
        let c = makeCoordinator(engine: engine, language: { $0 == .primary ? .englishUS : .portugueseBR })

        c.handle(.begin(.secondary))
        await pump()

        XCTAssertEqual([engine.startedLocales.first, c.otherLanguage?.rawValue], ["pt-BR", "pt-BR"])
    }

    /// PRD 01 R13: the recording is kept and queued while the model downloads,
    /// and the RetryQueue transcribes it when the install completes.
    func testDictationDuringAssetInstallQueues() async {
        let engine = FakeEngine()
        engine.startError = TranscriptionError.speechModelNotInstalled
        let batch = RecordingTranscription()
        let c = makeCoordinator(transcription: batch, engine: engine, language: { _ in .portugueseBR })
        var lastMeta: SessionMeta?
        c.onSessionUpdate = { meta, _ in lastMeta = meta }
        var missing: [String] = []
        c.onSpeechModelMissing = { missing.append($0.identifier) }
        c.handle(.begin)
        await pump()

        c.handle(.finalize)
        await settle()

        XCTAssertEqual(
            "\(c.state) \(c.lastQueueReason) \(lastMeta?.status.rawValue ?? "") \(lastMeta?.errorCode ?? "") \(missing) inserted=\(inserter.insertedText ?? "nil") batch=\(batch.contexts.count)",
            "done(OatmealCore.DictationOutcome.queuedForRetry) speechModelDownloading queuedForRetry speech_model [\"pt-BR\"] inserted=nil batch=0")
    }

    func testCancelEndsTheLiveStreams() async {
        let engine = FakeEngine()
        let c = makeCoordinator(engine: engine)
        c.handle(.begin)
        await pump()

        c.handle(.cancel)
        await pump()

        XCTAssertEqual(engine.pills.map(\.cancelled) + [engine.text.cancelled], [true, true, true, true])
    }

    /// An on-device failure the taxonomy does not name used to read "Couldn't
    /// reach Gemini".
    func testUnmappedOnDeviceErrorIsNotBlamedOnTheNetwork() async {
        let engine = FakeEngine()
        engine.text.finishError = CocoaError(.featureUnsupported)
        let batch = RecordingTranscription()
        batch.result = .failure(CocoaError(.fileReadCorruptFile))
        let c = makeCoordinator(transcription: batch, engine: engine)
        c.handle(.begin)
        await pump()

        c.handle(.finalize)
        await settle()

        XCTAssertEqual(c.state, .failed(.onDevice))
    }

    /// The whole on-device path with the real recogniser: the fixture arrives as
    /// capture buffers at real-time pace. Live finals with `.fastResults` turned
    /// this amount into "5.000", so the inserted text must not come from them.
    /// Accented words reach the inserter, and meta.json names `appleSpeech/pt-BR`.
    func testPortugueseLiveDictationShowsPartialsAndKeepsTheAmount() async throws {
        try await requireSpeechAssets("pt-BR")
        let c = makeCoordinator(
            transcription: RecordingTranscription(), engine: AppleSpeechEngine(), language: { _ in .portugueseBR })
        var lastMeta: SessionMeta?
        c.onSessionUpdate = { meta, _ in lastMeta = meta }
        c.handle(.begin)
        await pump()
        let file = try AVAudioFile(forReading: SayFixture("pt-BR").audio)
        let frames = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        let clock = ContinuousClock()
        let started = clock.now
        var fed = 0.0
        while file.framePosition < file.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            try file.read(into: buffer)
            fed += Double(buffer.frameLength) / buffer.format.sampleRate
            try await Task.sleep(until: started + .seconds(fed), clock: clock)
            capture.buffers.send(buffer, hostTime: 0)
        }
        let partial = c.partialText
        capture.result = AudioCaptureResult(framesWritten: Int64(fed * 16_000), durationSeconds: fed, peakLevel: 0.5)

        c.handle(.finalize)
        var waited = 0
        while !c.state.isTerminal, waited < 1_000 {
            waited += 1
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let inserted = inserter.insertedText ?? "nothing inserted"
        XCTAssertEqual(
            [String(partial.isEmpty), String(inserted.contains("25")), String(inserted.contains("reunião")),
             String(inserted.contains("orçamento")), lastMeta?.modelID],
            ["false", "true", "true", "true", "appleSpeech/pt-BR"], "partial \"\(partial)\", inserted \"\(inserted)\"")
    }
}
