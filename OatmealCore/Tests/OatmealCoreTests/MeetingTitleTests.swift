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

import XCTest
@testable import OatmealCore

/// Owner decision 20: "Meeting <date> <time>" until enhancement, then the model's
/// title, and a title the user typed always wins.
final class MeetingTitleTests: XCTestCase {
    private static let start = Date(timeIntervalSince1970: 1_792_767_600)

    private static func placeholder() -> MeetingMeta {
        MeetingMeta(id: UUID(), startedAt: start, title: MeetingMeta.defaultTitle(startedAt: start), locale: "en-US", keepAudio: false)
    }

    func testModelTitleReplacesOnlyAnUntouchedPlaceholder() {
        let untouched = Self.placeholder()
        var typedSameText = untouched
        typedSameText.rename(untouched.title)
        var linked = untouched
        linked.calendar = CalendarEventSnapshot(
            id: "e", title: untouched.title, start: Self.start, end: Self.start, participants: 3, declined: false, allDay: false)
        var given = untouched
        given.title = "Standup"

        let accepts = [
            untouched.acceptsModelTitle("Budget review"), untouched.acceptsModelTitle("  "),
            typedSameText.acceptsModelTitle("Budget review"), linked.acceptsModelTitle("Budget review"),
            given.acceptsModelTitle("Budget review"),
        ]

        XCTAssertEqual(accepts, [true, false, false, false, false])
    }

    func testRenameTrimsAndIgnoresABlankTitle() {
        struct Outcome: Equatable { var changed: [Bool]; var title: String; var edited: Bool? }
        var meta = Self.placeholder()

        let changed = [meta.rename("  Budget review \n"), meta.rename("   ")]

        XCTAssertEqual(Outcome(changed: changed, title: meta.title, edited: meta.titleEdited), Outcome(changed: [true, false], title: "Budget review", edited: true))
    }

    /// Renaming the meeting being recorded updates the published meta, meta.json and the row.
    @MainActor
    func testRenamingTheCurrentMeetingUpdatesItsMetaFileAndRow() async throws {
        let harness = try MeetingHarness()
        defer { harness.cleanUp() }
        await harness.coordinator.start()
        let id = try XCTUnwrap(harness.coordinator.meta?.id)
        let folder = try XCTUnwrap(harness.coordinator.folderURL)

        harness.coordinator.renameMeeting(id, folder: folder, to: "Budget review")

        XCTAssertEqual(
            [harness.coordinator.meta?.title, MeetingFolder(url: folder).readMeta()?.title,
             try harness.store.meetingRecord(id: id.uuidString)?.title,
             MeetingFolder(url: folder).readMeta()?.titleEdited.map(String.init)],
            ["Budget review", "Budget review", "Budget review", "true"])
        await harness.coordinator.stop(.manual)
    }

    /// The rename reaches meta.json and the row, and the model's title arriving later changes neither.
    @MainActor
    func testRenamedPastMeetingKeepsItsTitleWhenNotesAreEnhanced() throws {
        let harness = try MeetingHarness()
        defer { harness.cleanUp() }
        var meta = Self.placeholder()
        meta.record(.done)
        let folder = MeetingFolder(url: harness.meetingsRoot.appendingPathComponent(meta.id.uuidString, isDirectory: true))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try folder.writeMeta(meta)
        try harness.store.upsertMeeting(meta.record(folder: folder.url))

        harness.coordinator.renameMeeting(meta.id, folder: folder.url, to: "  Budget review ")
        harness.coordinator.adoptEnhancedTitle("Model's title", meetingID: meta.id, folder: folder.url)

        XCTAssertEqual(
            [folder.readMeta()?.title, try harness.store.meetingRecord(id: meta.id.uuidString)?.title],
            ["Budget review", "Budget review"])
    }
}
