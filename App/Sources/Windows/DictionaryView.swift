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
import DesignSystem
import SwiftUI
import OatmealCore

/// Terms repair near-misses on device (`ReplacementEngine.applyVocabulary`) and go to the
/// cloud engine as `custom_vocabulary` hints. "Heard as" rules apply after every dictation.
struct DictionaryView: View {
    private let store = DictionaryStore()

    @State private var entries: [DictionaryEntry] = []
    @State private var newTerm = ""
    @State private var newMisspelling = ""
    @State private var search = ""
    /// Transient feedback under the add row / in the footer ("Already in your
    /// dictionary", "Imported 12 words") — silence on a failed action reads as
    /// a broken button.
    @State private var feedback: String?

    var body: some View {
        VStack(spacing: 0) {
            addRow
            if entries.isEmpty {
                emptyState
            } else {
                entryList
            }
            footer
        }
        .font(Font.om.body)
        .tint(Color.om.ring)
        .onAppear(perform: reload)
    }

    private var addRow: some View {
        HStack(spacing: OMSpacing.s2) {
            TextField("Add a word or phrase…", text: $newTerm)
                .textFieldStyle(.plain)
                .font(Font.om.body)
                .foregroundStyle(Color.om.ink)
                .onSubmit(add)
            TextField("Heard as… (optional)", text: $newMisspelling)
                .textFieldStyle(.plain)
                .font(Font.om.body)
                .foregroundStyle(Color.om.ink2)
                .onSubmit(add)
            Button(action: add) {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(newTerm.isEmpty ? Color.om.ink3 : Color.om.ink)
            }
            .buttonStyle(.plain)
            .disabled(newTerm.isEmpty)
        }
        .padding(OMSpacing.s3)
        .background(RoundedRectangle(cornerRadius: OMRadius.md).fill(Color.om.paper2))
        .padding(OMSpacing.s4)
    }

    private var filtered: [FilteredEntry] {
        let base = entries.sorted {
            if $0.starred != $1.starred { return $0.starred }
            return $0.createdAt > $1.createdAt
        }
        let matching = search.isEmpty ? base : base.filter {
            $0.term.localizedCaseInsensitiveContains(search)
                || ($0.misspelling?.localizedCaseInsensitiveContains(search) ?? false)
        }
        return matching.map { FilteredEntry(entry: $0) }
    }

    private struct FilteredEntry: Identifiable {
        let entry: DictionaryEntry
        var id: UUID { entry.id }
    }

    private var entryList: some View {
        List(filtered) { item in
            let entry = item.entry
            HStack(spacing: OMSpacing.s3) {
                Button {
                    store.toggleStar(id: entry.id)
                    reload()
                } label: {
                    Image(systemName: entry.starred ? "star.fill" : "star")
                        .foregroundStyle(entry.starred ? Color.om.honey : Color.om.ink3)
                }
                .buttonStyle(.plain)
                .help("Starred words are prioritized")

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.term)
                        .font(Font.om.body)
                        .foregroundStyle(Color.om.ink)
                    if let misspelling = entry.misspelling, !misspelling.isEmpty {
                        Text("\"\(misspelling)\" → \(entry.term)")
                            .font(Font.om.meta)
                            .foregroundStyle(Color.om.ink3)
                    }
                }
                Spacer()
                Button {
                    store.remove(id: entry.id)
                    reload()
                } label: {
                    Image(systemName: "xmark")
                        .font(Font.om.symbol(10))
                        .foregroundStyle(Color.om.ink3)
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .searchable(text: $search, placement: .automatic, prompt: "Search")
    }

    private var emptyState: some View {
        VStack(spacing: OMSpacing.s3) {
            Spacer()
            Image(systemName: "character.book.closed")
                .font(Font.om.symbol(28))
                .foregroundStyle(Color.om.ink3)
            Text("Teach it your words")
                .font(Font.om.sectionTitle)
                .foregroundStyle(Color.om.ink)
            Text("Names, jargon, product terms. Oatmeal fixes near-misses.\nFill in \"Heard as\" for a word it keeps getting wrong.")
                .font(Font.om.body)
                .foregroundStyle(Color.om.ink2)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack {
            Text(feedback ?? "\(entries.count) \(entries.count == 1 ? "word" : "words")")
                .font(Font.om.meta)
                .foregroundStyle(feedback == nil ? Color.om.ink3 : Color.om.ring)
            Spacer()
            Button("Import CSV…", action: importCSV)
                .font(Font.om.caption)
            Button("Export CSV…", action: exportCSV)
                .font(Font.om.caption)
                .disabled(entries.isEmpty)
        }
        // Plain plus ring, not .link: the link style ignores the tint and draws system blue.
        .buttonStyle(.plain)
        .foregroundStyle(Color.om.ring)
        .padding(OMSpacing.s4)
    }

    // MARK: - Actions

    private func add() {
        guard store.add(term: newTerm, misspelling: newMisspelling.isEmpty ? nil : newMisspelling) else {
            let trimmed = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
            showFeedback(trimmed.count > 60 ? "Keep terms under 60 characters" : "Already in your dictionary")
            return
        }
        newTerm = ""
        newMisspelling = ""
        reload()
    }

    private func reload() {
        entries = store.entries()
    }

    private func showFeedback(_ message: String) {
        feedback = message
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            feedback = nil
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let csv = try? String(contentsOf: url, encoding: .utf8) else { return }
        let count = store.importCSV(csv)
        Log.ui.info("Dictionary: imported \(count) entries")
        reload()
        showFeedback(count == 0 ? "Nothing new to import" : "Imported \(count) \(count == 1 ? "word" : "words")")
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "oatmeal-dictionary.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.exportCSV().write(to: url, atomically: true, encoding: .utf8)
            showFeedback("Exported \(entries.count) \(entries.count == 1 ? "word" : "words")")
        } catch {
            Log.ui.error("Dictionary export failed: \(error)")
            showFeedback("Export failed — couldn't write the file")
        }
    }
}
