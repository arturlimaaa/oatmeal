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

import AppKit
import DesignSystem
import OatmealCore
import SwiftUI

/// A meeting pushed over the list (PRD 05 Note workspace): a sub-toolbar over the
/// transcript at 360 pt and the notes. A meeting being recorded shows the live
/// transcript; any other meeting reads its stored segments.
struct MeetingWorkspaceView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var coordinator: MeetingCoordinator
    @ObservedObject var meetings: MeetingController
    let open: LibraryModel.OpenMeeting
    let openSettings: () -> Void
    @State private var stored: [TranscriptLine] = []
    /// The stored segment rows, from which the notes column tells a partial enhancement.
    @State private var segments: [SegmentRecord] = []
    @State private var draftTitle = ""
    @State private var confirmingDelete = false
    @State private var confirmingReenhance = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            subToolbar
            if let error = model.workspaceError {
                Text(error)
                    .font(Font.om.caption)
                    .foregroundStyle(Color.om.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, OMSpacing.s5)
                    .padding(.vertical, OMSpacing.s2)
                    .background(Color.om.ember.opacity(0.08))
            }
            if let notice {
                NoticeBanner(notice: notice, coordinator: coordinator) { model.retry(open.id) }
            }
            OMHairline()
            HStack(spacing: 0) {
                TranscriptColumn(
                    lines: isLive ? liveLines : stored, live: isLive, target: open.startSeconds, targetChannel: open.channel)
                    .frame(width: 360)
                OMHairline(.vertical)
                if let notes = model.openNotes {
                    NotesColumn(
                        notes: notes, meeting: model.meeting(id: open.id)?.record, segments: segments, openSettings: openSettings,
                        showSource: { model.openMeeting(id: open.id, at: $0, channel: $1) }, retry: requestEnhance
                    ) { model.requestPreview(notes) }
                } else {
                    Text("This meeting's notes could not be opened.")
                        .font(Font.om.body)
                        .foregroundStyle(Color.om.ink3)
                        .padding(OMSpacing.s5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.om.paper)
        .onExitCommand { model.openMeeting = nil }
        // onAppear finishes before the first frame, so no source reads unavailable before the rows load.
        // Reloads when a recording ends, because its finals are stored by then.
        .onAppear {
            draftTitle = title
            loadStoredSegments()
        }
        .onChange(of: isLive) { _, _ in loadStoredSegments() }
        .onChange(of: title) { _, title in if !titleFocused { draftTitle = title } }
        .confirmationDialog("Delete this meeting?", isPresented: $confirmingDelete) {
            Button("Delete meeting", role: .destructive) { model.deleteMeeting(open.id) }
        } message: {
            Text("Its transcript, notes and any kept audio are removed from this Mac.")
        }
        .confirmationDialog(MeetingNotes.ReenhanceConfirmation.title, isPresented: $confirmingReenhance) {
            Button(MeetingNotes.ReenhanceConfirmation.button, role: .destructive) {
                if let notes = model.openNotes { model.enhance(notes, replacingReview: true) }
            }
        } message: {
            Text(MeetingNotes.ReenhanceConfirmation.message)
        }
    }

    /// The rows hold every stored final even while the meeting is live, and `stored` is shown only once it is not.
    private func loadStoredSegments() {
        segments = (try? model.store.segmentRecords(of: open.id)) ?? []
        stored = segments.map(TranscriptLine.init)
    }

    /// Recording or finishing, the coordinator holds this meeting's transcript.
    private var isLive: Bool {
        guard coordinator.meta?.id.uuidString == open.id else { return false }
        return coordinator.state.isCapturing || coordinator.state == .finalizing
    }

    private var liveLines: [TranscriptLine] {
        coordinator.transcript.rows.map { TranscriptLine($0.segment, isFinal: $0.isFinal) }
    }

    private var isCurrent: Bool { coordinator.meta?.id.uuidString == open.id }

    private var notice: MeetingNotice? {
        coordinator.workspaceNotice(
            meetingID: open.id, stored: model.meeting(id: open.id)?.record.state, controllerVisible: meetings.controllerVisible)
    }

    private var title: String {
        isCurrent ? coordinator.meta?.title ?? "Meeting" : model.meeting(id: open.id)?.record.title ?? "Meeting"
    }

    private var attendees: String? {
        let names = (isCurrent ? coordinator.meta?.calendar?.attendeeNames : model.meeting(id: open.id)?.record.calendarAttendees) ?? []
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(shown) +\(names.count - 3)" : shown
    }

    private var subToolbar: some View {
        HStack(spacing: OMSpacing.s3) {
            Button { model.openMeeting = nil } label: {
                Image(systemName: "chevron.left")
                    .font(Font.om.symbol(13, weight: .semibold))
                    .foregroundStyle(Color.om.ink2)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to meetings")
            .accessibilityLabel("Back to meetings")
            if isLive, coordinator.state.isCapturing {
                HStack(spacing: OMSpacing.s1) {
                    OMRecDot(size: 6)
                    Text("Recording")
                        .font(Font.om.meta)
                        .foregroundStyle(Color.om.ember)
                }
            }
            TextField("Meeting title", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(Font.om.sectionTitle)
                .foregroundStyle(Color.om.ink)
                .focused($titleFocused)
                .onSubmit(commitTitle)
                .onChange(of: titleFocused) { _, focused in if !focused { commitTitle() } }
                .accessibilityLabel("Meeting title")
            if let attendees {
                Text(attendees)
                    .font(Font.om.meta)
                    .foregroundStyle(Color.om.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: OMSpacing.s2)
            OMButton("Enhance notes", action: requestEnhance)
                .disabled(enhanceAction == .disabled)
            OMButton("Copy note", action: copyNote)
                .disabled(copyText.isEmpty)
            Menu {
                Button("Delete meeting", role: .destructive) { confirmingDelete = true }
                    .disabled(isLive)
            } label: {
                Image(systemName: "ellipsis")
                    .font(Font.om.symbol(13, weight: .semibold))
                    .foregroundStyle(Color.om.ink2)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .padding(.horizontal, OMSpacing.s5)
        .padding(.vertical, OMSpacing.s3)
        .background(Color.om.paper2)
    }

    /// A blank title puts the stored one back; any other edit is the user's title.
    private func commitTitle() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return draftTitle = title }
        if trimmed != title { model.rename(open.id, to: trimmed) }
    }

    private var enhanceAction: MeetingNotes.EnhanceAction { model.openNotes?.enhanceAction(live: isLive) ?? .disabled }

    private func requestEnhance() {
        guard let notes = model.openNotes else { return }
        switch enhanceAction {
        case .disabled: break
        case .confirm: confirmingReenhance = true
        case .run: model.enhance(notes)
        }
    }

    private var copyText: String { model.openNotes?.copyText ?? "" }

    private func copyNote() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copyText, forType: .string)
    }
}

/// Typed notes in `bodyParagraph`, under the enhanced note when there is one. AI text
/// is `ink3` and user text `ink`; editing an AI line makes it the user's (PRD 03 R15).
private struct NotesColumn: View {
    @ObservedObject var notes: MeetingNotes
    let meeting: MeetingRecord?
    let segments: [SegmentRecord]
    let openSettings: () -> Void
    let showSource: (Double, Channel?) -> Void
    /// The same path as Enhance notes, so Retry also asks before replacing review work.
    let retry: () -> Void
    let requestPreview: () -> String
    @State private var shownRequest: String?
    @AccessibilityFocusState private var reviewFocus: Int?
    /// Set by a typed-notes source, so the editor selects the cited words.
    @State private var selection: TextSelection?
    @FocusState private var editorFocused: Bool

    var body: some View {
        ScrollViewReader(content: column)
    }

    private func column(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: OMSpacing.s3) {
            HStack {
                OMEyebrow("Notes")
                Spacer(minLength: OMSpacing.s2)
                OMButton("Show request") { shownRequest = requestPreview() }
                    .help("The exact request Enhance notes sends, with the key redacted")
            }
            status
            // Inline, never a modal or another window, so a finished enhancement takes no focus.
            if let prompt = notes.reviewPrompt {
                OMButton(prompt.title) {
                    proxy.scrollTo(prompt.firstItem, anchor: .top)
                    reviewFocus = prompt.firstItem
                }
                .accessibilityHint("Moves to the first decision or action item awaiting review")
            }
            if let meeting, let notice = notes.enhanced?.coverageNotice(meeting: meeting, segments: segments) {
                Text(notice)
                    .font(Font.om.caption)
                    .foregroundStyle(Color.om.ink2)
            }
            if let note = notes.enhanced {
                ScrollView {
                    VStack(alignment: .leading, spacing: OMSpacing.s3) {
                        EnhancedBlocks(
                            notes: notes, note: note, segments: segments, showSource: showSource, reviewFocus: $reviewFocus
                        ) { range in
                            selection = TextSelection(range: range)
                            editorFocused = true
                            proxy.scrollTo(Self.yourNotes, anchor: .top)
                        }
                        OMEyebrow("Your notes")
                        editor.frame(minHeight: 160).id(Self.yourNotes)
                    }
                }
            } else {
                editor
            }
            if let error = notes.storageError {
                Text(error)
                    .font(Font.om.caption)
                    .foregroundStyle(Color.om.ember)
            }
        }
        .padding(OMSpacing.s5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: Binding(get: { shownRequest != nil }, set: { if !$0 { shownRequest = nil } })) {
            VStack(alignment: .leading, spacing: OMSpacing.s3) {
                ScrollView {
                    Text(shownRequest ?? "")
                        .font(Font.om.meta)
                        .foregroundStyle(Color.om.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                OMButton("Close") { shownRequest = nil }
            }
            .padding(OMSpacing.s4)
            .frame(width: 560, height: 480)
            .background(Color.om.paper)
        }
    }

    private static let yourNotes = "yourNotes"

    private var editor: some View {
        TextEditor(text: Binding(get: { notes.typedNotes }, set: { notes.setTypedNotes($0) }), selection: $selection)
            .focused($editorFocused)
            .font(Font.om.bodyParagraph)
            .foregroundStyle(Color.om.ink)
            .scrollContentBackground(.hidden)
            .accessibilityLabel("Your notes")
    }

    @ViewBuilder private var status: some View {
        if let line = NotesStatusLine(status: notes.status) {
            HStack(alignment: line.style == .writing ? .center : .firstTextBaseline, spacing: OMSpacing.s2) {
                if line.style == .writing { ProgressView().controlSize(.small) }
                Text(line.text)
                    .font(Font.om.caption)
                    .foregroundStyle(line.style == .failure ? Color.om.ember : Color.om.ink2)
                if let action = line.action {
                    Spacer(minLength: OMSpacing.s2)
                    OMButton(action.title) {
                        switch action {
                        case .retry: retry()
                        case .openSettings: openSettings()
                        }
                    }
                }
            }
        }
    }
}

private struct EnhancedBlocks: View {
    @ObservedObject var notes: MeetingNotes
    let note: EnhancedNoteRecord
    let segments: [SegmentRecord]
    let showSource: (Double, Channel?) -> Void
    /// Where the review prompt sends VoiceOver: a block index.
    let reviewFocus: AccessibilityFocusState<Int?>.Binding
    /// Selects a range of the typed notes in the "Your notes" editor.
    let showNotes: (Range<String.Index>) -> Void
    @State private var showDismissed = false

    var body: some View {
        VStack(alignment: .leading, spacing: OMSpacing.s3) {
            ForEach(indices(of: .title), id: \.self) { block($0, font: Font.om.sectionTitle) }
            ForEach(NoteBlock.headings, id: \.section) { section, heading in
                let items = indices(of: section)
                if !items.isEmpty {
                    OMEyebrow(heading)
                    ForEach(items, id: \.self) { index in
                        if let review = note.blocks[index].review {
                            VStack(alignment: .leading, spacing: OMSpacing.s1) {
                                item(index, review: review)
                                source(of: note.blocks[index])
                            }
                            .id(index)
                        } else {
                            block(index, font: Font.om.bodyParagraph)
                        }
                    }
                }
            }
            if dismissed > 0 {
                OMButton(showDismissed ? "Hide dismissed" : "Show dismissed (\(dismissed))") { showDismissed.toggle() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: dismissed) { _, count in if count == 0 { showDismissed = false } }
    }

    private var dismissed: Int { note.blocks.count { $0.review == .dismissed } }

    /// Dismissed items stay out of the list until the user asks to see them.
    private func indices(of section: NoteBlock.Section) -> [Int] {
        note.blocks.indices.filter { note.blocks[$0].section == section && (showDismissed || note.blocks[$0].review != .dismissed) }
    }

    /// A decision or action item: Accept until the user accepts it, Dismiss until dismissed, then Restore.
    /// Editing asks for review again.
    private func item(_ index: Int, review: NoteBlock.Review) -> some View {
        let kind = note.blocks[index].section == .decisions ? "Decision" : "Action item"
        let text = note.blocks[index].text
        return HStack(alignment: .firstTextBaseline, spacing: OMSpacing.s3) {
            if review == .dismissed {
                // Read-only, so an edit cannot quietly bring rejected text back.
                Text(text)
                    .font(Font.om.bodyParagraph)
                    .foregroundStyle(Color.om.ink3)
                    .strikethrough()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("\(kind), dismissed: \(text)")
            } else {
                block(index, font: Font.om.bodyParagraph)
                    .accessibilityLabel("\(kind), \(review == .accepted ? "accepted" : "needs review")")
                    .accessibilityFocused(reviewFocus, equals: index)
            }
            switch review {
            case .needsReview:
                OMButton("Accept") { notes.accept(blockAt: index) }
                    .accessibilityLabel("Accept \(kind.lowercased()): \(text)")
            case .accepted:
                Label("Accepted", systemImage: "checkmark.circle.fill")
                    .font(Font.om.caption)
                    .foregroundStyle(Color.om.sage2)
                    .accessibilityHidden(true)
            case .dismissed:
                OMButton("Restore") { notes.restore(blockAt: index) }
                    .accessibilityLabel("Restore \(kind.lowercased()): \(text)")
            }
            if review != .dismissed {
                OMButton("Dismiss") { notes.dismiss(blockAt: index) }
                    .accessibilityLabel("Dismiss \(kind.lowercased()): \(text)")
            }
        }
    }

    /// The cited transcript line, which a click highlights, or a warning when the item cites none or
    /// its line changed since. Typed-notes words go to `notesSource`. An edited item keeps its
    /// citation as the original source.
    @ViewBuilder private func source(of block: NoteBlock) -> some View {
        if case let .typedNotes(excerpt)? = block.source {
            notesSource(excerpt, of: block)
        } else {
            transcriptSource(of: block)
        }
    }

    /// The cited words in "Your notes", which a click selects there, or a warning once an edit removed them
    /// or made them appear twice, so a click never selects other text.
    @ViewBuilder private func notesSource(_ excerpt: String, of block: NoteBlock) -> some View {
        if let range = block.source?.excerptRange(in: notes.typedNotes) {
            let label = block.author == .user ? "Original source" : "Source"
            Button { showNotes(range) } label: {
                HStack(alignment: .firstTextBaseline, spacing: OMSpacing.s2) {
                    Text(label)
                        .font(Font.om.meta)
                        .foregroundStyle(Color.om.ink2)
                    Text("Your notes")
                        .font(Font.om.meta)
                        .foregroundStyle(Color.om.ink2)
                    Text(excerpt)
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ink2)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Select these words in Your notes")
            .accessibilityLabel("\(label): your notes, \(excerpt)")
            .accessibilityHint("Selects it in Your notes")
        } else {
            Text("Source unavailable: your notes changed")
                .font(Font.om.caption)
                .foregroundStyle(Color.om.ink2)
        }
    }

    @ViewBuilder private func transcriptSource(of block: NoteBlock) -> some View {
        switch block.source.map({ $0.segment(in: segments) }) {
        case let line??:
            let speaker = Channel(rawValue: line.channel)
            let time = Duration.seconds(line.startSeconds).formatted(.time(pattern: .minuteSecond))
            let label = block.author == .user ? "Original source" : "Source"
            let text = line.text
            Button { showSource(line.startSeconds, speaker) } label: {
                HStack(alignment: .firstTextBaseline, spacing: OMSpacing.s2) {
                    Text(label)
                        .font(Font.om.meta)
                        .foregroundStyle(Color.om.ink2)
                    Text(time)
                        .font(Font.om.meta)
                        .foregroundStyle(Color.om.ink3)
                    Text(speaker == .me ? "Me" : "Them")
                        .font(Font.om.meta)
                        .foregroundStyle(speaker == .me ? OatmealSpeakerColor.me : OatmealSpeakerColor.them)
                    Text(text)
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ink2)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Highlight this line in the transcript")
            .accessibilityLabel("\(label): \(speaker == .me ? "Me" : "Them") at \(time), \(text)")
            .accessibilityHint("Highlights it in the transcript")
        case .some(nil):
            // Stale, so no jump: it would land on whatever line now starts there.
            Text("Source unavailable: the transcript changed")
                .font(Font.om.caption)
                .foregroundStyle(Color.om.ink2)
        case nil:
            Text("Source not found")
                .font(Font.om.caption)
                .foregroundStyle(Color.om.ink2)
        }
    }

    private func block(_ index: Int, font: Font) -> some View {
        TextField("", text: Binding(get: { note.blocks[index].text }, set: { notes.edit(blockAt: index, to: $0) }), axis: .vertical)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(note.blocks[index].author == .ai ? Color.om.ink3 : Color.om.ink)
    }
}

/// One transcript row, from a stored segment or the live transcript.
struct TranscriptLine: Equatable {
    var start: Double
    var isMe: Bool
    var text: String
    var isFinal: Bool

    init(_ record: SegmentRecord) {
        start = record.startSeconds
        isMe = Channel(rawValue: record.channel) == .me
        text = record.text
        isFinal = true
    }

    init(_ segment: MeetingSegment, isFinal: Bool) {
        start = segment.start
        isMe = segment.channel == .me
        text = segment.text
        self.isFinal = isFinal
    }
}

/// Timestamp, speaker and text per row. Volatile text is `ink3` italic, final text `ink`
/// (PRD 02 R10). A search hit's segment is scrolled to and highlighted.
struct TranscriptColumn: View {
    let lines: [TranscriptLine]
    let live: Bool
    let target: Double?
    /// Picks between a Me and a Them line that start together; nil matches either.
    let targetChannel: Channel?

    var body: some View {
        VStack(alignment: .leading, spacing: OMSpacing.s3) {
            OMEyebrow("Transcript")
                .padding(.horizontal, OMSpacing.s5)
                .padding(.top, OMSpacing.s4)
            if case let .empty(title, detail) = state {
                VStack(alignment: .leading, spacing: OMSpacing.s2) {
                    Text(title)
                        .font(Font.om.body)
                        .foregroundStyle(Color.om.ink)
                    Text(detail)
                        .font(Font.om.caption)
                        .foregroundStyle(Color.om.ink3)
                }
                .padding(.horizontal, OMSpacing.s5)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: OMSpacing.s3) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                row(line, highlighted: index == targetIndex).id(index)
                            }
                            if case let .lines(tail?) = state {
                                Text(tail)
                                    .font(Font.om.meta)
                                    .foregroundStyle(Color.om.ink3)
                            }
                        }
                        .padding(.horizontal, OMSpacing.s5)
                        .padding(.bottom, OMSpacing.s5)
                    }
                    .onAppear { if let targetIndex { proxy.scrollTo(targetIndex, anchor: .center) } }
                    .onChange(of: targetIndex) { _, index in if let index { proxy.scrollTo(index, anchor: .center) } }
                    .onChange(of: lines.count) { _, count in
                        if live, targetIndex == nil, count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var state: TranscriptColumnState { TranscriptColumnState(hasLines: !lines.isEmpty, live: live) }

    private var targetIndex: Int? {
        target.flatMap { start in
            lines.firstIndex { abs($0.start - start) < 0.001 && (targetChannel == nil || (targetChannel == .me) == $0.isMe) }
        }
    }

    private func row(_ line: TranscriptLine, highlighted: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: OMSpacing.s3) {
            Text(Duration.seconds(line.start).formatted(.time(pattern: .minuteSecond)))
                .font(Font.om.meta)
                .foregroundStyle(Color.om.ink3)
                .frame(width: 44, alignment: .leading)
            Text(line.isMe ? "Me" : "Them")
                .font(Font.om.meta)
                .foregroundStyle(line.isMe ? OatmealSpeakerColor.me : OatmealSpeakerColor.them)
                .frame(width: 36, alignment: .leading)
            Text(line.text)
                .font(Font.om.body)
                .italic(!line.isFinal)
                .foregroundStyle(line.isFinal ? Color.om.ink : Color.om.ink3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, OMSpacing.s1)
        .padding(.horizontal, OMSpacing.s2)
        .background(RoundedRectangle(cornerRadius: OMRadius.sm).fill(highlighted ? Color.om.oat.opacity(0.3) : Color.clear))
    }
}

/// The controller's lines on the workspace, with the same buttons (PRD 02 R7).
private struct NoticeBanner: View {
    let notice: MeetingNotice
    let coordinator: MeetingCoordinator
    /// Retries the open meeting, which need not be the coordinator's.
    let retry: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: OMSpacing.s2) {
            ForEach(notice.lines, id: \.self) { line in
                Text(line)
                    .font(Font.om.caption)
                    .foregroundStyle(Color.om.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !notice.actions.isEmpty {
                HStack(spacing: OMSpacing.s2) { ForEach(notice.actions, id: \.self, content: button) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, OMSpacing.s5)
        .padding(.vertical, OMSpacing.s2)
        .background(Color.om.ember.opacity(0.08))
    }

    @ViewBuilder private func button(_ action: SessionControllerContent.Action) -> some View {
        switch action {
        case .openSystemSettings: OMButton(action.title) { openURL(SystemAudioFault.settingsURL) }
        case .retrySystemAudio: OMButton(action.title) { coordinator.rebuildSystemAudio() }
        case .retry: OMButton(action.title, action: retry)
        case .stop, .openNote: EmptyView()
        }
    }
}
