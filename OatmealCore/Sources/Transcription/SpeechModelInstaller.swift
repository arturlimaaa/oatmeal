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

/// Installs on-device language models in the background, one install per
/// language at a time, and publishes progress for Settings and the pill
/// (PRD 01 R13). No dictation ever waits on it.
@MainActor
public final class SpeechModelInstaller: ObservableObject {
    public enum State: Equatable, Sendable {
        case installing(Double)
        case failed
    }

    /// Keyed by locale identifier. Absent when installed, unsupported or never asked.
    @Published public private(set) var states: [String: State] = [:]
    /// Fired when a model finishes installing, so queued dictations can transcribe.
    public var onInstalled: ((Locale) -> Void)?

    private let engine: any TranscriptionEngine
    private var running: [String: Task<Bool, Never>] = [:]

    public init(engine: any TranscriptionEngine) {
        self.engine = engine
    }

    /// The install's task, true once the model is usable. A second call joins the running install,
    /// so a meeting can wait on one dictation started.
    @discardableResult
    public func install(_ locale: Locale) -> Task<Bool, Never> {
        let id = locale.identifier
        if let install = running[id] { return install }
        let install = Task {
            defer { running[id] = nil }
            let status = await engine.assetStatus(for: locale)
            guard status == .needsDownload else {
                states[id] = nil
                return status == .ready
            }
            states[id] = .installing(0)
            do {
                try await engine.prepare(for: locale) { fraction in
                    Task { @MainActor [weak self] in
                        // A report that lands after the install ended must not resurrect it.
                        guard let self, self.running[id] != nil else { return }
                        self.states[id] = .installing(fraction)
                    }
                }
                states[id] = nil
                Log.transcription.info("speech model installed for \(id, privacy: .public)")
                onInstalled?(locale)
                return true
            } catch {
                Log.transcription.error("speech model install failed for \(id, privacy: .public): \(error)")
                states[id] = .failed
                return false
            }
        }
        running[id] = install
        return install
    }

    func isInstalling(_ locale: Locale) -> Bool { running[locale.identifier] != nil }
}
