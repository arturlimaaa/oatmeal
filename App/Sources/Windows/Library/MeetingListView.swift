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

import DesignSystem
import OatmealCore
import SwiftUI

/// The detail column's library: a toolbar with search and "New meeting", the page
/// head, and meetings grouped by day (PRD 05 Main window). A query swaps the
/// list for search results (PRD 06 R5).
struct MeetingListView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var coordinator: MeetingCoordinator
    let filter: LibraryFilter
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            OMHairline()
            if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                pageHead
                OMHairline()
                list
            } else {
                SearchResultsView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.om.paper)
    }

    private var meetings: [LibraryMeeting] { model.filtered(filter) }

    private var toolbar: some View {
        HStack(spacing: OMSpacing.s3) {
            HStack(spacing: OMSpacing.s2) {
                Image(systemName: "magnifyingglass")
                    .font(Font.om.symbol(12))
                    .foregroundStyle(Color.om.ink3)
                TextField("Search transcripts, people, notes…", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(Font.om.body)
                    .foregroundStyle(Color.om.ink)
                    .focused($searchFocused)
                    .onExitCommand {
                        model.query = ""
                        searchFocused = false
                    }
                OMKbd("⌘K")
            }
            .padding(.horizontal, OMSpacing.s3)
            .padding(.vertical, OMSpacing.s2)
            .background(Color.om.card, in: RoundedRectangle(cornerRadius: OMRadius.sm))
            .overlay(RoundedRectangle(cornerRadius: OMRadius.sm).strokeBorder(Color.om.line, lineWidth: OMHairlineWidth.standard))
            .frame(maxWidth: 420)
            Spacer(minLength: 0)
            OMButton(variant: .primary, action: model.newMeeting) {
                HStack(spacing: OMSpacing.s1) {
                    Image(systemName: "plus").font(Font.om.symbol(11, weight: .semibold))
                    Text("New meeting")
                }
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(coordinator.state.isCapturing)
        }
        .padding(.horizontal, OMSpacing.s5)
        .padding(.vertical, OMSpacing.s3)
        .background {
            // ⌘K focuses search from anywhere in the list.
            Button("Search") { searchFocused = true }
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var pageHead: some View {
        VStack(alignment: .leading, spacing: OMSpacing.s2) {
            OMEyebrow("Library")
            Text(filter.title)
                .font(OatmealTypography.serif(48))
                .foregroundStyle(Color.om.ink)
                .lineLimit(1)
            Text(Library.metaLine(meetings))
                .font(Font.om.meta)
                .foregroundStyle(Color.om.ink3)
        }
        .padding(.horizontal, OMSpacing.s6)
        .padding(.top, OMSpacing.s5)
        .padding(.bottom, OMSpacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A `List` so ↑ and ↓ move the selection and Return opens it (PRD 05 Accessibility).
    @ViewBuilder private var list: some View {
        let meetings = self.meetings
        if meetings.isEmpty {
            emptyState
        } else {
            List(selection: $model.selectedMeetingID) {
                ForEach(Library.days(meetings, calendar: .current), id: \.start) { day in
                    Section {
                        ForEach(day.meetings) { meeting in
                            MeetingRow(
                                startDate: meeting.record.startedAt, endDate: meeting.record.endedAt,
                                title: meeting.record.title, peopleLine: people(meeting.record),
                                tag: meeting.record.status == MeetingMeta.Status.failed.rawValue ? "Failed" : nil,
                                isLive: meeting.id == model.liveMeetingID,
                                isSelected: model.selectedMeetingID == meeting.id
                            ) { model.openMeeting(id: meeting.id) }
                            .tag(meeting.id)
                            .listRowInsets(EdgeInsets(top: 0, leading: OMSpacing.s2, bottom: 0, trailing: OMSpacing.s2))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    } header: {
                        HStack(spacing: OMSpacing.s3) {
                            OMEyebrow(Library.dayLabel(day.start, now: Date(), calendar: .current))
                            OMHairline()
                        }
                        .padding(.horizontal, OMSpacing.s3)
                        .padding(.top, OMSpacing.s4)
                        .padding(.bottom, OMSpacing.s1)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self, menu: { _ in }) { ids in
                if let id = ids.first { model.openMeeting(id: id) }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: OMSpacing.s3) {
            Image(systemName: "tray")
                .font(Font.om.symbol(22))
                .foregroundStyle(Color.om.ink3)
            Text(emptyCopy.title)
                .font(Font.om.sectionTitle)
                .foregroundStyle(Color.om.ink)
            Text(emptyCopy.detail)
                .font(Font.om.caption)
                .foregroundStyle(Color.om.ink3)
        }
        .padding(OMSpacing.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyCopy: LibraryEmptyState { filter.emptyState(libraryIsEmpty: model.meetings.isEmpty) }

    private func people(_ record: MeetingRecord) -> String? {
        guard let names = record.calendarAttendees, !names.isEmpty else { return nil }
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(shown) +\(names.count - 3)" : shown
    }
}

/// Hits grouped by the meeting or dictation they open, best group first.
private struct SearchResultsView: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: OMSpacing.s5) {
                if model.results.isEmpty {
                    Text("No matches for “\(model.query)”.")
                        .font(Font.om.body)
                        .foregroundStyle(Color.om.ink3)
                }
                ForEach(model.results, id: \.target) { group in
                    VStack(alignment: .leading, spacing: OMSpacing.s2) {
                        header(group.target)
                        ForEach(Array(group.hits.enumerated()), id: \.offset) { _, hit in
                            Button { model.open(hit) } label: { SearchHitRow(hit: hit) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(OMSpacing.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func header(_ target: SearchResultGroup.Target) -> some View {
        switch target {
        case .meeting(let id):
            let record = model.meeting(id: id)?.record
            title(record?.title ?? "Meeting", date: record?.startedAt)
        case .dictation(let id):
            let record = model.store.dictationRecord(id: id)
            title(["Dictation", record?.targetAppName].compactMap { $0 }.joined(separator: " · "), date: record?.startedAt)
        }
    }

    private func title(_ text: String, date: Date?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: OMSpacing.s3) {
            Text(text)
                .font(Font.om.rowTitle)
                .foregroundStyle(Color.om.ink)
                .lineLimit(1)
            if let date {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(Font.om.meta)
                    .foregroundStyle(Color.om.ink3)
            }
        }
    }
}

/// One hit: its source label, where it sits in a transcript, and a snippet with matches on an `oat` fill.
private struct SearchHitRow: View {
    let hit: SearchHit

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: OMSpacing.s3) {
            OMEyebrow(hit.source.label)
                .frame(width: 104, alignment: .leading)
            if let start = hit.startSeconds {
                Text(Duration.seconds(start).formatted(.time(pattern: .minuteSecond)))
                    .font(Font.om.meta)
                    .foregroundStyle(Color.om.ink3)
                let me = Channel(rawValue: hit.channel ?? "") == .me
                Text(me ? "Me" : "Them")
                    .font(Font.om.meta)
                    .foregroundStyle(me ? OatmealSpeakerColor.me : OatmealSpeakerColor.them)
            }
            Text(snippet)
                .font(Font.om.body)
                .foregroundStyle(Color.om.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, OMSpacing.s3)
        .padding(.vertical, OMSpacing.s2)
        .background(RoundedRectangle(cornerRadius: OMRadius.sm).fill(Color.om.card))
        .contentShape(Rectangle())
    }

    /// `oat` fails contrast as text, so a match is ink on an oat fill (PRD 06 R5).
    private var snippet: AttributedString {
        hit.snippetParts.reduce(into: AttributedString()) { text, part in
            var run = AttributedString(part.text)
            if part.isMatch { run.backgroundColor = Color.om.oat }
            text += run
        }
    }
}
