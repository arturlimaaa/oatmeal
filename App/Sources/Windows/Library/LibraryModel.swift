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
import Foundation
import OatmealCore

/// The main window's state: the sidebar selection, the meeting rows, the meeting
/// pushed over the list, and search. Meetings start through `MeetingController`.
@MainActor
final class LibraryModel: ObservableObject {
    enum Section: Hashable {
        case meetings(LibraryFilter)
        case dictations
    }

    /// The meeting pushed over the list. `startSeconds` scrolls its transcript to a search hit or a cited
    /// line, and `channel`, when known, tells a Me line from a Them line that starts with it.
    struct OpenMeeting: Equatable {
        var id: String
        var startSeconds: Double?
        var channel: Channel?
    }

    @Published var section: Section = .meetings(.all) {
        didSet { if section != oldValue { openMeeting = nil } }
    }
    @Published var openMeeting: OpenMeeting? {
        didSet {
            guard openMeeting?.id != oldValue?.id else { return }
            openNotes = openMeeting.flatMap { notes(for: $0.id) }
            workspaceError = nil
            // Back shows the hits again, and a review choice that left the pending count alone posted no reload.
            if openMeeting == nil, !query.isEmpty { runSearch() }
        }
    }
    /// The opened meeting's notes. The meeting being recorded shares `MeetingController`'s.
    @Published private(set) var openNotes: MeetingNotes?
    @Published var workspaceError: String?
    @Published var selectedMeetingID: String?
    @Published var openDictation: DictationRecord?
    @Published private(set) var meetings: [LibraryMeeting] = []
    @Published private(set) var calendarAccess = false
    @Published private(set) var comingUp: [CalendarEventSnapshot] = []
    @Published var query = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    @Published private(set) var results: [SearchResultGroup] = []

    let store: HistoryStore
    let meetingController: MeetingController
    /// One `MeetingNotes` per meeting for the window's lifetime, the stop path's included.
    private let notesCache: MeetingNotesCache
    private let calendarService = CalendarService()
    private var searchTask: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []

