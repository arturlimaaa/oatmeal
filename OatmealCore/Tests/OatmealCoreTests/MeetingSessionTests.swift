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
import AppKit
import XCTest
@testable import OatmealCore

/// The coordinator with test-fed captures and a scripted engine.
@MainActor
final class MeetingSessionTests: XCTestCase {
    private var harnesses: [MeetingHarness] = []

    override func tearDown() async throws {
        harnesses.forEach { $0.cleanUp() }
    }

    private func harness(
        engine: ScriptedEngine = ScriptedEngine(), mic: TestAudioSource = TestAudioSource(buffers: tone(seconds: 0.5)),
        keepAudio: Bool = false, openTimeout: TimeInterval = 2
    ) throws -> MeetingHarness {
        let harness = try MeetingHarness(engine: engine, mic: mic, keepAudio: keepAudio, openTimeout: openTimeout)
        harnesses.append(harness)
        return harness
    }

    /// The meeting exists when a click's start returns, before the mic opens, so its note shows in the same turn.
    func testStartMeetingCreatesTheMeetingBeforeTheMicOpens() async throws {
        let h = try harness()

        let id = try XCTUnwrap(h.coordinator.startMeeting(title: "Weekly sync"))
        let meta = h.coordinator.meta
        let state = h.coordinator.state
        let row = try h.store.meetingRecord(id: id.uuidString)?.id
        try await eventually { h.coordinator.state == .recording }
        let second = try h.coordinator.startMeeting()
        await h.coordinator.stop(.manual)

        XCTAssertEqual(
            Begun(meta: meta?.id, title: meta?.title, state: state, row: row, second: second),
            Begun(meta: id, title: "Weekly sync", state: .armed, row: id.uuidString, second: nil))
    }

    private struct Begun: Equatable {
        var meta: UUID?
        var title: String?
        var state: MeetingState
        var row: String?
        var second: UUID?
    }

    /// With no Them capture, Them is unavailable and the meeting says so.
    func testWithoutSystemAudioTheMeetingRecordsMeOnlyAndSaysSo() async throws {
        let h = try harness()

        await h.coordinator.start()

        XCTAssertEqual(
            [String(describing: h.coordinator.state), h.coordinator.meta?.themStatus.rawValue, h.coordinator.notices[.them]],
            ["recording", "unavailable", "System audio capture isn't available yet, so this meeting records your microphone only."])
    }

    func testAStartFromThePromptKeepsItsTitleAndOrigin() async throws {
        let h = try harness()

        await h.coordinator.start(title: "Weekly sync", origin: .micInUse)

        XCTAssertEqual([h.coordinator.meta?.title, h.coordinator.meta?.origin.rawValue], ["Weekly sync", "micInUse"])
    }

    func testAMicThatDeliversNothingFailsTheStart() async throws {
        let h = try harness(mic: TestAudioSource(), openTimeout: 0.2)

        await h.coordinator.start()

        XCTAssertEqual(h.coordinator.state, .failed(.couldNotStart("The microphone delivered no audio.")))
    }

    func testAMicThatCannotOpenFailsTheStart() async throws {
        let mic = TestAudioSource()
        mic.startError = CocoaError(.featureUnsupported)
        let h = try harness(mic: mic)

        await h.coordinator.start()

        XCTAssertEqual(
            h.coordinator.state,
            .failed(.couldNotStart("The microphone didn't start: \(CocoaError(.featureUnsupported).localizedDescription)")))
    }

