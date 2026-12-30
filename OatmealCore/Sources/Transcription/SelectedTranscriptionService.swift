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

import Foundation

/// Reads the user's provider choice on every dictation, so changing the engine
/// in Settings takes effect on the next hold rather than the next launch.
///
/// Cloud runs only when the user selected it. When on-device is selected but
/// cannot run, the dictation fails with the on-device error and never falls
/// back to cloud, which would send audio the user did not agree to send
/// (architecture doc section 9, PRD README owner decision 2).
public struct SelectedTranscriptionService: TranscriptionServicing {
    private let cloud: TranscriptionServicing
    private let local: TranscriptionServicing
    private let selection: @Sendable () -> TranscriptionProviderID

    public init(
        cloud: TranscriptionServicing,
        local: TranscriptionServicing,
        selection: @escaping @Sendable () -> TranscriptionProviderID
    ) {
        self.cloud = cloud
        self.local = local
        self.selection = selection
    }

    public func transcribe(
        audioURL: URL, durationSeconds: Double, context: DictationContext
    ) async throws -> TranscriptionResult {
        let provider = selection() == .local ? local : cloud
        return try await provider.transcribe(
            audioURL: audioURL, durationSeconds: durationSeconds, context: context)
    }
}
