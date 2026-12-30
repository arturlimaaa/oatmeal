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

import Foundation

/// The notes side of one meeting (PRD 03): typed notes that autosave, and one
/// enhancement after the meeting stops. Each write goes to the meeting folder
/// first, the source of truth, and then to its row.
@MainActor
public final class MeetingNotes: ObservableObject {
    public enum Status: Equatable, Sendable {
        /// No enhancement is running, and the last one, if any, succeeded.
        case idle
        /// No provider is enabled, so nothing was sent.
        case noProvider
        /// The meeting has no transcript and no typed notes, so nothing was sent.
        case nothingToEnhance
        case enhancing(Provider)
        case failed(String)
    }

    /// What an enhancement covers, apart from the typed notes, which always come from this object.
    public struct Request: Equatable, Sendable {
        /// BCP 47, such as "pt-BR".
        public var language: String
        public var event: EnhancementInput.Event?
        public var segments: [EnhancementInput.Segment]
        /// Meeting-relative seconds, the coverage when the whole transcript fits the budget.
        public var duration: Double

        public init(language: String, event: EnhancementInput.Event?, segments: [EnhancementInput.Segment], duration: Double) {
            self.language = language
            self.event = event
            self.segments = segments
            self.duration = duration
        }
    }

    public let meetingID: UUID
    @Published public private(set) var typedNotes: String
    @Published public private(set) var enhanced: EnhancedNoteRecord?
    @Published public private(set) var status: Status = .idle
    /// The latest failed save, of the typed notes first, then of the enhanced note.
    public var storageError: String? { typedNotesError ?? enhancedNoteError }
    /// notes.md and enhanced.json fail apart, so each error clears only when its own file saves again.
    @Published private var typedNotesError: String?
    @Published private var enhancedNoteError: String?
    /// The last request, so Retry and Re-enhance run it again with the current typed notes.
    public private(set) var request: Request?
    /// Called after each successful enhancement is saved, never after a failure.
    public var onEnhanced: ((EnhancedNoteRecord) -> Void)?

    private let folder: URL
    private let store: HistoryStore
    private let provider: () -> Provider?
    private let makeClient: @MainActor (Provider) throws -> any LLMClient
    private let now: () -> Date

    /// Loads whatever the folder already holds, so a reopened meeting shows its notes.
    public init(
        meetingID: UUID, folder: URL, store: HistoryStore,
        provider: @escaping () -> Provider? = { SettingsStore().enhancementProvider },
        makeClient: @escaping @MainActor (Provider) throws -> any LLMClient,
        now: @escaping () -> Date = { Date() }
    ) {
        self.meetingID = meetingID
        self.folder = folder
        self.store = store
        self.provider = provider
        self.makeClient = makeClient
        self.now = now
        typedNotes = (try? String(contentsOf: FileLayout.typedNotes(in: folder), encoding: .utf8)) ?? ""
        enhanced = EnhancedNoteRecord.read(from: FileLayout.enhancedNote(in: folder))
    }

    /// The key and model the user set in Settings.
    public static func configuredClient(_ provider: Provider) throws -> any LLMClient {
        try provider.makeClient(
            apiKey: provider.keychainAccount.flatMap { KeychainStore.loadAPIKey(account: $0) },
            modelOverride: SettingsStore().enhancementModelOverride(for: provider),
            baseURL: provider.baseURL)
    }

    /// Work Re-enhance would replace: text the user wrote (PRD 03 R15) and any acceptance or dismissal.
    public var hasReviewWork: Bool {
        enhanced?.blocks.contains { $0.author == .user || [.accepted, .dismissed].contains($0.review) } ?? false
    }

    /// Every edit rewrites notes.md atomically and then the note row (PRD 03 R1).
    public func setTypedNotes(_ text: String) {
        // TextEditor can hand back the text it already shows, as on a programmatic selection; that is no edit.
        guard !text.utf8.elementsEqual(typedNotes.utf8) else { return }
        typedNotes = text
        // Cleared here and set again if this save fails too, so it always reports the latest one.
        typedNotesError = nil
        do { try Data(text.utf8).write(to: FileLayout.typedNotes(in: folder), options: .atomic) } catch { typedNotesError = failure(error) }
        do {
            try store.upsertNote(NoteRecord(meetingId: meetingID.uuidString, body: text, updatedAt: now()))
        } catch {
            typedNotesError = failure(error)
        }
    }

