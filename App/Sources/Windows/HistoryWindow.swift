// Copyright 2026 Google LLC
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
// Modified by Artur Lima for Oatmeal, 2026.

import AppKit
import AVFoundation
import DesignSystem
import SwiftUI
import OatmealCore

/// The History pane of the main window: proof that nothing is ever lost.
/// Stats up top, day-grouped searchable list, row → detail sheet with
/// Cleaned/Raw, audio playback, retry, delete.
struct HistoryPane: View {
    let store: HistoryStore
    let onRetry: (DictationRecord) -> Void

    @State private var query = ""
    @State private var records: [DictationRecord] = []
    @State private var stats = HistoryStore.Stats(totalWords: 0, totalDictations: 0, averageWPM: 0)
    @State private var detailRecord: DictationRecord?
    @State private var showAllAttention = false
    @State private var confirmingDiscardAll = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if records.isEmpty {
                emptyState
            } else {
                recordList
            }
        }
        .font(Font.om.body)
        .foregroundStyle(Color.om.ink)
        .tint(Color.om.ring)
        .onAppear(perform: reload)
        // Live pane: dictations landing, retries draining, and deletions all
        // announce themselves — no polling, no guessed delays.
        .onReceive(
            NotificationCenter.default.publisher(for: .gtHistoryDidChange)
                .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
        ) { _ in
            reload()
        }
        .sheet(item: $detailRecord) { record in
            RecordDetailSheet(
                record: record,
                onRetry: { onRetry(record) },
                onDelete: {
                    store.delete(id: record.id, removeFolder: true)
                    detailRecord = nil
                    reload()
                }
            )
        }
    }

    // MARK: - Header (stats + search)

    private var header: some View {
        VStack(spacing: OMSpacing.s3) {
            HStack(spacing: OMSpacing.s6) {
                stat(value: "\(stats.totalWords)", label: "words dictated")
                stat(value: "\(stats.totalDictations)", label: "dictations")
                stat(value: stats.averageWPM > 0 ? "\(stats.averageWPM)" : "—", label: "avg WPM")
                Spacer()
            }
            HStack(spacing: OMSpacing.s2) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.om.ink3)
                TextField("Search your dictations", text: $query)
                    .textFieldStyle(.plain)
                    .font(Font.om.body)
                    .onChange(of: query) { _, _ in reload() }
            }
            .padding(.horizontal, OMSpacing.s3)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: OMRadius.sm).fill(Color.om.card))
            .overlay(RoundedRectangle(cornerRadius: OMRadius.sm).strokeBorder(Color.om.line2, lineWidth: OMHairlineWidth.standard))
        }
        .padding(.horizontal, OMSpacing.s5)
        .padding(.top, OMSpacing.s5)
        .padding(.bottom, OMSpacing.s3)
    }

    private func stat(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(Font.om.rowTitle)
                .monospacedDigit()
            Text(label)
                .font(Font.om.meta)
                .foregroundStyle(Color.om.ink3)
        }
    }

    // MARK: - List

    private var groupedTimeline: [(day: String, items: [DictationRecord])] {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.doesRelativeDateFormatting = true
        var groups: [(String, [DictationRecord])] = []
        for record in timeline {
            let day = formatter.string(from: record.startedAt)
            if groups.last?.0 == day {
                groups[groups.count - 1].1.append(record)
            } else {
                groups.append((day, [record]))
            }
        }
        return groups.map { (day: $0.0, items: $0.1) }
    }

    private var attention: [DictationRecord] { records.filter(\.needsAttention) }

    private var timeline: [DictationRecord] { records.filter { !$0.needsAttention } }

    private var recordList: some View {
        List {
            if !attention.isEmpty {
                Section {
                    // Capped shelf: attention must never bury the timeline of words.
                    ForEach(showAllAttention ? attention : Array(attention.prefix(3)), id: \.id) { record in
                        attentionRow(record)
                    }
                    if attention.count > 3 {
                        Button(showAllAttention ? "Show less" : "Show \(attention.count - 3) more") {
                            showAllAttention.toggle()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.om.ring)
                        .font(Font.om.caption)
                    }
                } header: {
                    HStack(spacing: OMSpacing.s1) {
                        Circle().fill(Color.om.honey).frame(width: 6, height: 6)
                        OMEyebrow("Needs attention (\(attention.count))")
                        Spacer()
                        Button("Discard All") {
                            confirmingDiscardAll = true
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.om.ring)
                        .font(Font.om.caption)
                        .confirmationDialog(
                            "Discard all \(attention.count) recordings that need attention? Their audio will be deleted.",
                            isPresented: $confirmingDiscardAll
                        ) {
                            Button("Discard \(attention.count) Recordings", role: .destructive) {
                                for record in attention {
                                    store.delete(id: record.id, removeFolder: true)
                                }
                                reload()
                            }
                        }
                    }
                }
            }
            ForEach(groupedTimeline, id: \.day) { group in
                Section {
                    ForEach(group.items, id: \.id) { record in
                        row(record)
                    }
                } header: {
                    OMEyebrow(group.day)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    private func attentionRow(_ record: DictationRecord) -> some View {
        HStack(spacing: OMSpacing.s3) {
            VStack(alignment: .leading, spacing: 3) {
                Text(record.attentionTitle)
                    .font(Font.om.body)
                    .foregroundStyle(Color.om.ink)
                HStack(spacing: OMSpacing.s2) {
                    if let app = record.targetAppName { Text(app) }
                    if let duration = record.durationSeconds {
                        Text(String(format: "%.0fs of audio", duration))
                    }
                    Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                }
                .font(Font.om.meta)
                .foregroundStyle(Color.om.ink3)
            }
            Spacer()
            if record.retryPlacement == .button {
                OMButton("Retry Transcription", variant: .secondary) {
                    onRetry(record)
                }
            }
            Button {
                store.delete(id: record.id, removeFolder: true)
                reload()
            } label: {
                Image(systemName: "xmark")
                    .font(Font.om.symbol(10))
                    .foregroundStyle(Color.om.ink3)
            }
            .buttonStyle(.plain)
            .help("Discard this recording")
        }
        .padding(.vertical, 3)
        .contextMenu {
            if record.retryPlacement != nil {
                Button("Retry Transcription") { onRetry(record) }
            }
        }
    }

    private func row(_ record: DictationRecord) -> some View {
        Button {
            detailRecord = record
        } label: {
            HStack(spacing: OMSpacing.s3) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.displayText.isEmpty ? "—" : String(record.displayText.prefix(110)))
                        .font(Font.om.body)
                        .foregroundStyle(Color.om.ink)
                        .lineLimit(1)
                    HStack(spacing: OMSpacing.s2) {
                        if let app = record.targetAppName {
                            Text(app)
                        }
                        if let duration = record.durationSeconds {
                            Text(String(format: "%.0fs", duration))
                        }
                        Text(record.startedAt.formatted(date: .omitted, time: .shortened))
                    }
                    .font(Font.om.meta)
                    .foregroundStyle(Color.om.ink3)
                }
                Spacer()
                statusChip(record)
                Image(systemName: "chevron.right")
                    .font(Font.om.symbol(10, weight: .semibold))
                    .foregroundStyle(Color.om.ink3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Copy") { copy(record) }
            Button("Retry Transcription") { onRetry(record) }
            Divider()
            Button("Delete", role: .destructive) {
                store.delete(id: record.id, removeFolder: true)
                reload()
            }
        }
    }

    @ViewBuilder
    private func statusChip(_ record: DictationRecord) -> some View {
        // Timeline rows all carry words; only paste-state chips remain relevant
        // (failures live in the Needs-attention shelf above).
        switch SessionMeta.Status(rawValue: record.status) {
        case .awaitingChip:
            // Only trustworthy for a few minutes — the clipboard moves on.
            if Date().timeIntervalSince(record.startedAt) < 300 {
                chip("Ready to paste", color: Color.om.ring)
            } else {
                chip("Wasn't pasted", color: Color.om.ink2)
            }
        case .recovered:
            chip("Recovered", color: Color.om.ring)
        case .heldSecure:
            chip("Kept — secure field", color: Color.om.ink2)
        case .cancelled:
            chip("Cancelled", color: Color.om.ink2)
        default:
            EmptyView()
        }
    }

    /// Human words, never raw enum values, in the detail sheet.
    static func statusDisplayName(_ record: DictationRecord) -> String {
        switch SessionMeta.Status(rawValue: record.status) {
        case .inserted: return "Inserted at the cursor"
        case .copiedToClipboard: return "Copied to the clipboard"
        case .awaitingChip: return "Ready to paste"
        case .recovered: return "Recovered — use Copy to grab the text"
        case .heldSecure: return "Kept — secure field blocked insertion"
        case .queuedForRetry: return "Queued — retries automatically"
        case .cancelled: return "Cancelled"
        case .failed: return "Failed"
        case .silent: return "No speech detected"
        case .recording, .recorded, .transcribing, .none: return record.status
        }
    }

    private func chip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(Font.om.meta)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.12)))
    }

    private var emptyState: some View {
        VStack(spacing: OMSpacing.s2) {
            Spacer()
            Text("Nothing here yet")
                .font(Font.om.sectionTitle)
                .foregroundStyle(Color.om.ink)
            Text("Hold \(SettingsStore().hotkeyKey.displayName) and say hello.")
                .font(Font.om.body)
                .foregroundStyle(Color.om.ink2)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions

    private func copy(_ record: DictationRecord) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(record.displayText, forType: .string)
    }

    private func reload() {
        records = store.records(matching: query.isEmpty ? nil : query)
        stats = store.stats()
    }

}

