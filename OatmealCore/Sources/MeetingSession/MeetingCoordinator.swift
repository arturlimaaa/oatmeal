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
import Combine
import Foundation

public enum MeetingDeletionError: LocalizedError {
    case inProgress

    public var errorDescription: String? { "This meeting is still recording or finishing." }
}

public enum MeetingRetryError: LocalizedError {
    case anotherMeetingInProgress
    case recovering
    case nothingToRetry

    public var errorDescription: String? {
        switch self {
        case .anotherMeetingInProgress: "Another meeting is recording or finishing. Retry once it ends."
        case .recovering: "Oatmeal is still recovering meetings from its last session. Retry in a moment."
        case .nothingToRetry: "This meeting has nothing to retry."
        }
    }
}

public enum MeetingStartError: LocalizedError {
    case recovering

    public var errorDescription: String? {
        "Oatmeal is still recovering meetings from its last session. Start the meeting again in a moment."
    }
}

/// Runs one meeting at a time: Me from the mic, Them from system audio when a
/// capture exists, one engine stream per channel, and every final segment written
/// to segments.jsonl and then the index (PRD 02, architecture section 5.2).
@MainActor
public final class MeetingCoordinator: ObservableObject {
    @Published public private(set) var state: MeetingState = .idle
    @Published public private(set) var meta: MeetingMeta?
    @Published public private(set) var transcript = MeetingTranscript()
    /// Per-channel problems shown as banners. The other channel keeps recording.
    @Published public private(set) var notices: [Channel: String] = [:]
    @Published public private(set) var storageError: String?
    /// The Them watchdog's current fault; while set, the window offers Open System Settings and Retry.
    @Published public private(set) var systemAudioFault: SystemAudioFault?
    /// Each channel's live level for the session controller; its own object, so meters don't redraw the transcript.
    public let levels = ChannelLevels()

    /// No speech on either channel for this long stops the recording (PRD 02 R15).
    public static let silenceLimit: TimeInterval = 15 * 60

    private let store: HistoryStore
    private let engine: any TranscriptionEngine
    private let locale: () -> Locale
    /// Told a meeting's language when it starts and when the switch changes it, so the next meeting starts in it.
    private let rememberLocale: (Locale) -> Void
    /// Dictation's installer: a missing model installs through it while the meeting records (PRD 01 R13).
    private let speechModels: SpeechModelInstaller?
    private let microphone: () -> any MeetingCapture
    private let systemAudio: (() -> any SystemAudioMeetingCapture)?
    /// Runs once, at the first meeting after onboarding skipped its System audio step; nil means no verdict,
    /// as does a throw other than `startTimedOut`, which holds Them back like a failed probe.
    private let systemAudioProbe: (@MainActor () async throws -> SystemAudioProbe.Result?)?
    /// Where Them would have opened, kept while a failed probe or an unanswered prompt holds it back, so Retry can open it.
    private var heldBackThem: (timeline: MeetingTimeline, meeting: UUID)?
    private var systemAudioCapture: (any SystemAudioMeetingCapture)?
    /// Sticky: Retry can't fix a disk, and the capture reports write failure only once.
    private var themWriteFailed = false
    private let root: URL
    private let keepAudio: () -> Bool
    private let now: @Sendable () -> Date
    private let openTimeout: TimeInterval

    private var folder: MeetingFolder?
    /// The current meeting's folder, where the notes lane keeps notes.md and enhanced.json.
    public var folderURL: URL? { folder?.url }

    /// The current meeting's id and folder, for its notes; nil while either is missing.
    public var currentMeeting: (id: UUID, folder: URL)? {
        guard let id = meta?.id, let folderURL else { return nil }
        return (id, folderURL)
    }

    /// `currentMeeting` each time the meeting changes. @Published fires before the change lands; one hop makes the folder current too.
    public var currentMeetingChanges: AnyPublisher<(id: UUID, folder: URL)?, Never> {
        $meta.map { $0?.id }.removeDuplicates().receive(on: DispatchQueue.main)
            .map { [weak self] _ in self?.currentMeeting }.eraseToAnyPublisher()
    }