    init(store: HistoryStore, meetingController: MeetingController) {
        self.store = store
        self.meetingController = meetingController
        let coordinator = meetingController.coordinator
        notesCache = MeetingNotesCache { meetingID, folder in
            let notes = MeetingNotes(meetingID: meetingID, folder: folder, store: store, makeClient: MeetingNotes.configuredClient)
            notes.onEnhanced = { note in
                guard let title = note.blocks.first(where: { $0.section == .title })?.text else { return }
                coordinator.adoptEnhancedTitle(title, meetingID: meetingID, folder: folder)
            }
            return notes
        }
        // A past meeting the coordinator takes back for Retry swaps to the stop path's notes in the same turn,
        // so its workspace shows their enhancement and no stale copy can overwrite notes.md later.
        meetingController.$notes.compactMap { $0 }
            .sink { [weak self] notes in
                self?.notesCache.adopt(notes)
                if self?.openMeeting?.id == notes.meetingID.uuidString { self?.openNotes = notes }
            }
            .store(in: &observers)
        // Starting, stopping and the model's title all change a meeting row; dictations change search results.
        coordinator.$state.map { _ in () }
            .merge(with: coordinator.$meta.map { _ in () })
            .merge(with: NotificationCenter.default.publisher(for: .gtHistoryDidChange).map { _ in () })
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.reload() }
            .store(in: &observers)
        // An event leaves "Coming up" when it ends, even if nothing else changes.
        Timer.publish(every: 60, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.reloadComingUp() }
            .store(in: &observers)
    }

    var liveMeetingID: String? {
        let coordinator = meetingController.coordinator
        return coordinator.state.isCapturing ? coordinator.meta?.id.uuidString : nil
    }

    func reload() {
        meetings = store.libraryMeetings()
        reloadComingUp()
        if !results.isEmpty || !query.isEmpty { runSearch() }
    }

    func filtered(_ filter: LibraryFilter) -> [LibraryMeeting] {
        filter.apply(to: meetings, now: Date(), calendar: .current)
    }

    func meeting(id: String) -> LibraryMeeting? {
        meetings.first { $0.id == id }
    }

    func newMeeting() {
        meetingController.startMeeting(title: nil, origin: .manual, event: nil)
    }

    func startMeeting(for event: CalendarEventSnapshot) {
        meetingController.startMeeting(title: MeetingDetection.title(of: event), origin: .calendar, event: event)
    }

    func openMeeting(id: String, at startSeconds: Double? = nil, channel: Channel? = nil) {
        selectedMeetingID = id
        openMeeting = OpenMeeting(id: id, startSeconds: startSeconds, channel: channel)
    }

    func open(_ hit: SearchHit) {
        switch hit.source {
        case .dictation: openDictation = store.dictationRecord(id: hit.id)
        case .transcript: openMeeting(id: hit.id, at: hit.startSeconds)
        case .note, .enhancedNote: openMeeting(id: hit.id)
        }
    }

    /// Enhance notes: one request built from the stored transcript, for any meeting. `replacingReview`
    /// carries the user's confirmation that edits and review choices may be replaced.
    func enhance(_ notes: MeetingNotes, replacingReview: Bool = false) {
        guard let request = request(for: notes) else { return }
        Task {
            await notes.enhance(request, replacingReview: replacingReview)
            reload()
        }
    }

    /// Show request (PRD 03 R10): what Enhance notes would send, key redacted, or why it cannot be shown.
    func requestPreview(_ notes: MeetingNotes) -> String {
        guard let request = request(for: notes) else { return "This meeting is no longer stored." }
        do {
            return try notes.requestPreview(for: request)
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func request(for notes: MeetingNotes) -> MeetingNotes.Request? {
        let id = notes.meetingID.uuidString
        guard let record = meeting(id: id)?.record else { return nil }
        return MeetingNotes.Request(meeting: record, segments: (try? store.segmentRecords(of: id)) ?? [])
    }

    /// A typed title always wins over the model's (owner decision 20).
    func rename(_ id: String, to title: String) {
        guard let uuid = UUID(uuidString: id), let folder = folder(of: id) else { return }
        meetingController.coordinator.renameMeeting(uuid, folder: folder, to: title)
        reload()
    }

    /// The workspace's Retry, for the current meeting or a past failed one (PRD 02 R14).
    func retry(_ id: String) {
        guard let uuid = UUID(uuidString: id), let folder = folder(of: id) else { return }
        workspaceError = nil
        Task {
            do {
                try await meetingController.coordinator.retry(uuid, folder: folder)
            } catch {
                workspaceError = "Couldn't retry: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
    }

    /// Through the coordinator, which first lets go of the meeting when it is its own.
    func deleteMeeting(_ id: String) {
        guard let uuid = UUID(uuidString: id) else { return }
        do {
            try meetingController.coordinator.deleteMeeting(uuid)
            notesCache.forget(uuid)
            openMeeting = nil
            reload()
        } catch {
            workspaceError = "Couldn't delete the meeting: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    private func folder(of id: String) -> URL? {
        let coordinator = meetingController.coordinator
        if coordinator.meta?.id.uuidString == id { return coordinator.folderURL }
        return meeting(id: id).map { URL(fileURLWithPath: $0.record.folder, isDirectory: true) }
    }

    private func notes(for id: String) -> MeetingNotes? {
        guard let uuid = UUID(uuidString: id), let folder = folder(of: id) else { return nil }
        return notesCache.notes(for: uuid, folder: folder)
    }

    private func reloadComingUp() {
        calendarAccess = CalendarService.hasFullAccess
        guard calendarAccess else { return comingUp = [] }
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return }
        comingUp = MeetingDetection.comingUp(
            calendarService.events(startingFrom: today, to: tomorrow), now: now, calendar: calendar)
    }

    /// PRD 06 R5: results refresh 150 ms after the last keystroke.
    private func scheduleSearch() {
        searchTask?.cancel()
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return results = [] }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.runSearch()
        }
    }

    private func runSearch() {
        results = SearchResultGroup.grouped(store.search(query))
    }
}