// MARK: - Detail sheet

struct RecordDetailSheet: View {
    let record: DictationRecord
    let onRetry: () -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showRaw = false
    @State private var player: AVAudioPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: OMSpacing.s4) {
            HStack {
                // Raw and cleaned match unless cloud cleanup or a Dictionary fix changed
                // the words, and a switch whose halves match reads as broken.
                if hasDistinctRaw {
                    Picker("", selection: $showRaw) {
                        Text("Cleaned").tag(false)
                        Text("Raw").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
                Spacer()
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(shownText, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }

            ScrollView {
                Text(shownText)
                    .font(Font.om.bodyParagraph)
                    .foregroundStyle(Color.om.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 260)

            HStack(spacing: OMSpacing.s3) {
                audioButton
                Button("Retry Transcription") { onRetry() }
                Spacer()
                Button(role: .destructive) { onDelete() } label: {
                    Image(systemName: "trash")
                }
                .help("Delete this dictation")
            }

            OMHairline()

            Grid(alignment: .leading, horizontalSpacing: OMSpacing.s5, verticalSpacing: OMSpacing.s1) {
                if let app = record.targetAppName {
                    GridRow {
                        metaLabel("Dictated into"); metaValue(app)
                    }
                }
                if let duration = record.durationSeconds {
                    GridRow {
                        metaLabel("Duration"); metaValue(String(format: "%.1fs", duration))
                    }
                }
                if let pipeline = record.pipelineSeconds {
                    GridRow {
                        metaLabel("Pipeline"); metaValue(String(format: "%.2fs", pipeline))
                    }
                }
                GridRow {
                    metaLabel("Status"); metaValue(HistoryPane.statusDisplayName(record))
                }
                if let message = record.errorMessage, !message.isEmpty {
                    GridRow {
                        metaLabel("Details"); metaValue(String(message.prefix(160)))
                    }
                }
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(OMSpacing.s5)
        .frame(width: 520)
        .font(Font.om.body)
        .tint(Color.om.ring)
        .background(Color.om.paper)
        .onDisappear { player?.stop() }
    }

    private var hasDistinctRaw: Bool {
        guard let raw = record.rawTranscript, let clean = record.cleanedTranscript else { return false }
        return raw != clean
    }

    private var shownText: String {
        (showRaw && hasDistinctRaw) ? (record.rawTranscript ?? "—")
                : (record.cleanedTranscript ?? record.rawTranscript ?? "—")
    }

    @ViewBuilder
    private var audioButton: some View {
        let cafURL = FileLayout.audioCAF(in: record.folderURL)
        if FileManager.default.fileExists(atPath: cafURL.path) {
            Button {
                if player?.isPlaying == true {
                    player?.stop()
                    player = nil
                } else {
                    player = try? AVAudioPlayer(contentsOf: cafURL)
                    player?.play()
                }
            } label: {
                Label(player?.isPlaying == true ? "Stop" : "Play Audio",
                      systemImage: player?.isPlaying == true ? "stop.fill" : "play.fill")
            }
        } else {
            Text("Audio removed by retention policy")
                .font(Font.om.caption)
                .foregroundStyle(Color.om.ink2)
        }
    }

    private func metaLabel(_ text: String) -> some View {
        Text(text).font(Font.om.meta).foregroundStyle(Color.om.ink3)
    }

    private func metaValue(_ text: String) -> some View {
        Text(text).font(Font.om.meta).foregroundStyle(Color.om.ink)
    }
}
