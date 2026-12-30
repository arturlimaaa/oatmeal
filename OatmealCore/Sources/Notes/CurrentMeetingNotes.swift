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

/// The notes of the meeting being recorded (PRD 03 R2): one `MeetingNotes` from the meeting's start, so the workspace
/// and the stop path share it, and one enhancement each time the meeting reaches done, from its stored rows. Plain
/// signals drive it, so Notes never depends on MeetingSession.
@MainActor
public final class CurrentMeetingNotes: ObservableObject {
    @Published public private(set) var notes: MeetingNotes?
    private let store: HistoryStore
    private let make: @MainActor (UUID, URL) -> MeetingNotes
    private let adoptTitle: @MainActor (String, UUID, URL) -> Void
    private var observers: Set<AnyCancellable> = []

    /// `meetings` gives the current meeting after each change and `done` each meeting that finished, once its rows are written.
    /// `adoptTitle` takes the model's title for a meeting and its folder (owner decision 20).
    public init(
        store: HistoryStore, meetings: AnyPublisher<(id: UUID, folder: URL)?, Never>, done: AnyPublisher<UUID, Never>,
        make: @escaping @MainActor (UUID, URL) -> MeetingNotes, adoptTitle: @escaping @MainActor (String, UUID, URL) -> Void
    ) {
        self.store = store
        self.make = make
        self.adoptTitle = adoptTitle
        meetings.sink { [weak self] in self?.follow($0) }.store(in: &observers)
        done.sink { [weak self] in self?.enhance($0) }.store(in: &observers)
    }

    /// Makes `meeting`'s notes current. A click's start calls it before the window asks, so both share one.
    public func follow(_ meeting: (id: UUID, folder: URL)?) {
        guard let meeting else { return notes = nil }
        guard notes?.meetingID != meeting.id else { return }
        let notes = make(meeting.id, meeting.folder)
        notes.onEnhanced = { [adoptTitle] note in
            guard let title = note.blocks.first(where: { $0.section == .title })?.text else { return }
            adoptTitle(title, meeting.id, meeting.folder)
        }
        self.notes = notes
    }

    /// The same request Enhance notes builds, so the stop path sends what the workspace shows.
    private func enhance(_ meetingID: UUID) {
        let id = meetingID.uuidString
        guard let notes, notes.meetingID == meetingID, let meeting = try? store.meetingRecord(id: id) else { return }
        let request = MeetingNotes.Request(meeting: meeting, segments: (try? store.segmentRecords(of: id)) ?? [])
        Task { await notes.enhance(request) }
    }
}
