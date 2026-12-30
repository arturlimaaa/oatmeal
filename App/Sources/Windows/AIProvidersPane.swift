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

/// The meeting-notes provider. None by default. Picking a cloud provider asks first,
/// because meeting text then leaves the Mac.
struct AIProvidersPane: View {
    private let settings = SettingsStore()
    @State private var provider: Provider? = SettingsStore().enhancementProvider
    @State private var pendingCloud: Provider?
    @State private var apiKey = ""
    @State private var hasKey = false
    @State private var model = ""
    @State private var installedModels: [String] = []
    @State private var message: String?
    @State private var shownRequest: String?

    /// Privacy & Storage reads this too, so both panes list the same items.
    static let sentItems = "After each meeting: the final transcript text with Me or Them and times, your typed notes, the calendar event title, attendee names and the meeting language."
    private static let neverSent = "Audio and attendee email addresses."

    /// "Show Request" renders this meeting, so the user sees the real shape before any meeting is sent.
    private static let example = EnhancementInput(
        language: "en-US",
        event: .init(title: "Weekly sync", attendees: ["Alex Kim"]),
        typedNotes: "- launch date?",
        segments: [
            .init(channel: .me, startSeconds: 2, endSeconds: 5, text: "Can we lock the launch date today?"),
            .init(channel: .them, startSeconds: 6, endSeconds: 10, text: "Not yet, I'll confirm with legal by Friday."),
        ]
    )

    var body: some View {
        Form {
            Section {
                Picker("Provider", selection: Binding(get: { provider }, set: choose)) {
                    Text("None").tag(Provider?.none)
                    ForEach(Provider.allCases, id: \.self) { Text($0.displayName).tag(Provider?.some($0)) }
                }
            } header: {
                Text("Meeting notes")
            } footer: {
                Text("After a meeting, the provider turns the transcript and your typed notes into a summary, decisions and action items. With None, nothing is sent.")
            }

            if let provider {
                if let account = provider.keychainAccount {
                    keySection(provider, account: account)
                }
                modelSection(provider)
                disclosureSection(provider)
            }
        }
        .onAppear(perform: load)
        .alert(
            "Send meeting text to \(pendingCloud?.displayName ?? "")?",
            isPresented: Binding(get: { pendingCloud != nil }, set: { if !$0 { pendingCloud = nil } }),
            presenting: pendingCloud
        ) { cloud in
            Button("Enable \(cloud.displayName)") { apply(cloud) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("\(Self.sentItems)\n\nNever sent: \(Self.neverSent)")
        }
        .sheet(isPresented: Binding(get: { shownRequest != nil }, set: { if !$0 { shownRequest = nil } })) {
            requestSheet
        }
    }

    private func keySection(_ provider: Provider, account: KeychainStore.Account) -> some View {
        Section {
            HStack {
                SecureField("API key", text: $apiKey, prompt: Text(hasKey ? "Stored in Keychain" : "Paste your key"))
                    .font(Font.om.meta)
                Image(systemName: hasKey ? "checkmark.circle" : "key.slash").foregroundStyle(Color.om.ink2)
            }
            HStack {
                Button("Save Key") { saveKey(account) }
                    .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if hasKey {
                    Button("Remove Key", role: .destructive) {
                        KeychainStore.deleteAPIKey(account: account, notify: true)
                        hasKey = false
                    }
                }
            }
        } header: {
            Text("\(provider.displayName) API key")
        } footer: {
            Text(provider == .gemini
                 ? "Stored in your Mac's Keychain. Cloud dictation uses the same Gemini key."
                 : "Stored in your Mac's Keychain and sent only to \(provider.displayName).")
        }
    }

    private func modelSection(_ provider: Provider) -> some View {
        Section {
            // A setter binding, so loading a provider's stored value never writes it back.
            TextField("Model", text: Binding(get: { model }, set: { value in
                model = value
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                settings.setEnhancementModelOverride(trimmed.isEmpty ? nil : trimmed, for: provider)
            }), prompt: Text(provider.defaultModel ?? "Pick an installed model"))
            .font(Font.om.meta)
            if provider == .ollama {
                HStack {
                    Button("Find Installed Models") { findOllamaModels() }
                    if !installedModels.isEmpty {
                        Menu("Choose") {
                            ForEach(installedModels, id: \.self) { name in
                                Button(name) {
                                    model = name
                                    settings.setEnhancementModelOverride(name, for: .ollama)
                                }
                            }
                        }
                        .fixedSize()
                    }
                }
            }
        } header: {
            Text("Model")
        } footer: {
            Text(provider.isLocal
                 ? "Ollama must be running on this Mac. With its default 4,096-token window, notes cover only the first few minutes of a meeting and say where they stop. If notes fail as cut off, start Ollama with OLLAMA_CONTEXT_LENGTH=16384."
                 : "Leave blank for the default.")
        }
    }

    private func disclosureSection(_ provider: Provider) -> some View {
        Section {
            LabeledContent(provider.isLocal ? "Sent to Ollama on this Mac" : "Sent to \(provider.displayName)") {
                Text(Self.sentItems)
            }
            LabeledContent("Never sent") { Text(Self.neverSent) }
            Button("Show Request…") { showRequest(provider) }
            if let message {
                Text(message).font(Font.om.caption).foregroundStyle(Color.om.ember)
            }
        } header: {
            Text("What leaves your Mac")
        } footer: {
            Text(provider.isLocal ? "Ollama runs on this Mac, so meeting text stays here." : "Text only. Meeting audio never leaves your Mac.")
        }
    }

    private var requestSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Example request for a two-line meeting").font(Font.om.sectionTitle)
            Text("This is the exact body Oatmeal sends. Your API key is redacted.")
                .font(Font.om.caption).foregroundStyle(Color.om.ink2)
            ScrollView {
                Text(shownRequest ?? "")
                    .font(Font.om.meta)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done") { shownRequest = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 640, height: 520)
    }

    private func choose(_ next: Provider?) {
        if let next, !next.isLocal {
            pendingCloud = next
        } else {
            apply(next)
        }
    }

    private func apply(_ next: Provider?) {
        provider = next
        settings.setEnhancementProvider(next)
        load()
    }

    private func load() {
        provider = settings.enhancementProvider
        hasKey = provider?.keychainAccount.map { KeychainStore.loadAPIKey(account: $0) != nil } ?? false
        model = provider.flatMap { settings.enhancementModelOverride(for: $0) } ?? ""
        apiKey = ""
        installedModels = []
        message = nil
    }

    private func saveKey(_ account: KeychainStore.Account) {
        if KeychainStore.saveAPIKey(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), account: account) {
            apiKey = ""
            hasKey = true
            message = nil
        } else {
            message = "Couldn't save the key to your Keychain. Try again."
        }
    }

    private func findOllamaModels() {
        Task {
            do {
                installedModels = try await ChatCompletionsClient.models(baseURL: Provider.ollama.baseURL, apiKey: nil)
                message = installedModels.isEmpty ? "Ollama has no models installed. Run \"ollama pull\" first." : nil
            } catch {
                message = "Couldn't reach Ollama. \(error.localizedDescription)"
            }
        }
    }

    private func showRequest(_ provider: Provider) {
        do {
            // The preview redacts the key, so a stand-in lets the user look before saving one.
            let client = try provider.makeClient(
                apiKey: "redacted", modelOverride: settings.enhancementModelOverride(for: provider), baseURL: provider.baseURL)
            shownRequest = try client.preview(for: NoteEnhancementPromptV3.render(Self.example, budgetTokens: provider.tokenBudget).prompt)
        } catch {
            message = error.localizedDescription
        }
    }
}
