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

import EventKit
import Foundation

/// One calendar event occurrence, as meeting detection and notes see it.
public struct CalendarEventSnapshot: Codable, Equatable, Hashable, Sendable {
    /// Unique per occurrence: recurring events share their EventKit identifier.
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    /// Organizer plus attendees, deduplicated by participant URL as v2 did.
    public var participants: Int
    public var declined: Bool
    public var allDay: Bool
    /// Display names of the organizer and attendees, for meeting notes. Never emails.
    /// Optional, so snapshots recorded before it existed still decode.
    public var attendeeNames: [String]?
}

extension CalendarEventSnapshot {
    init(_ event: EKEvent) {
        let people = [event.organizer].compactMap { $0 } + (event.attendees ?? [])
        // EventKit falls back to the address when a participant has no name.
        let names = people.compactMap(\.name).filter { !$0.contains("@") }
        self.init(
            id: "\(event.calendarItemIdentifier)@\(Int(event.startDate.timeIntervalSince1970))",
            title: event.title ?? "",
            start: event.startDate,
            end: event.endDate,
            participants: Set(people.map(\.url)).count,
            declined: event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined,
            allDay: event.isAllDay,
            attendeeNames: names.isEmpty ? nil : names
        )
    }
}

/// EventKit access. Without a full-access grant every query returns no events.
public final class CalendarService {
    public let store = EKEventStore()

    public init() {}

    public static var hasFullAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// True until the user answers the permission prompt; after a denial only System Settings can grant access.
    public static var accessUndecided: Bool {
        EKEventStore.authorizationStatus(for: .event) == .notDetermined
    }

    /// Raises the Calendar permission prompt the first time.
    public func requestFullAccess(_ completion: @escaping @Sendable (Bool) -> Void) {
        store.requestFullAccessToEvents { granted, _ in completion(granted) }
    }

    /// Events whose start lies in `[from, to]`.
    public func events(startingFrom from: Date, to: Date) -> [CalendarEventSnapshot] {
        store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
            .filter { $0.startDate >= from && $0.startDate <= to }
            .map(CalendarEventSnapshot.init)
    }
}
