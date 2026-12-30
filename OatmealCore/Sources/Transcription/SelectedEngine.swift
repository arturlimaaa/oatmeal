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

/// The on-device engine Settings › Dictation picked, decided per call. Parakeet
/// runs only while `useParakeet` says so, which the app ties to its model being
/// on disk; otherwise Apple's engine runs.
public struct SelectedEngine: TranscriptionEngine {
    private let apple: any TranscriptionEngine
    private let parakeet: any TranscriptionEngine
    private let useParakeet: @Sendable () -> Bool

    public init(apple: any TranscriptionEngine, parakeet: any TranscriptionEngine, useParakeet: @escaping @Sendable () -> Bool) {
        self.apple = apple
        self.parakeet = parakeet
        self.useParakeet = useParakeet
    }

    private var current: any TranscriptionEngine { useParakeet() ? parakeet : apple }

    public var id: EngineID { current.id }

    public func assetStatus(for locale: Locale) async -> AssetStatus {
        await current.assetStatus(for: locale)
    }

    /// Apple's model only. Parakeet's 470 MB download is the owner's decision (operator item 30).
    public func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await apple.prepare(for: locale, progress: progress)
    }

    public func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
        try await current.start(locale: locale, partials: partials)
    }
}