    func testFinalSegmentPersistsBeforeNextFinal() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine)
        await h.coordinator.start()
        let stream = try XCTUnwrap(engine.streams.first)
        let id = try XCTUnwrap(h.coordinator.meta?.id)

        stream.yield(" First point.", from: 0.5, to: 1.5)
        try await eventually { h.coordinator.transcript.finals.count == 1 }

        let first = MeetingSegment(channel: .me, start: 0.5, end: 1.5, text: "First point.", engineID: .appleSpeech, confidence: nil)
        XCTAssertEqual(
            [try h.folder.readSegments().map { $0.record(meetingID: id) }, try h.store.segmentRecords(of: id.uuidString)],
            [[first.record(meetingID: id)], [first.record(meetingID: id)]])
    }

    func testVolatileTextIsShownButNeverStored() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine)
        await h.coordinator.start()
        let stream = try XCTUnwrap(engine.streams.first)

        stream.yield(" Still talk", from: 0, to: 1, final: false)
        try await eventually { h.coordinator.transcript.volatile[.me] != nil }

        XCTAssertEqual(
            [h.coordinator.transcript.volatile[.me]?.text, String(try h.folder.readSegments().count),
             String(try h.store.segmentRecords(of: XCTUnwrap(h.coordinator.meta?.id.uuidString)).count)],
            ["Still talk", "0", "0"])
    }

    func testEngineFailureYieldsFailedWithAudioAndNoSegments() async throws {
        let engine = ScriptedEngine()
        engine.startError = TranscriptionError.speechModelNotInstalled
        let h = try harness(engine: engine)
        await h.coordinator.start()

        await h.coordinator.stop(.manual)

        let folder = try h.folder
        XCTAssertEqual(
            Outcome(
                state: h.coordinator.state,
                audioKept: FileManager.default.fileExists(atPath: folder.audio(.me).path),
                lines: folder.readSegments().count,
                rows: try h.store.segmentRecords(of: XCTUnwrap(h.coordinator.meta?.id.uuidString)).count),
            Outcome(
                state: .failed(.transcription("Me: the on-device speech model for this language is not installed")),
                audioKept: true, lines: 0, rows: 0))
    }

    func testSilenceStopsTheRecordingAfterFifteenMinutes() async throws {
        let h = try harness()
        let start = h.clock.now
        await h.coordinator.start()

        h.clock.now = start.addingTimeInterval(MeetingCoordinator.silenceLimit - 1)
        await h.coordinator.checkSilence()
        let before = h.coordinator.state
        h.clock.now = start.addingTimeInterval(MeetingCoordinator.silenceLimit)
        await h.coordinator.checkSilence()

        XCTAssertEqual(
            [String(describing: before), String(describing: h.coordinator.state), h.coordinator.meta?.stopReason?.rawValue],
            ["recording", "done", "silence"])
    }

    func testEveryStopReasonIsRecordedOnTheMeeting() async throws {
        var recorded: [StopReason?] = []
        for reason in StopReason.allCases {
            let h = try harness()
            await h.coordinator.start()

            await h.coordinator.stop(reason)

            recorded.append(try h.folder.readMeta()?.stopReason)
        }

        XCTAssertEqual(recorded, StopReason.allCases)
    }

    /// PRD 02 R14: quit stops the meeting with reason quit and lets the app quit once, when the meeting is saved.
    func testQuitStopsTheMeetingWithReasonQuitAndRepliesOnceItIsSaved() async throws {
        let h = try harness()
        await h.coordinator.start()
        var replies: [MeetingState] = []

        let stopping = h.coordinator.stopForQuit(cap: .milliseconds(200)) { replies.append(h.coordinator.state) }
        try await eventually { !replies.isEmpty }
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(
            QuitOutcome(stopping: stopping, replies: replies, stopReason: try h.folder.readMeta()?.stopReason),
            QuitOutcome(stopping: true, replies: [.done], stopReason: .quit))
    }

    /// A stuck finish never holds the app open: the reply comes once, at the cap, and the meeting still finishes.
    func testAQuitStopThatHangsRepliesOnceAtTheCap() async throws {
        let engine = ScriptedEngine()
        let (gate, release) = AsyncStream<Void>.makeStream()
        engine.finishHold = Task { for await _ in gate {} }
        let h = try harness(engine: engine)
        await h.coordinator.start()
        var replies: [MeetingState] = []

        let stopping = h.coordinator.stopForQuit(cap: .milliseconds(200)) { replies.append(h.coordinator.state) }
        try await eventually { !replies.isEmpty }
        release.finish()
        try await eventually { h.coordinator.state == .done }

        XCTAssertEqual(
            QuitOutcome(stopping: stopping, replies: replies, stopReason: try h.folder.readMeta()?.stopReason),
            QuitOutcome(stopping: true, replies: [.finalizing], stopReason: .quit))
    }

    /// PRD 05: Quit asks exactly when there is a meeting to stop. Otherwise it quits at once, with no reply to wait for.
    func testQuitAsksAndStopsOnlyWhileAMeetingCaptures() async throws {
        let h = try harness()
        var asks: [Bool] = []
        var stops: [Bool] = []
        var replies = 0
        let quit = {
            asks.append(StatusMenu.quitConfirmation(h.coordinator.state) != nil)
            stops.append(h.coordinator.stopForQuit(cap: .milliseconds(50)) { replies += 1 })
        }

        quit()
        await h.coordinator.start()
        quit()
        try await eventually { h.coordinator.state == .done }
        quit()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(
            QuitRule(asks: asks, stops: stops, replies: replies),
            QuitRule(asks: [false, true, false], stops: [false, true, false], replies: 1))
    }

    /// PRD 02 R14: the Mac going to sleep stops the meeting with reason sleep.
    func testTheMacGoingToSleepStopsTheMeetingWithReasonSleep() async throws {
        let h = try harness()
        let center = NotificationCenter()
        h.coordinator.stopOnSleep(notifiedBy: center)
        await h.coordinator.start()

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await eventually { h.coordinator.state == .done }

        XCTAssertEqual(try h.folder.readMeta()?.stopReason, .sleep)
    }

    /// The folder a manual stop leaves when Them has no capture: meta.json, both finals, and no audio.
    func testAManualStopWithoutSystemAudioLeavesADoneMetaTheFinalsAndNoAudio() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine)
        await h.coordinator.start()
        let stream = try XCTUnwrap(engine.streams.first)
        stream.yield(" We need to cut the budget.", from: 0.1, to: 1.0)
        stream.yield(" Hiring is paused.", from: 1.2, to: 2.0)
        try await eventually { h.coordinator.transcript.finals.count == 2 }

        await h.coordinator.stop(.manual)

        let folder = try h.folder
        let startedAt = h.clock.now
        var meta = MeetingMeta(
            id: try XCTUnwrap(h.coordinator.meta?.id), startedAt: startedAt,
            title: MeetingMeta.defaultTitle(startedAt: startedAt), locale: "en-US", keepAudio: false)
        meta.endedAt = startedAt
        meta.stopReason = .manual
        meta.themStatus = .unavailable
        meta.anchors = [.me: [ClockAnchor(stream: 0, meeting: 0)]]
        meta.record(.done)
        XCTAssertEqual(
            FolderContents(
                meta: folder.readMeta(), segments: folder.readSegments().map(\.text),
                meAudio: FileManager.default.fileExists(atPath: folder.audio(.me).path)),
            FolderContents(meta: meta, segments: ["We need to cut the budget.", "Hiring is paused."], meAudio: false))
    }

    private struct FolderContents: Equatable {
        var meta: MeetingMeta?
        var segments: [String]
        var meAudio: Bool
    }

    /// Retry on a failed meeting transcribes its kept audio again and ends done with the segments stored.
    func testRetryAfterAFailedTranscriptionTranscribesTheAudioAndEndsDone() async throws {
        let engine = ScriptedEngine()
        engine.startError = TranscriptionError.speechModelNotInstalled
        let h = try harness(engine: engine)
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let failed = h.coordinator.state
        engine.startError = nil
        engine.batchFinals = [(" The model finished installing.", 0.1, 0.4)]

        await h.coordinator.retry()

        let id = try XCTUnwrap(h.coordinator.meta?.id)
        XCTAssertEqual(
            Retried(
                before: failed, after: h.coordinator.state, lines: try h.folder.readSegments().map(\.text),
                rows: try h.store.segmentRecords(of: id.uuidString).map(\.text)),
            Retried(
                before: .failed(.transcription("Me: the on-device speech model for this language is not installed")),
                after: .done, lines: ["The model finished installing."], rows: ["The model finished installing."]))
    }

    private struct Retried: Equatable {
        var before: MeetingState
        var after: MeetingState
        var lines: [String]
        var rows: [String]
    }

    // MARK: Retry on a past failed meeting (PRD 02 R14)

    /// The coordinator holds a newer meeting, so the past one's failure comes from its stored row.
    func testOpeningAPastFailedMeetingShowsItsFailureAndRetry() async throws {
        let h = try harness()
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let past = try savedMeeting(in: h)
        let stored = try h.store.meetingRecord(id: past.id.uuidString)?.state

        let notice = h.coordinator.workspaceNotice(meetingID: past.id.uuidString, stored: stored, controllerVisible: true)

        XCTAssertEqual(notice, MeetingNotice(lines: [MeetingFailure.interrupted.message], actions: [.retry]))
    }

    func testRetryOnAPastFailedMeetingTranscribesItsKeptAudioAndEndsDone() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine)
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let past = try savedMeeting(in: h)
        engine.batchFinals = [(" We ship on Friday.", 0.1, 0.4)]

        try await h.coordinator.retry(past.id, folder: past.folder.url)

        XCTAssertEqual(
            try stored(past, in: h),
            PastMeeting(
                state: .done, row: "done", lines: ["We ship on Friday."], rows: ["We ship on Friday."], audioKept: false,
                typedNotes: Self.pastNotes))
    }

    func testAFailedRetryOnAPastMeetingSaysWhyAndKeepsItsAudioAndTypedNotes() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine)
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let past = try savedMeeting(in: h)
        engine.startError = TranscriptionError.speechModelNotInstalled

        try await h.coordinator.retry(past.id, folder: past.folder.url)

        XCTAssertEqual(
            try stored(past, in: h),
            PastMeeting(
                state: .failed(.transcription("Me: the on-device speech model for this language is not installed")), row: "failed",
                lines: [], rows: [], audioKept: true, typedNotes: Self.pastNotes))
    }

    /// Only a click retries: launch recovery and opening the meeting leave a past failure as it was.
    func testNothingRetriesAPastFailedMeetingAtLaunchOrWhenOpened() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine)
        let past = try savedMeeting(in: h)
        engine.batchFinals = [("Never transcribed.", 0.1, 0.4)]

        await h.coordinator.recoverInterruptedMeetings()
        _ = h.coordinator.workspaceNotice(meetingID: past.id.uuidString, stored: .failed(.interrupted), controllerVisible: false)

        XCTAssertEqual(
            Untouched(past: try stored(past, in: h), coordinator: h.coordinator.state, transcriptions: engine.streams.count),
            Untouched(
                past: PastMeeting(
                    state: .failed(.interrupted), row: "failed", lines: [], rows: [], audioKept: true, typedNotes: Self.pastNotes),
                coordinator: .idle, transcriptions: 0))
    }

    /// The coordinator records one meeting at a time, so Retry on a past one waits for it and says so.
    func testRetryOnAPastMeetingIsRefusedWhileAnotherRecords() async throws {
        let h = try harness()
        await h.coordinator.start()
        let current = h.coordinator.meta?.id
        let past = try savedMeeting(in: h)

        var refusal: Error?
        do { try await h.coordinator.retry(past.id, folder: past.folder.url) } catch { refusal = error }

        XCTAssertEqual(
            try refused(refusal, past, in: h),
            Refused(refusal: .anotherMeetingInProgress, holding: current, coordinator: .recording, past: .failed(.interrupted)))
    }

    /// Launch recovery reindexes off the main actor. A Retry in that window would take the coordinator from the latest
    /// interrupted meeting, which would then stay recording with its tail never transcribed (PRD 02 R14).
    func testRetryOnAPastMeetingIsRefusedUntilLaunchRecoveryFinishes() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine)
        let past = try savedMeeting(in: h, startedAgo: 7_200)
        let latest = try savedMeeting(.recording, in: h)
        engine.batchFinals = [(" We ship on Friday.", 0.1, 0.4)]
        let recovery = Task { await h.coordinator.recoverInterruptedMeetings() }
        await Task.yield()

        var refusal: Error?
        do { try await h.coordinator.retry(past.id, folder: past.folder.url) } catch { refusal = error }
        await recovery.value

        XCTAssertEqual(
            try refused(refusal, past, in: h),
            Refused(refusal: .recovering, holding: latest.id, coordinator: .done, past: .failed(.interrupted)))
    }

    /// A start in the reindex window would take the coordinator from the latest interrupted meeting, and a folder made
    /// after the reindex lists folders would lose its row to it (PRD 02 R14). The menu's start and a titled start
    /// are refused with an error the app shows, nothing starts once recovery ends, and the next click starts.
    func testAStartIsRefusedWithATypedErrorUntilLaunchRecoveryFinishes() async throws {
        let engine = ScriptedEngine()
        let h = try harness(engine: engine)
        let latest = try savedMeeting(.recording, in: h)
        engine.batchFinals = [(" We ship on Friday.", 0.1, 0.4)]
        let recovery = Task { await h.coordinator.recoverInterruptedMeetings() }
        await Task.yield()

        var refusals: [MeetingStartError?] = [nil, nil]
        do { try h.coordinator.startMeeting() } catch { refusals[0] = error as? MeetingStartError }
        do { try h.coordinator.startMeeting(title: "Design review", origin: .calendar) } catch {
            refusals[1] = error as? MeetingStartError
        }
        await recovery.value
        var outcome = RefusedStart(
            refusals: refusals, holding: h.coordinator.meta?.id, coordinator: h.coordinator.state,
            latest: latest.folder.readMeta()?.state, meetings: MeetingFolder.all(in: h.meetingsRoot).count)
        outcome.nextClickStarts = try h.coordinator.startMeeting() != nil
        try await eventually { h.coordinator.state == .recording }
        await h.coordinator.stop(.manual)

        XCTAssertEqual(
            outcome,
            RefusedStart(
                refusals: [.recovering, .recovering], holding: latest.id, coordinator: .done, latest: .done, meetings: 1,
                nextClickStarts: true))
    }

    private struct RefusedStart: Equatable {
        var refusals: [MeetingStartError?]
        /// The meeting the coordinator holds once recovery ends.
        var holding: UUID?
        var coordinator: MeetingState
        var latest: MeetingState?
        var meetings: Int
        var nextClickStarts = false
    }

    /// The library can delete a meeting while launch recovery reindexes off the main actor. Neither the reindex nor
    /// recovery's own write of an older interrupted meeting may bring its row back over a folder that is gone.
    func testADeleteDuringLaunchRecoveryStaysDeleted() async throws {
        let h = try harness()
        let older = try savedMeeting(.recording, in: h, startedAgo: 7_200)
        _ = try savedMeeting(.recording, in: h)
        let recovery = Task { await h.coordinator.recoverInterruptedMeetings() }
        await Task.yield()

        try h.coordinator.deleteMeeting(older.id)
        await recovery.value

        XCTAssertEqual(
            Gone(row: try h.store.meetingRecord(id: older.id.uuidString)?.id,
                 folder: FileManager.default.fileExists(atPath: older.folder.url.path)),
            Gone(row: nil, folder: false))
    }

    private struct Gone: Equatable {
        var row: String?
        var folder: Bool
    }

    /// A rename of the meeting recovery is about to finish must survive the reindex and recovery's own writes.
    func testARenameDuringLaunchRecoveryKeepsTheNewTitle() async throws {
        let h = try harness()
        let latest = try savedMeeting(.recording, in: h)
        let recovery = Task { await h.coordinator.recoverInterruptedMeetings() }
        await Task.yield()

        h.coordinator.renameMeeting(latest.id, folder: latest.folder.url, to: "Pricing review")
        await recovery.value

        XCTAssertEqual(
            [latest.folder.readMeta()?.title, try h.store.meetingRecord(id: latest.id.uuidString)?.title, h.coordinator.meta?.title],
            ["Pricing review", "Pricing review", "Pricing review"])
    }

    /// A regression guard, not a race reproducer: the edit lands before the detached reindex reads the folder, so this
    /// checks only that recovery leaves an edit made at launch in its note row.
    func testTypedNotesEditedAtLaunchKeepTheirRowAfterRecovery() async throws {
        let h = try harness()
        let past = try savedMeeting(.done, in: h)
        let notes = MeetingNotes(
            meetingID: past.id, folder: past.folder.url, store: h.store, makeClient: { _ in throw CancellationError() })
        let recovery = Task { await h.coordinator.recoverInterruptedMeetings() }
        await Task.yield()

        notes.setTypedNotes(Self.pastNotes + "\n- and the refund")
        await recovery.value

        XCTAssertEqual(try h.store.noteRecord(meetingID: past.id.uuidString)?.body, Self.pastNotes + "\n- and the refund")
    }

    /// Every user write saves its file and then its row, and row writes queue behind an open write. A read inside the
    /// write transaction that saves the rows therefore sees an edit's file, or the edit's row lands after the commit.
    /// A marker the read inserts rolls back with a failed save only then: a read in `queue.read` can't insert, and
    /// one outside a transaction or in a write of its own commits the marker by itself.
    func testTheReindexReadsAFolderInTheTransactionThatSavesItsRows() throws {
        let h = try harness()
        let marker = MeetingMeta(id: UUID(), startedAt: Date(), title: "Marker", locale: "en-US", keepAudio: false)
        let meeting = MeetingMeta(id: UUID(), startedAt: Date(), title: "Standup", locale: "en-US", keepAudio: false)
        let orphan = MeetingSegment(channel: .me, start: 0, end: 1, text: "No such meeting.", engineID: .appleSpeech, confidence: nil)
        var inserted = false
        var threw = false

        do {
            try h.store.reindexMeeting { db in
                inserted = (try? marker.record(folder: h.meetingsRoot).insert(db)) != nil
                return MeetingRows(
                    meeting: meeting.record(folder: h.meetingsRoot), segments: [orphan.record(meetingID: UUID())],
                    note: nil, enhanced: nil)
            }
        } catch {
            threw = true
        }

        XCTAssertEqual([inserted, threw, try h.store.meetingRecord(id: marker.id.uuidString) == nil], [true, true, true])
    }

    /// meta.json is the source of truth, so a row left saying failed over a folder that doesn't changes nothing on Retry.
    func testRetryOnAPastMeetingWhoseFolderIsNotFailedKeepsTheCurrentMeeting() async throws {
        let h = try harness()
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let current = h.coordinator.meta?.id
        let past = try savedMeeting(in: h)
        var meta = try XCTUnwrap(past.folder.readMeta())
        meta.record(.recording)
        try past.folder.writeMeta(meta)

        var refusal: Error?
        do { try await h.coordinator.retry(past.id, folder: past.folder.url) } catch { refusal = error }

        XCTAssertEqual(
            try refused(refusal, past, in: h),
            Refused(refusal: .nothingToRetry, holding: current, coordinator: .done, past: .recording))
    }

    private static let pastNotes = "- ask about the invoice"

    /// By default, what launch recovery leaves for an older interrupted meeting: failed(interrupted), its row indexed,
    /// and its audio and typed notes kept. The coordinator never held it.
    private func savedMeeting(
        _ state: MeetingState = .failed(.interrupted), in h: MeetingHarness, startedAgo: TimeInterval = 3_600
    ) throws -> (id: UUID, folder: MeetingFolder) {
        let id = UUID()
        let startedAt = h.clock.now.addingTimeInterval(-startedAgo)
        let folder = MeetingFolder(url: try FileLayout.makeMeetingFolder(id: id, now: startedAt, in: h.meetingsRoot))
        var meta = MeetingMeta(id: id, startedAt: startedAt, title: "Earlier standup", locale: "en-US", keepAudio: false)
        meta.record(state)
        try folder.writeMeta(meta)
        try h.store.upsertMeeting(meta.record(folder: folder.url))
        try Data(Self.pastNotes.utf8).write(to: FileLayout.typedNotes(in: folder.url))
        let writer = try CAFWriter(url: folder.audio(.me), format: pcm16kMono)
        try tone(seconds: 0.5).forEach(writer.write)
        writer.close()
        return (id, folder)
    }

    private func stored(_ past: (id: UUID, folder: MeetingFolder), in h: MeetingHarness) throws -> PastMeeting {
        let id = past.id.uuidString
        return PastMeeting(
            state: past.folder.readMeta()?.state, row: try h.store.meetingRecord(id: id)?.status,
            lines: past.folder.readSegments().map(\.text), rows: try h.store.segmentRecords(of: id).map(\.text),
            audioKept: FileManager.default.fileExists(atPath: past.folder.audio(.me).path),
            typedNotes: try? String(contentsOf: FileLayout.typedNotes(in: past.folder.url), encoding: .utf8))
    }

    private struct PastMeeting: Equatable {
        var state: MeetingState?
        var row: String?
        var lines: [String]
        var rows: [String]
        var audioKept: Bool
        var typedNotes: String?
    }

    private struct Untouched: Equatable {
        var past: PastMeeting
        var coordinator: MeetingState
        var transcriptions: Int
    }

    private func refused(_ refusal: Error?, _ past: (id: UUID, folder: MeetingFolder), in h: MeetingHarness) throws -> Refused {
        Refused(
            refusal: refusal as? MeetingRetryError, holding: h.coordinator.meta?.id, coordinator: h.coordinator.state,
            past: past.folder.readMeta()?.state)
    }

    private struct Refused: Equatable {
        var refusal: MeetingRetryError?
        /// The meeting the coordinator holds afterwards.
        var holding: UUID?
        var coordinator: MeetingState
        var past: MeetingState?
    }

    func testDictationDuringAMeetingIsToldWhenTheMeetingStops() async throws {
        let h = try harness()
        await h.coordinator.start()
        let dictation = try XCTUnwrap(h.coordinator.dictationCapture())
        var died: String?
        dictation.onEngineDied = { died = $0 }

        await h.coordinator.stop(.manual)

        XCTAssertEqual([died, h.coordinator.dictationCapture().map { _ in "capture" }],
                       ["The meeting ended, so its microphone stopped", nil])
    }

    /// A dying meeting mic ends a dictation riding it, as a dying mic ends a dictation on its own engine.
    func testDictationDuringAMeetingIsToldWhenTheMicDies() async throws {
        let h = try harness()
        await h.coordinator.start()
        let dictation = try XCTUnwrap(h.coordinator.dictationCapture())
        var died: String?
        dictation.onEngineDied = { died = $0 }

        h.mic.onEngineDied?("Mic disconnected")
        try await eventually { died != nil }

        XCTAssertEqual(died, "Mic disconnected")
    }

    /// A meeting started from a calendar prompt keeps that event, for notes and search.
    func testLinkedEventIsStoredOnTheMeeting() async throws {
        let h = try harness()
        let start = Date(timeIntervalSince1970: 1_792_677_600)
        let event = CalendarEventSnapshot(
            id: "e1@1792677600", title: "Weekly sync", start: start, end: start + 1800, participants: 3,
            declined: false, allDay: false, attendeeNames: ["Alex Kim", "Priya Raman"])

        await h.coordinator.start(event: event)

        let row = try h.store.meetingRecord(id: XCTUnwrap(h.coordinator.meta?.id.uuidString))
        XCTAssertEqual(try h.folder.readMeta()?.calendar, event)
        XCTAssertEqual(
            [row?.calendarEventID, row?.calendarTitle, row?.calendarAttendees?.joined(separator: ", ")],
            ["e1@1792677600", "Weekly sync", "Alex Kim, Priya Raman"])
    }

    // MARK: Title (owner decision 20)

    func testEnhancedTitleReplacesTheDefaultTitle() async throws {
        let h = try harness()
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let id = try XCTUnwrap(h.coordinator.meta?.id)

        h.coordinator.adoptEnhancedTitle("Billing standup", meetingID: id, folder: try h.folder.url)

        XCTAssertEqual(
            [h.coordinator.meta?.title, try h.folder.readMeta()?.title, try h.store.meetingRecord(id: id.uuidString)?.title],
            ["Billing standup", "Billing standup", "Billing standup"])
    }

    func testEnhancedTitleKeepsAGivenTitleAndALinkedMeetingsTitle() async throws {
        let titled = try harness()
        await titled.coordinator.start(title: "Weekly sync", origin: .micInUse)
        let linked = try harness()
        let start = Date(timeIntervalSince1970: 1_792_677_600)
        await linked.coordinator.start(event: CalendarEventSnapshot(
            id: "e1@1792677600", title: "Planning", start: start, end: start + 1800, participants: 3,
            declined: false, allDay: false, attendeeNames: nil))
        var before: [String?] = []
        var after: [String?] = []
        for h in [titled, linked] {
            await h.coordinator.stop(.manual)
            before += [h.coordinator.meta?.title, try h.folder.readMeta()?.title]

            h.coordinator.adoptEnhancedTitle("Model title", meetingID: try XCTUnwrap(h.coordinator.meta?.id), folder: try h.folder.url)

            after += [h.coordinator.meta?.title, try h.folder.readMeta()?.title]
        }

        XCTAssertEqual(after, before)
    }

    /// An enhancement can finish after the user started the next meeting.
    func testEnhancedTitleReachesAMeetingThatIsNoLongerCurrent() async throws {
        let h = try harness()
        await h.coordinator.start()
        await h.coordinator.stop(.manual)
        let first = try XCTUnwrap(h.coordinator.meta?.id)
        let firstFolder = try h.folder
        await h.coordinator.start()
        let current = h.coordinator.meta?.title

        h.coordinator.adoptEnhancedTitle("Billing standup", meetingID: first, folder: firstFolder.url)

        XCTAssertEqual(
            [firstFolder.readMeta()?.title, try h.store.meetingRecord(id: first.uuidString)?.title, h.coordinator.meta?.title],
            ["Billing standup", "Billing standup", current])
    }

    // MARK: Retention (PRD 02 R13)

    func testAudioDeletedOnDone() async throws {
        let h = try harness()
        await h.coordinator.start()

        await h.coordinator.stop(.manual)

        XCTAssertEqual(
            [String(describing: h.coordinator.state), String(FileManager.default.fileExists(atPath: try h.folder.audio(.me).path))],
            ["done", "false"])
    }

    func testAudioKeptOnFailed() async throws {
        let engine = ScriptedEngine()
        engine.startError = TranscriptionError.speechModelNotInstalled
        let h = try harness(engine: engine)
        await h.coordinator.start()

        await h.coordinator.stop(.manual)

        XCTAssertTrue(FileManager.default.fileExists(atPath: try h.folder.audio(.me).path))
    }

    func testAudioKeptWhenSettingOn() async throws {
        let h = try harness(keepAudio: true)
        await h.coordinator.start()

        await h.coordinator.stop(.manual)

        XCTAssertEqual(
            [String(describing: h.coordinator.state), String(FileManager.default.fileExists(atPath: try h.folder.audio(.me).path))],
            ["done", "true"])
    }

    private struct Outcome: Equatable {
        var state: MeetingState
        var audioKept: Bool
        var lines: Int
        var rows: Int
    }

    private struct QuitOutcome: Equatable {
        var stopping: Bool
        /// The meeting's state at each reply.
        var replies: [MeetingState]
        var stopReason: StopReason?
    }

    private struct QuitRule: Equatable {
        var asks: [Bool]
        var stops: [Bool]
        var replies: Int
    }
}
