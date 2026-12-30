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

import AVFoundation
import Foundation

public enum EngineID: String, Codable, Sendable {
    case appleSpeech
    case parakeet
}

public enum AssetStatus: Sendable {
    case ready
    /// `prepare(for:progress:)` installs the model.
    case needsDownload
    /// This Mac or this locale cannot run the engine at all.
    case unsupportedLocale
}

public struct Segment: Equatable, Sendable {
    /// Seconds from the stream's first frame, counted in frames, not wall clock.
    public let start: TimeInterval
    public let end: TimeInterval
    /// As the engine wrote it, leading space included: finals concatenated in order are the transcript.
    public let text: String
    public let isFinal: Bool
    /// Mean per-token confidence in 0...1, when the engine reports one.
    public let confidence: Double?
    public let engineID: EngineID

    public init(
        start: TimeInterval, end: TimeInterval, text: String, isFinal: Bool,
        confidence: Double?, engineID: EngineID
    ) {
        self.start = start
        self.end = end
        self.text = text
        self.isFinal = isFinal
        self.confidence = confidence
        self.engineID = engineID
    }
}

public protocol TranscriptionEngine: Sendable {
    var id: EngineID { get }
    func assetStatus(for locale: Locale) async -> AssetStatus
    /// Reserves the locale and installs its model, reporting fraction complete
    /// from any thread. `start` never calls it, so no dictation waits on a download.
    func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
    /// `partials` asks for volatile segments as early as possible, which may
    /// cost final accuracy; with false, `segments` carries finals only.
    /// Throws `TranscriptionError.speechModelNotInstalled` or
    /// `.speechLocaleUnsupported` when `assetStatus` is not `.ready`.
    func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream
}

public protocol TranscriptionStream: AnyObject, Sendable {
    /// Iterate once. A volatile segment replaces the previous volatile one. A
    /// final segment replaces all volatile text up to its end and is never revised.
    var segments: AsyncThrowingStream<Segment, Error> { get }
    /// Any PCM format; the engine converts and copies, so the caller may reuse
    /// the buffer. Not real-time safe: it locks, allocates and yields. Call it
    /// from a serial queue, never a Core Audio IOProc thread (architecture section 5.4).
    func feed(_ buffer: AVAudioPCMBuffer)
    /// Ends input. Returns after the last final segment, or throws the stream's error.
    func finish() async throws
    /// Stops now. `segments` and `finish` end with `CancellationError`.
    func cancel()
}