    /// Called once when the meeting reaches done: exactly one request when a
    /// provider is enabled, none otherwise (R2).
    public func enhance(_ request: Request, replacingReview: Bool = false) async {
        self.request = request
        await enhanceAgain(replacingReview: replacingReview)
    }

    /// Retry after a failure, or Re-enhance, which replaces every block, user edits
    /// included (R15). The typed notes are never touched. A note with review work is
    /// replaced only when the user confirmed `replacingReview`, so a Cancel sends nothing.
    public func enhanceAgain(replacingReview: Bool = false) async {
        guard let request else { return }
        if case .enhancing = status { return }
        guard replacingReview || !hasReviewWork else { return }
        guard let provider = provider() else { return status = .noProvider }
        // The reply needs a non-empty summary, which nothing said or typed could only invent.
        guard !request.segments.isEmpty || !typedNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return status = .nothingToEnhance
        }
        let client: any LLMClient
        do {
            client = try makeClient(provider)
        } catch {
            return status = .failed(Self.describe(error))
        }
        status = .enhancing(provider)
        let input = EnhancementInput(
            language: request.language, event: request.event, typedNotes: typedNotes, segments: request.segments)
        do {
            let enhancement = try await Enhancer(client: client, budgetTokens: provider.tokenBudget).enhance(input)
            // The meeting may have been deleted while the provider answered; saving would leave a ghost.
            guard !meetingDeleted else { return status = .idle }
            let note = EnhancedNoteRecord(
                meetingId: meetingID.uuidString, promptTemplateVersion: String(NoteEnhancementPromptV3.version),
                providerID: provider.rawValue, model: client.model, createdAt: now(),
                inputTokens: enhancement.usage?.inputTokens, outputTokens: enhancement.usage?.outputTokens,
                coveredUntil: enhancement.truncatedAt ?? request.duration, blocks: NoteBlock.blocks(of: enhancement.note))
            // Shown even if the folder refuses it, so the reply can still be read and copied. Its items all need review.
            enhanced = note
            save(note)
            status = .idle
            onEnhanced?(note)
        } catch {
            // Segments, typed notes and any previous note stay as they were (R13).
            status = .failed(Self.describe(error))
        }
    }

    /// Editing a block makes it the user's text (R15), and a decision or action item needs review again.
    public func edit(blockAt index: Int, to text: String) {
        guard var note = enhanced, note.blocks.indices.contains(index), note.blocks[index].text != text else { return }
        note.blocks[index].edit(to: text)
        save(note)
    }

    public func accept(blockAt index: Int) {
        guard var note = enhanced, note.blocks.indices.contains(index) else { return }
        note.blocks[index].accept()
        save(note)
    }

    public func dismiss(blockAt index: Int) {
        guard var note = enhanced, note.blocks.indices.contains(index) else { return }
        note.blocks[index].dismiss()
        save(note)
    }

    public func restore(blockAt index: Int) {
        guard var note = enhanced, note.blocks.indices.contains(index) else { return }
        note.blocks[index].restore()
        save(note)
    }

    /// Copy note: decisions and action items only once accepted, so a draft claim never leaves as a commitment.
    public var copyText: String {
        NoteBlock.markdown(enhanced?.blocks.filter { [nil, .accepted].contains($0.review) } ?? [], typedNotes: typedNotes)
    }

    /// The workspace's inline "Review N items", which leads to the first block index still needing review.
    public struct ReviewPrompt: Equatable, Sendable {
        public var title: String
        public var firstItem: Int
    }

    /// Nil without pending decisions or action items. The library's Unreviewed filter counts the same items.
    public var reviewPrompt: ReviewPrompt? {
        guard let note = enhanced, let first = note.blocks.firstIndex(where: { $0.review == .needsReview }) else { return nil }
        let count = note.itemsNeedingReview
        return ReviewPrompt(title: count == 1 ? "Review 1 item" : "Review \(count) items", firstItem: first)
    }

    public enum PreviewError: LocalizedError, Equatable {
        case noProvider

        public var errorDescription: String? { "Enhanced notes need an AI provider." }
    }

    /// The exact request an enhancement with `request` sends, key redacted (R10).
    public func requestPreview(for request: Request) throws -> String {
        guard let provider = provider() else { throw PreviewError.noProvider }
        let input = EnhancementInput(
            language: request.language, event: request.event, typedNotes: typedNotes, segments: request.segments)
        return try makeClient(provider).preview(for: NoteEnhancementPromptV3.render(input, budgetTokens: provider.tokenBudget).prompt)
    }

    /// The folder first, as the source of truth. When it refuses the note only the error changes,
    /// so the view never shows an edit or acceptance that was not saved.
    private func save(_ note: EnhancedNoteRecord) {
        enhancedNoteError = nil
        do { try note.write(to: FileLayout.enhancedNote(in: folder)) } catch { return enhancedNoteError = failure(error) }
        enhanced = note
        do { try store.upsertEnhancedNote(note) } catch { enhancedNoteError = failure(error) }
    }

    /// A failed read is no proof the meeting is gone, so it keeps the result.
    private var meetingDeleted: Bool {
        do { return try store.meetingRecord(id: meetingID.uuidString) == nil } catch { return false }
    }

    private func failure(_ error: Error) -> String {
        Log.history.error("meeting notes write failed: \(error)")
        return "Couldn't save the notes: \(error.localizedDescription)"
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

extension NoteBlock {
    /// The model's note as AI blocks, one per item, in section order. An action
    /// item's owner leads its text.
    static func blocks(of note: EnhancedNoteV3) -> [NoteBlock] {
        let title = [NoteBlock(section: .title, text: note.title, author: .ai)]
        let summary = note.summary.map { NoteBlock(section: .summary, text: $0, author: .ai) }
        let decisions = note.decisions.map { NoteBlock(section: .decisions, text: $0.text, author: .ai, source: $0.source) }
        let actions = note.actionItems.map { item in
            NoteBlock(
                section: .actionItems, text: item.owner.map { "\($0): \(item.text)" } ?? item.text, author: .ai,
                source: item.source)
        }
        let questions = note.openQuestions.map { NoteBlock(section: .openQuestions, text: $0, author: .ai) }
        return title + summary + decisions + actions + questions
    }
}

extension NoteBlock.Source {
    init(_ segment: EnhancementInput.Segment) {
        self = .transcript(
            channel: segment.channel.rawValue, startSeconds: segment.startSeconds, endSeconds: segment.endSeconds, text: segment.text)
    }

    /// Where a typed-notes source sits in `typedNotes`, for the workspace to select. Nil for a transcript
    /// source, and once an edit removed the words or made them appear twice, so it never selects other text.
    public func excerptRange(in typedNotes: String) -> Range<String.Index>? {
        guard case let .typedNotes(excerpt) = self else { return nil }
        return Self.onlyRange(of: excerpt, in: typedNotes)
    }

    /// The one range of `excerpt` in `text`, comparing each run of whitespace as one space with both trimmed, so a
    /// rejoined line or a doubled space still matches. Case and punctuation stay exact, and Character equality keeps
    /// composed and decomposed accents equal. Nil when the excerpt is blank, absent or found twice, overlaps included.
    /// ponytail: checks every start, O(notes × excerpt); typed notes are a few kilobytes.
    static func onlyRange(of excerpt: String, in text: String) -> Range<String.Index>? {
        let needle = collapsed(excerpt).map(\.character)
        let haystack = collapsed(text)
        guard !needle.isEmpty, needle.count <= haystack.count else { return nil }
        let starts = (0...(haystack.count - needle.count)).filter { start in
            zip(haystack[start...], needle).allSatisfy { $0.character == $1 }
        }
        guard starts.count == 1, let start = starts.first else { return nil }
        return haystack[start].span.lowerBound..<haystack[start + needle.count - 1].span.upperBound
    }

    /// `text` with each inner run of whitespace as one space and the ends trimmed, each character keeping the
    /// span it covers in `text`, so a match maps back to the original range, line breaks included.
    private static func collapsed(_ text: String) -> [(character: Character, span: Range<String.Index>)] {
        var result: [(character: Character, span: Range<String.Index>)] = []
        var index = text.startIndex
        while index < text.endIndex {
            var end = text.index(after: index)
            guard text[index].isWhitespace else {
                result.append((text[index], index..<end))
                index = end
                continue
            }
            while end < text.endIndex, text[end].isWhitespace { end = text.index(after: end) }
            if !result.isEmpty, end < text.endIndex { result.append((" ", index..<end)) }
            index = end
        }
        return result
    }
}

extension MeetingNotes.Request {
    /// The request for a meeting read back from its rows, as the stop path builds one from the live meeting.
    public init(meeting: MeetingRecord, segments: [SegmentRecord]) {
        self.init(
            language: meeting.locale,
            event: meeting.calendarTitle.map { EnhancementInput.Event(title: $0, attendees: meeting.calendarAttendees ?? []) },
            segments: segments.compactMap { record in
                Channel(rawValue: record.channel).map {
                    EnhancementInput.Segment(
                        channel: $0, startSeconds: record.startSeconds, endSeconds: record.endSeconds, text: record.text)
                }
            },
            duration: max(segments.map(\.endSeconds).max() ?? 0, meeting.endedAt?.timeIntervalSince(meeting.startedAt) ?? 0))
    }
}

extension EnhancedNoteRecord {
    /// PRD 03 R12: "Enhanced from 00:00 to 12:34 of 75:10." when the call left transcript lines out. A budget cut
    /// sets `coveredUntil` to the start of the first line left out, so a line starting there or later is the sign.
    /// Wall-clock length is not: meta.json keeps whole seconds, so it can outlast a note that covered everything.
    public func coverageNotice(meeting: MeetingRecord, segments: [SegmentRecord]) -> String? {
        guard segments.contains(where: { $0.startSeconds >= coveredUntil }) else { return nil }
        let time = { (seconds: Double) in Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))) }
        let duration = MeetingNotes.Request(meeting: meeting, segments: segments).duration
        return "Enhanced from \(time(0)) to \(time(coveredUntil)) of \(time(duration))."
    }
}