    /// Each meeting that reaches done, one hop later, once its meta.json and row say so.
    public var meetingsDone: AnyPublisher<UUID, Never> {
        $state.removeDuplicates().filter { $0 == .done }.receive(on: DispatchQueue.main)
            .compactMap { [weak self] _ in self?.meta?.id }.eraseToAnyPublisher()
    }
    private var recorders: [Channel: ChannelRecorder] = [:]
    private var consumers: [Channel: Task<String?, Never>] = [:]
    /// Each channel's latest transcript restart; stop waits for them, so no audio is fed after a stream finishes.
    private var restarts: [Channel: Task<Void, Never>] = [:]
    private var silenceWatch: Task<Void, Never>?
    /// True while launch recovery runs: a start or a past meeting's Retry would take the coordinator from the meeting
    /// it recovers, and a folder made after the reindex lists folders would lose its row to the reindex.
    private var recovering = false
    private let dictations = NSHashTable<SubscriberCapture>.weakObjects()

    /// With `systemAudio` nil the meeting records Me only and says so.
    /// `openTimeout` bounds the wait for the first Me buffer
    /// (architecture section 5.5).
    public init(
        store: HistoryStore,
        engine: any TranscriptionEngine,
        locale: @escaping () -> Locale,
        rememberLocale: @escaping (Locale) -> Void = { _ in },
        speechModels: SpeechModelInstaller? = nil,
        microphone: @escaping () -> any MeetingCapture,
        systemAudio: (() -> any SystemAudioMeetingCapture)?,
        meetingsRoot: URL = FileLayout.meetingsRoot,
        keepAudio: @escaping () -> Bool = { SettingsStore().keepMeetingAudio },
        now: @escaping @Sendable () -> Date = { Date() },
        openTimeout: TimeInterval = 2,
        systemAudioProbe: (@MainActor () async throws -> SystemAudioProbe.Result?)? = nil
    ) {
        self.store = store
        self.engine = engine
        self.locale = locale
        self.rememberLocale = rememberLocale
        self.speechModels = speechModels
        self.microphone = microphone
        self.systemAudio = systemAudio
        self.root = meetingsRoot
        self.keepAudio = keepAudio
        self.now = now
        self.openTimeout = openTimeout
        self.systemAudioProbe = systemAudioProbe
    }

    // MARK: - Start

    /// A click's start (PRD 04 R8). The meeting, its folder and its row exist when this returns, so
    /// its note can show at once; the mic and the tap open afterwards. Nil while a meeting runs.
    /// Throws while launch recovery runs, so the click is refused out loud instead of waiting to record later.
    @discardableResult
    public func startMeeting(
        title: String? = nil, origin: MeetingOrigin = .manual, event: CalendarEventSnapshot? = nil
    ) throws -> UUID? {
        guard !recovering else { throw MeetingStartError.recovering }
        guard MeetingStateMachine.next(state, on: .start) != nil else { return nil }
        // Runs start up to its first suspension, the engine start, before returning.
        Task.immediate { await self.start(title: title, origin: origin, event: event) }
        return meta?.id
    }

