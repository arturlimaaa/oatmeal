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
import XCTest
@testable import OatmealCore

/// Needs no Calendar grant: the events are built in memory and never saved.
final class CalendarSnapshotTests: XCTestCase {
    private let store = EKEventStore()
    private let start = Date(timeIntervalSince1970: 1_792_677_600)

    func testEventWithoutInviteesHasNoParticipantsAndAnIdPerOccurrence() {
        let event = EKEvent(eventStore: store)
        event.title = "Planning"
        event.startDate = start
        event.endDate = start + 1800

        let snapshot = CalendarEventSnapshot(event)

        XCTAssertEqual(snapshot, CalendarEventSnapshot(
            id: "\(event.calendarItemIdentifier)@1792677600", title: "Planning", start: start, end: start + 1800,
            participants: 0, declined: false, allDay: false))
    }

    func testAllDayEventIsMarkedAllDay() {
        let event = EKEvent(eventStore: store)
        event.startDate = start
        event.endDate = start + 86400
        event.isAllDay = true

        XCTAssertTrue(CalendarEventSnapshot(event).allDay)
    }
}