extension NoteBlock {
    /// The note's sections after its title, in reading order, with their headings.
    public static let headings: [(section: Section, heading: String)] = [
        (.summary, "Summary"), (.decisions, "Decisions"), (.actionItems, "Action items"), (.openQuestions, "Open questions"),
    ]

    /// Copy note: the enhanced note as Markdown, then the typed notes. Without a note, the typed notes alone.
    public static func markdown(_ blocks: [NoteBlock], typedNotes: String) -> String {
        let typed = typedNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !blocks.isEmpty else { return typed }
        var parts = blocks.filter { $0.section == .title }.map { "# \($0.text)" }
        for (section, heading) in headings {
            let items = blocks.filter { $0.section == section }
            if !items.isEmpty { parts.append((["## \(heading)"] + items.map { "- \($0.text)" }).joined(separator: "\n")) }
        }
        if !typed.isEmpty { parts.append("## Your notes\n\(typed)") }
        return parts.joined(separator: "\n\n")
    }
}

/// One `MeetingNotes` per meeting for as long as a window lives, so a meeting reopened
/// during "Writing notes…" shows that state instead of offering a second enhancement.
@MainActor
public final class MeetingNotesCache {
    private var notes: [UUID: MeetingNotes] = [:]
    private let make: (UUID, URL) -> MeetingNotes

    public init(make: @escaping (UUID, URL) -> MeetingNotes) {
        self.make = make
    }

    public func notes(for meetingID: UUID, folder: URL) -> MeetingNotes {
        if let existing = notes[meetingID] { return existing }
        let created = make(meetingID, folder)
        notes[meetingID] = created
        return created
    }

    /// Keeps an instance made elsewhere, such as the one the stop path enhances.
    public func adopt(_ notes: MeetingNotes) {
        self.notes[notes.meetingID] = notes
    }

    public func forget(_ meetingID: UUID) {
        notes[meetingID] = nil
    }
}