    /// Returns once the mic and the tap are open. Internal, so the app can only start through `startMeeting`.
    /// `event` links the meeting to the calendar event it was started from.
    func start(title: String? = nil, origin: MeetingOrigin = .manual, event: CalendarEventSnapshot? = nil) async {
        guard transition(.start) else { return }
        let id = UUID()
        let startedAt = now()
        let locale = locale()
        meta = MeetingMeta(
            id: id, startedAt: startedAt,
            title: title ?? MeetingMeta.defaultTitle(startedAt: startedAt),
            locale: locale.identifier, keepAudio: keepAudio())
        meta?.origin = origin
        meta?.calendar = event
        rememberLocale(locale)
        transcript = MeetingTranscript()
        notices = [:]
        storageError = nil
        do {
            folder = MeetingFolder(url: try FileLayout.makeMeetingFolder(id: id, now: startedAt, in: root))
        } catch {
            folder = nil
            return await failStart("Couldn't create the meeting folder: \(error.localizedDescription)")
        }
        persist()

        let timeline = MeetingTimeline()
        let me: ChannelRecorder
        do {
            guard let opened = try await open(.me, capture: microphone(), timeline: timeline, meeting: id)
            else { return }
            me = opened
        } catch {
            return await failStart("The microphone didn't start: \(error.localizedDescription)")
        }
        let heard = await me.waitUntilOpened(timeoutSeconds: openTimeout)
        guard meta?.id == id, state == .armed else { return }
        guard heard else { return await failStart("The microphone delivered no audio.") }
        transition(.meOpened)
        persist()
        silenceWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self else { return }
                await self.checkSilence()
            }
        }
        await openThem(timeline: timeline, meeting: id)
    }

    /// Mic first, then the tap: a Bluetooth headset finishes its A2DP to HFP switch
    /// before the aggregate device exists (architecture section 5.2).
    private func openThem(timeline: MeetingTimeline, meeting id: UUID, probing: Bool = true) async {
        heldBackThem = nil
        guard let systemAudio else {
            meta?.themStatus = .unavailable
            notices[.them] = "System audio capture isn't available yet, so this meeting records your microphone only."
            return persist()
        }
        if probing {
            do {
                if try await systemAudioProbe?() == .deniedOrMissingKey {
                    return holdBackThem(timeline, id, fault: .probeHeardNothing)
                }
            } catch SystemAudioCaptureError.startTimedOut {
                // A second start would block the main actor on the same unanswered prompt.
                return holdBackThem(timeline, id, fault: .promptUnanswered)
            } catch {
                // No verdict: Them opens, and its own start reports what the HAL said.
            }
        }
        let capture = systemAudio()
        capture.onFault = { [weak self] fault in
            Task { @MainActor in self?.systemAudioFaultChanged(fault) }
        }
        systemAudioCapture = capture
        systemAudioFault = nil
        themWriteFailed = false
        do {
            _ = try await open(.them, capture: capture, timeline: timeline, meeting: id)
        } catch SystemAudioCaptureError.startTimedOut {
            holdBackThem(timeline, id, fault: .promptUnanswered)
        } catch {
            meta?.themStatus = .audioFailed
            notices[.them] = "Oatmeal can't hear the other side: \(error.localizedDescription). Your microphone is still recording."
            persist()
        }
    }

    /// Shows the R7 banner, whose Retry opens Them from a fresh start once the person allows system audio.
    private func holdBackThem(_ timeline: MeetingTimeline, _ id: UUID, fault: SystemAudioFault) {
        guard meta?.id == id, state.isCapturing else { return }
        heldBackThem = (timeline, id)
        meta?.themStatus = .unavailable
        notices[.them] = Self.cantHearThem
        systemAudioFault = fault
        persist()
    }

    /// Nil when the meeting stopped while the engine was starting. The stream starts in the meeting's language.
    private func open(
        _ channel: Channel, capture: any MeetingCapture, timeline: MeetingTimeline, meeting id: UUID
    ) async throws -> ChannelRecorder? {
        guard let locale = meta.map({ Locale(identifier: $0.locale) }) else { return nil }
        var stream: (any TranscriptionStream)?
        var streamError: Error?
        do {
            stream = try await engine.start(locale: locale, partials: true)
        } catch {
            streamError = error
        }
        guard meta?.id == id, state.isCapturing, let folder else {
            stream?.cancel()
            return nil
        }
        let recorder = ChannelRecorder(channel: channel, capture: capture, stream: stream, timeline: timeline, now: now)
        recorder.onAnchor = { [weak self] anchors in
            Task { @MainActor in self?.anchorsChanged(channel, anchors) }
        }
        let now = now
        recorder.onLevel = { [weak self] level in
            let heardAt = now()
            Task { @MainActor in self?.levels.record(channel, level: level, at: heardAt) }
        }
        capture.onEngineDied = { [weak self] message in
            Task { @MainActor in self?.captureStopped(channel, message) }
        }
        capture.onWriteFailure = { [weak self] in
            Task { @MainActor in
                if channel == .them { self?.themWriteFailed = true }
                self?.captureStopped(channel, "Audio could not be written to disk")
            }
        }
        recorder.attach()
        do {
            try capture.start(writingTo: folder.audio(channel))
        } catch {
            recorder.detach()
            stream?.cancel()
            throw error
        }
        recorders[channel] = recorder
        if let stream, meta?.locale == locale.identifier {
            consumers[channel] = consume(stream, from: recorder)
        } else if stream != nil || streamError as? TranscriptionError == .speechModelNotInstalled {
            // The language switched while the stream started, or its model installs first; the CAF keeps the audio.
            restartTranscript(channel)
        } else if let streamError {
            livePaused(channel, streamError)
        }
        return recorder
    }

    private func failStart(_ reason: String) async {
        guard transition(.startFailed(reason)) else { return }
        persist()
        let stale = recorders
        recorders = [:]
        consumers = [:]
        restarts = [:]
        for recorder in stale.values {
            _ = await recorder.capture.stop()
            recorder.detach()
            recorder.stream?.cancel()
        }
    }

    // MARK: - Live segments

    private func consume(_ stream: any TranscriptionStream, from recorder: ChannelRecorder) -> Task<String?, Never> {
        Task { [weak self] in
            do {
                for try await segment in stream.segments {
                    // A stream the language switch replaced has nothing left to say.
                    guard recorder.stream === stream else { return nil }
                    self?.receive(segment, from: recorder)
                }
                return nil
            } catch {
                guard recorder.stream === stream else { return nil }
                self?.livePaused(recorder.channel, error)
                return Self.describe(error)
            }
        }
    }

    private func receive(_ segment: Segment, from recorder: ChannelRecorder) {
        let placed = recorder.meetingSegment(segment)
        guard segment.isFinal else { return transcript.setVolatile(placed) }
        save(placed)
    }

    /// The folder first, because it is the source of truth; then the index.
    private func save(_ segment: MeetingSegment) {
        guard !segment.text.isEmpty, let folder, let id = meta?.id else { return }
        transcript.addFinal(segment)
        do { try folder.append(segment) } catch { storageFailed(error) }
        do { try store.insertSegment(segment.record(meetingID: id)) } catch { storageFailed(error) }
    }

    private static let livePausedPrefix = "Live transcript paused: "

    private func livePaused(_ channel: Channel, _ error: Error) {
        guard state.isCapturing else { return }
        recorders[channel]?.stopFeeding()
        if channel == .me, meta?.meStatus == .ok { meta?.meStatus = .transcriptPaused }
        if channel == .them, meta?.themStatus == .ok { meta?.themStatus = .transcriptPaused }
        notices[channel] = Self.livePausedPrefix + "\(Self.describe(error)). "
            + "Audio keeps recording, and the rest is transcribed from it when the meeting ends."
        persist()
    }

    // MARK: - System audio (PRD 02 R7)

    private static let cantHearThem = "Oatmeal can't hear the other side. Your microphone is still recording. "
        + "Allow Oatmeal under System Settings > Privacy & Security > Screen & System Audio Recording, then click Retry."
    /// After stop there is no Retry button, so the notice stops asking for one.
    private static let couldNotHearThem = "Oatmeal couldn't hear the other side during this meeting. "
        + "Allow Oatmeal under System Settings > Privacy & Security > Screen & System Audio Recording before the next one."

    /// Retry on the R7 banner: rebuilds the tap and aggregate while Me keeps recording.
    public func rebuildSystemAudio() {
        guard state.isCapturing else { return }
        guard let held = heldBackThem else {
            systemAudioCapture?.rebuild()
            return
        }
        // Retry after a failed probe or a timed-out start opens Them without probing again; the watchdog catches a grant still missing.
        heldBackThem = nil
        systemAudioFault = nil
        notices[.them] = nil
        meta?.themStatus = .ok
        persist()
        Task { await openThem(timeline: held.timeline, meeting: held.meeting, probing: false) }
    }

    /// A fault is a banner, never `audioFailed`: it clears when audio returns or Retry works.
    private func systemAudioFaultChanged(_ fault: SystemAudioFault?) {
        guard state.isCapturing, !themWriteFailed else { return }
        systemAudioFault = fault
        if fault != nil {
            notices[.them] = Self.cantHearThem
            return
        }
        if notices[.them] == Self.cantHearThem { notices[.them] = nil }
        // A cleared fault means the tap runs again, which revives a Them the engine's death had failed.
        // ponytail: a paused live transcript also reads ok afterwards; keep the cause if that matters.
        if meta?.themStatus == .audioFailed {
            meta?.themStatus = .ok
            persist()
        }
    }

    private func captureStopped(_ channel: Channel, _ message: String) {
        guard state.isCapturing else { return }
        if channel == .me {
            meta?.meStatus = .audioFailed
            notices[.me] = "Microphone stopped: \(message). Audio up to here is kept."
            // A dictation riding this mic finalizes now, as it would on its own engine.
            dictations.allObjects.forEach { $0.sourceEnded(message) }
        } else {
            meta?.themStatus = .audioFailed
            notices[.them] = message
        }
        persist()
    }

    private func anchorsChanged(_ channel: Channel, _ anchors: [ClockAnchor]) {
        // Hops can arrive out of order; anchors only grow, so the longest list is the latest.
        guard meta != nil, anchors.count > meta?.anchors[channel]?.count ?? 0 else { return }
        meta?.anchors[channel] = anchors
        persist()
    }

    // MARK: - Language (owner decision 44)

    /// The EN | PT switch while the meeting records: the meeting takes the new language, and each channel's
    /// transcript starts over in it from the first frame, replacing the lines so far. Typed notes are untouched.
    public func switchLanguage(to locale: Locale) {
        guard state.isCapturing, let current = meta?.locale, current != locale.identifier else { return }
        meta?.locale = locale.identifier
        persist()
        rememberLocale(locale)
        recorders.keys.forEach(restartTranscript)
    }

    /// Drops the channel's stream and lines now, so a stop before the new stream starts transcribes the whole CAF
    /// in the new language. The new stream starts after the channel's previous restart, so two quick switches end
    /// in the second language.
    private func restartTranscript(_ channel: Channel) {
        guard let id = meta?.id, let recorder = recorders[channel] else { return }
        recorder.dropStream()?.cancel()
        consumers[channel] = nil
        dropLines(of: channel)
        let previous = restarts[channel]
        restarts[channel] = Task {
            await previous?.value
            await restart(channel, of: id)
        }
    }

    /// A stream in the meeting's language hears the channel's CAF from the start, then the live audio. A missing
    /// model installs first while the channel keeps recording.
    private func restart(_ channel: Channel, of meeting: UUID) async {
        guard state.isCapturing, let recorder = recorders[channel], let folder, let meta, meta.id == meeting else { return }
        let locale = Locale(identifier: meta.locale)
        let stream: any TranscriptionStream
        do {
            stream = try await startStream(locale: locale, partials: true)
        } catch {
            // A download that fails after the user switched away pauses nothing.
            guard self.meta?.locale == locale.identifier else { return }
            return livePaused(channel, error)
        }
        // A stop meanwhile transcribes the channel from its CAF instead, and a later switch restarts it again.
        guard state.isCapturing, recorders[channel] === recorder, self.meta?.locale == locale.identifier else {
            return stream.cancel()
        }
        let recorded = recorder.takeStream(stream)
        // A transcript paused in another language runs again.
        if notices[channel]?.hasPrefix(Self.livePausedPrefix) == true { notices[channel] = nil }
        if channel == .me, self.meta?.meStatus == .transcriptPaused { self.meta?.meStatus = .ok }
        if channel == .them, self.meta?.themStatus == .transcriptPaused { self.meta?.themStatus = .ok }
        persist()
        consumers[channel] = consume(stream, from: recorder)
        let caf = folder.audio(channel)
        do {
            try await Task.detached { try recorder.catchUp(stream, from: caf, through: recorded) }.value
        } catch {
            // Its consumer pauses the live transcript, and finalizing transcribes the rest from the CAF.
            Log.session.error("meeting transcript catch-up failed: \(error)")
            stream.cancel()
        }
    }

    /// The folder and the index lose the channel's lines too, so a crash now recovers it from the CAF's start.
    private func dropLines(of channel: Channel) {
        transcript.remove(channel)
        guard let folder, let id = meta?.id else { return }
        do { try folder.writeSegments(transcript.finals) } catch { storageFailed(error) }
        do {
            try store.replaceSegments(of: id.uuidString, with: transcript.finals.map { $0.record(meetingID: id) })
        } catch {
            storageFailed(error)
        }
    }

    /// `engine.start`, after installing a missing model through dictation's installer.
    private func startStream(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
        do {
            return try await engine.start(locale: locale, partials: partials)
        } catch TranscriptionError.speechModelNotInstalled {
            guard await modelInstalled(locale) else { throw TranscriptionError.speechModelNotInstalled }
            return try await engine.start(locale: locale, partials: partials)
        }
    }

    /// Waits for the installer, with its progress on the Me banner, the one every meeting has.
    private func modelInstalled(_ locale: Locale) async -> Bool {
        guard let speechModels else { return false }
        var shown: String?
        let progress = speechModels.$states.compactMap { $0[locale.identifier] }.sink { [weak self] state in
            // Only over this download's own last line, or none (both nil before the first): another Me banner,
            // such as the mic stopping, stays.
            guard case .installing(let fraction) = state, let self, self.notices[.me] == shown else { return }
            shown = Self.downloading(locale, fraction)
            self.notices[.me] = shown
        }
        let installed = await speechModels.install(locale).value
        progress.cancel()
        if let shown, notices[.me] == shown { notices[.me] = nil }
        return installed
    }

    /// Apple reports install progress coarsely, so the percentage shows once there is one.
    static func downloading(_ locale: Locale, _ fraction: Double) -> String {
        let language = DictationLanguage(rawValue: locale.identifier)?.displayName ?? locale.identifier
        let percent = fraction > 0 ? " (\(Int(fraction * 100))%)" : ""
        return "Downloading the \(language) speech model\(percent). Audio keeps recording and is transcribed once it is installed."
    }

    // MARK: - Title

    /// Owner decision 20: an unlinked meeting is "Meeting <date> <time>" until its notes are
    /// enhanced, then it takes the model's title. A given or typed title, or a linked event, wins.
    public func adoptEnhancedTitle(_ title: String, meetingID: UUID, folder url: URL) {
        let folder = MeetingFolder(url: url)
        let current = meta?.id == meetingID
        guard var meta = current ? self.meta : folder.readMeta(), meta.acceptsModelTitle(title) else { return }
        meta.title = title
        if current {
            self.meta = meta
            persist()
        } else {
            write(meta, to: folder)
        }
    }

    /// Delete meeting. The coordinator first lets go of its own meeting, so neither Retry
    /// nor a late model title can write the row back. A meeting recording or finishing stays.
    public func deleteMeeting(_ meetingID: UUID) throws {
        if meta?.id == meetingID {
            guard transition(.deleted) else { throw MeetingDeletionError.inProgress }
            meta = nil
            folder = nil
            transcript = MeetingTranscript()
            notices = [:]
            storageError = nil
            systemAudioFault = nil
        }
        try store.deleteMeeting(id: meetingID.uuidString)
    }

    /// A title the user typed goes to meta.json and the row, and the model's title never replaces it.
    public func renameMeeting(_ meetingID: UUID, folder url: URL, to title: String) {
        let folder = MeetingFolder(url: url)
        let current = meta?.id == meetingID
        guard var meta = current ? self.meta : folder.readMeta(), meta.rename(title) else { return }
        if current {
            self.meta = meta
            persist()
        } else {
            write(meta, to: folder)
        }
    }

    // MARK: - Dictation during a meeting

    /// A capture for a dictation that starts mid-meeting: it subscribes to the
    /// meeting's mic engine, so one engine owns the device (PRD 02 R11). Nil when
    /// no meeting is capturing, and dictation opens its own engine as before.
    public func dictationCapture() -> (AudioCapturing & AudioBufferSource)? {
        guard state.isCapturing, let me = recorders[.me] else { return nil }
        let capture = SubscriberCapture(source: me.capture)
        dictations.add(capture)
        return capture
    }

    // MARK: - Stop

    public func checkSilence() async {
        guard state == .recording,
              let lastHeard = recorders.values.map(\.lastHeardAt).max(),
              now().timeIntervalSince(lastHeard) >= Self.silenceLimit
        else { return }
        await stop(.silence)
    }

    /// Quit runs the normal stop path (PRD 02 R14). The cap keeps a stuck engine
    /// from holding the app open; launch recovery finishes whatever is left.
    /// Returns false when no meeting is recording, so the app quits at once.
    public func stopForQuit(cap: Duration = .seconds(10), then reply: @escaping @MainActor () -> Void) -> Bool {
        guard state.isCapturing else { return false }
        var replied = false
        let replyOnce = {
            guard !replied else { return }
            replied = true
            reply()
        }
        Task {
            await stop(.quit)
            replyOnce()
        }
        Task {
            try? await Task.sleep(for: cap)
            replyOnce()
        }
        return true
    }

    /// The Mac going to sleep stops the meeting (PRD 02 R14). The app passes NSWorkspace's center, which posts willSleep.
    public func stopOnSleep(notifiedBy center: NotificationCenter) {
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.stop(.sleep) }
        }
    }

    public func stop(_ reason: StopReason) async {
        guard transition(.stop(reason)) else { return }
        if notices[.them] == Self.cantHearThem { notices[.them] = Self.couldNotHearThem }
        silenceWatch?.cancel()
        silenceWatch = nil
        meta?.stopReason = reason
        meta?.endedAt = now()
        persist()
        for dictation in dictations.allObjects {
            dictation.sourceEnded("The meeting ended, so its microphone stopped")
        }
        let active = recorders
        recorders = [:]
        // Both captures stop before either transcript finishes, so the channels end together.
        for recorder in active.values {
            _ = await recorder.capture.stop()
            recorder.detach()
        }
        // A switch or a model install hands its stream the rest of the audio before the streams finish.
        for restart in restarts.values { await restart.value }
        restarts = [:]
        let live = consumers
        consumers = [:]
        var incomplete: [Channel] = []
        for channel in [Channel.me, .them] {
            guard let recorder = active[channel] else { continue }
            try? await recorder.stream?.finish()
            // The consumer's result, not finish(), says whether every final arrived.
            let liveFailure = await live[channel]?.value
            if recorder.stream == nil || liveFailure != nil { incomplete.append(channel) }
        }
        transcript.clearVolatile()
        finishFinalizing(await transcribeRemainder(of: incomplete))
    }

    // MARK: - Finalizing from disk

    /// From failed: transcribes what each channel's CAF holds past its last stored final.
    public func retry() async {
        guard transition(.retry) else { return }
        notices = [:]
        persist()
        finishFinalizing(await transcribeRemainder(of: [.me, .them]))
    }

    /// The workspace's Retry, for any failed meeting (PRD 02 R14). A past one becomes the current meeting first,
    /// as launch recovery's does, so it takes the same path. A meeting recording or finishing keeps the coordinator.
    public func retry(_ meetingID: UUID, folder url: URL) async throws {
        if meta?.id != meetingID {
            guard !state.isCapturing, state != .finalizing else { throw MeetingRetryError.anotherMeetingInProgress }
            guard !recovering else { throw MeetingRetryError.recovering }
            let folder = MeetingFolder(url: url)
            guard let meta = folder.readMeta() else { throw CocoaError(.fileReadCorruptFile) }
            // The row can lag meta.json, the source of truth.
            guard MeetingStateMachine.next(meta.state, on: .retry) != nil else { throw MeetingRetryError.nothingToRetry }
            hold(folder, meta)
        }
        await retry()
    }

    /// The workspace's failure and channel lines (PRD 05). The current meeting shows its live state while the floating
    /// controller is hidden; any other meeting shows its stored state, so a past failure still offers Retry.
    public func workspaceNotice(meetingID: String, stored: MeetingState?, controllerVisible: Bool) -> MeetingNotice? {
        guard meta?.id.uuidString == meetingID else {
            return stored.flatMap {
                MeetingNotice.forWorkspace(controllerClosed: true, state: $0, notices: [:], storageError: nil, systemAudioFault: nil)
            }
        }
        return MeetingNotice.forWorkspace(
            controllerClosed: !controllerVisible, state: state, notices: notices, storageError: storageError,
            systemAudioFault: systemAudioFault)
    }

    private func finishFinalizing(_ unfinished: [Channel: String]) {
        guard transition(.finalized(unfinished: unfinished)) else { return }
        if state == .done, meta?.keepAudio == false { folder?.deleteAudio() }
        persist()
    }

    /// Each channel's CAF from the end of its last stored final, so nothing the live
    /// stream missed is lost and nothing it stored is repeated. Returns the channels
    /// that could not be completed, with the reason.
    private func transcribeRemainder(of channels: [Channel]) async -> [Channel: String] {
        guard let folder, let meta else { return [:] }
        var unfinished: [Channel: String] = [:]
        for channel in channels where FileManager.default.fileExists(atPath: folder.audio(channel).path) {
            let clock = ChannelClock(anchors: meta.anchors[channel] ?? [])
            let lastEnd = transcript.finals.filter { $0.channel == channel }.map(\.end).max()
            do {
                let stream = try await startStream(locale: Locale(identifier: meta.locale), partials: false)
                let segments = try await Self.transcribe(
                    folder.audio(channel), from: lastEnd.map(clock.streamTime) ?? 0, with: stream)
                for segment in segments {
                    save(MeetingSegment(
                        channel: channel, start: clock.meetingTime(segment.start), end: clock.meetingTime(segment.end),
                        text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
                        engineID: segment.engineID, confidence: segment.confidence))
                }
            } catch {
                unfinished[channel] = Self.describe(error)
            }
        }
        return unfinished
    }

    /// Finals from `offset` seconds to the end of a CAF, timed from the file's start.
    nonisolated static func transcribe(
        _ url: URL, from offset: Double, with stream: any TranscriptionStream
    ) async throws -> [Segment] {
        let finals = Task {
            try await stream.segments.reduce(into: [Segment]()) { if $1.isFinal { $0.append($1) } }
        }
        do {
            try feed(url, from: offset, into: stream)
            try await stream.finish()
        } catch {
            stream.cancel()
            throw error
        }
        return try await finals.value.map {
            Segment(start: $0.start + offset, end: $0.end + offset, text: $0.text, isFinal: true,
                    confidence: $0.confidence, engineID: $0.engineID)
        }
    }

    /// Feeds a CAF in 1 s buffers from `offset` seconds to `end`, or to the end of the file.
    nonisolated static func feed(
        _ url: URL, from offset: Double, to end: Double? = nil, into stream: any TranscriptionStream
    ) throws {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        let last = end.map { min(file.length, AVAudioFramePosition(($0 * rate).rounded())) } ?? file.length
        file.framePosition = min(last, AVAudioFramePosition(offset * rate))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate))
        else { throw CocoaError(.fileReadCorruptFile) }
        while file.framePosition < last {
            let frames = min(AVAudioFramePosition(buffer.frameCapacity), last - file.framePosition)
            do {
                try file.read(into: buffer, frameCount: AVAudioFrameCount(frames))
            } catch {
                // A kill can tear the last packet; everything before it is good audio.
                Log.session.warning("meeting CAF read stopped early: \(error)")
                break
            }
            guard buffer.frameLength > 0 else { break }
            stream.feed(buffer)
        }
    }

    // MARK: - Launch recovery

    /// Reindexes every meeting folder, then finalizes the most recent interrupted
    /// meeting from disk; older ones become failed(interrupted) with audio kept
    /// (PRD 02 R14, architecture section 7.5).
    public func recoverInterruptedMeetings() async {
        guard state == .idle else { return }
        recovering = true
        defer { recovering = false }
        // Listed before the first suspension, so a delete, rename or notes edit made during the reindex comes after it.
        let folders = MeetingFolder.list(in: root)
        let interrupted = await Task.detached(priority: .utility) { [root, store] in
            Self.reindex(folders, into: store)
            return MeetingFolder.all(in: root).filter { [.armed, .recording, .finalizing].contains($0.1.status) }.map(\.0)
        }.value
            // Re-read in the same main-actor turn as the writes below, so no delete or rename lands between read and write.
            .compactMap { folder in folder.readMeta().map { (folder, $0) } }
        for (folder, var meta) in interrupted.dropLast() {
            guard let next = MeetingStateMachine.next(meta.state, on: .abandonAfterCrash) else { continue }
            meta.record(next)
            write(meta, to: folder)
        }
        guard let last = interrupted.last, state == .idle else { return }
        let (folder, meta) = last
        Log.session.info("recovering interrupted meeting \(meta.id.uuidString, privacy: .public)")
        hold(folder, meta)
        guard transition(.resumeAfterCrash) else { return }
        persist()
        finishFinalizing(await transcribeRemainder(of: [.me, .them]))
    }

    /// Makes a stored meeting the current one, with the finals it already has.
    private func hold(_ folder: MeetingFolder, _ meta: MeetingMeta) {
        self.folder = folder
        self.meta = meta
        state = meta.state
        transcript = MeetingTranscript(finals: folder.readSegments())
        notices = [:]
        storageError = nil
        systemAudioFault = nil
    }

    /// Each folder's files are read inside the write that stores its rows (`HistoryStore.reindexMeeting`).
    /// ponytail: rewrites every meeting's rows at each launch; compare row counts
    /// first if launch time grows with the number of meetings.
    nonisolated private static func reindex(_ folders: [MeetingFolder], into store: HistoryStore) {
        var ids: Set<String> = []
        do {
            for folder in folders {
                try store.reindexMeeting { _ in
                    guard let meta = folder.readMeta() else { return nil }
                    ids.insert(meta.id.uuidString)
                    return folder.rows(meta)
                }
            }
            try store.deleteMeetings(notIn: ids)
        } catch {
            Log.history.error("meeting reindex failed: \(error)")
        }
    }

    // MARK: - State and persistence

    @discardableResult
    private func transition(_ event: MeetingEvent) -> Bool {
        guard let next = MeetingStateMachine.next(state, on: event) else {
            Log.session.info("meeting event \(String(describing: event), privacy: .public) ignored in \(String(describing: self.state), privacy: .public)")
            return false
        }
        state = next
        meta?.record(next)
        return true
    }

    private func persist() {
        guard let meta, let folder else { return }
        write(meta, to: folder)
    }

    private func write(_ meta: MeetingMeta, to folder: MeetingFolder) {
        do { try folder.writeMeta(meta) } catch { storageFailed(error) }
        do { try store.upsertMeeting(meta.record(folder: folder.url)) } catch { storageFailed(error) }
    }

    private func storageFailed(_ error: Error) {
        Log.history.error("meeting storage write failed: \(error)")
        storageError = "Couldn't save part of this meeting: \(error.localizedDescription)"
    }

    nonisolated static func describe(_ error: Error) -> String {
        switch error as? TranscriptionError {
        case .speechModelNotInstalled?: return "the on-device speech model for this language is not installed"
        case .speechLocaleUnsupported?: return "this Mac can't transcribe this language on device"
        default: return error.localizedDescription
        }
    }
}
