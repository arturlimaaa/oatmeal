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

import SwiftUI

// MARK: - MeetingRow

/// Library row used under day-group eyebrows. Four columns:
/// `[mono start time] [serif title + people line + optional LIVE pill] [tag chip] [mono duration]`.
///
/// The row is deliberately flat — no card, no border by default. The selected
/// state gets a faint `card` wash so the row still feels like it belongs to
/// the list rather than snapping out of it.
public struct MeetingRow: View {
    public var startDate: Date
    public var endDate: Date?
    public var title: String
    public var peopleLine: String?
    public var tag: String?
    public var isLive: Bool
    public var isSelected: Bool
    public var action: () -> Void

    @State private var isHovered = false

    public init(
        startDate: Date,
        endDate: Date? = nil,
        title: String,
        peopleLine: String? = nil,
        tag: String? = nil,
        isLive: Bool = false,
        isSelected: Bool = false,
        action: @escaping () -> Void
    ) {
        self.startDate = startDate
        self.endDate = endDate
        self.title = title
        self.peopleLine = peopleLine
        self.tag = tag
        self.isLive = isLive
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 16) {
                Text(timeLabel)
                    .font(.om.meta)
                    .foregroundStyle(Color.om.ink3)
                    .frame(width: 60, alignment: .leading)
                    .padding(.top, 3)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(title)
                            .font(.om.rowTitle)
                            .foregroundStyle(Color.om.ink)
                            .lineLimit(1)
                        if isLive {
                            LivePill()
                        }
                    }
                    if let peopleLine, !peopleLine.isEmpty {
                        Text(peopleLine)
                            .font(.om.caption)
                            .foregroundStyle(Color.om.ink3)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 12)

                if let tag, !tag.isEmpty {
                    Text(tag)
                        .font(.om.meta)
                        .foregroundStyle(Color.om.ink2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.om.paper3, in: RoundedRectangle(cornerRadius: 4))
                        .padding(.top, 2)
                }

                Text(durationLabel)
                    .font(.om.meta)
                    .foregroundStyle(Color.om.ink3)
                    .frame(width: 44, alignment: .trailing)
                    .padding(.top, 3)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .clipShape(RoundedRectangle(cornerRadius: OMRadius.sm))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isSelected { return Color.om.card }
        if isHovered { return Color.om.ring.opacity(0.06) }
        return Color.clear
    }

    private var timeLabel: String {
        startDate.formatted(Date.FormatStyle().hour().minute())
    }

    private var durationLabel: String {
        guard let endDate else { return "—" }
        let minutes = max(0, Int(endDate.timeIntervalSince(startDate) / 60.0))
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h\(remainder)"
    }
}

private struct LivePill: View {
    var body: some View {
        HStack(spacing: 4) {
            OMRecDot(size: 6)
            // Ember, not recDot: recDot fails WCAG AA as text.
            Text("LIVE")
                .font(OatmealTypography.mono(11, weight: 700))
                .tracking(0.8)
                .foregroundStyle(Color.om.ember)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.om.recDot.opacity(0.10), in: Capsule())
    }
}
