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

/// Two columns with push navigation (PRD 05 Main window): the sidebar beside a
/// detail column that shows the meeting list, or the meeting opened from it.
struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var coordinator: MeetingCoordinator
    let onRetry: (DictationRecord) -> Void
    let openSettings: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            LibrarySidebar(model: model)
                .frame(width: 240)
            OMHairline(.vertical)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 1120, minHeight: 720)
        .background(Color.om.paper)
        .sheet(item: $model.openDictation) { record in
            RecordDetailSheet(
                record: record,
                onRetry: { onRetry(record) },
                onDelete: {
                    model.store.delete(id: record.id, removeFolder: true)
                    model.openDictation = nil
                })
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.section {
        case .dictations:
            HistoryPane(store: model.store, onRetry: onRetry)
        case .meetings(let filter):
            if let open = model.openMeeting {
                MeetingWorkspaceView(
                    model: model, coordinator: coordinator, meetings: model.meetingController, open: open,
                    openSettings: openSettings)
                    .id(open.id)
            } else {
                MeetingListView(model: model, coordinator: coordinator, filter: filter)
            }
        }
    }
}

/// Leaf lockup, the library filters, "Coming up" and "Dictations", over a footer.
private struct LibrarySidebar: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: OMSpacing.s2) {
                OatLeafMark(size: 18, tint: Color.om.ink)
                Text("Oatmeal")
                    .font(Font.om.sectionTitle)
                    .foregroundStyle(Color.om.ink)
            }
            .padding(.horizontal, OMSpacing.s5)
            .padding(.top, OMSpacing.s4)
            .padding(.bottom, OMSpacing.s4)

            ScrollView {
                VStack(alignment: .leading, spacing: OMSpacing.s5) {
                    VStack(alignment: .leading, spacing: OMSpacing.s1) {
                        ForEach(LibraryFilter.allCases, id: \.self) { filter in
                            SidebarRow(
                                title: filter.title, symbol: filter.symbol,
                                badge: badge(model.filtered(filter).count),
                                isSelected: model.section == .meetings(filter)
                            ) { model.section = .meetings(filter) }
                        }
                    }
                    if model.calendarAccess {
                        comingUp
                    }
                    SidebarRow(title: "Dictations", symbol: "waveform", badge: nil, isSelected: model.section == .dictations) {
                        model.section = .dictations
                    }
                }
                .padding(.horizontal, OMSpacing.s3)
                .padding(.bottom, OMSpacing.s4)
            }
            .scrollIndicators(.hidden)

            OMHairline()
            HStack(spacing: OMSpacing.s2) {
                Image(systemName: "lock.fill")
                    .font(Font.om.symbol(10))
                    .foregroundStyle(Color.om.ink2)
                Text(Library.footer(count: model.meetings.count))
                    .font(Font.om.meta)
                    .foregroundStyle(Color.om.ink2)
            }
            .padding(.horizontal, OMSpacing.s5)
            .padding(.vertical, OMSpacing.s3)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color.om.paper2)
    }

    /// Today's remaining events with two or more people. A click starts a meeting linked to the event.
    private var comingUp: some View {
        VStack(alignment: .leading, spacing: OMSpacing.s1) {
            OMEyebrow("Coming up", color: Color.om.ink2)
                .padding(.horizontal, OMSpacing.s3)
                .padding(.bottom, OMSpacing.s1)
            if model.comingUp.isEmpty {
                Text("No more meetings today.")
                    .font(Font.om.caption)
                    .foregroundStyle(Color.om.ink2)
                    .padding(.horizontal, OMSpacing.s3)
            }
            ForEach(model.comingUp, id: \.id) { event in
                ComingUpRow(event: event) { model.startMeeting(for: event) }
            }
        }
    }

    private func badge(_ count: Int) -> String? {
        count == 0 ? nil : "\(count)"
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    let badge: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: OMSpacing.s2) {
                Image(systemName: symbol)
                    .font(Font.om.symbol(12, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.om.ink : Color.om.ink2)
                    .frame(width: 14)
                Text(title)
                    .font(Font.om.body)
                    .foregroundStyle(isSelected ? Color.om.ink : Color.om.ink2)
                Spacer(minLength: OMSpacing.s1)
                if let badge {
                    Text(badge)
                        .font(Font.om.meta)
                        .foregroundStyle(Color.om.ink2)
                }
            }
            .padding(.horizontal, OMSpacing.s2)
            .padding(.vertical, OMSpacing.s1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: OMRadius.sm).fill(isSelected ? Color.om.card : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ComingUpRow: View {
    let event: CalendarEventSnapshot
    let start: () -> Void

    var body: some View {
        Button(action: start) {
            HStack(alignment: .firstTextBaseline, spacing: OMSpacing.s2) {
                Text(event.start.formatted(Date.FormatStyle().hour().minute()))
                    .font(Font.om.meta)
                    .foregroundStyle(Color.om.ink2)
                    .frame(width: 44, alignment: .leading)
                Text(MeetingDetection.title(of: event))
                    .font(Font.om.body)
                    .foregroundStyle(Color.om.ink)
                    .lineLimit(1)
            }
            .padding(.horizontal, OMSpacing.s2)
            .padding(.vertical, OMSpacing.s1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Start a meeting linked to this event")
    }
}

private extension LibraryFilter {
    var symbol: String {
        switch self {
        case .all: "tray.full"
        case .today: "calendar"
        case .unreviewed: "sparkles"
        }
    }
}
