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
import FluidAudio
import Foundation

/// On-device transcription with Parakeet TDT v3 through FluidAudio's sliding
/// windows. Inference runs on this Mac and audio never leaves it. `prepare`
/// downloads the model once into FluidAudio's Application Support cache.
public struct ParakeetEngine: TranscriptionEngine {
    public var id: EngineID { .parakeet }
    private let directory: URL
    private let models: ModelCache

    public init() {
        self.init(directory: AsrModels.defaultCacheDirectory(for: .v3))
    }

    /// True when the model is already downloaded. A file check; it never fetches.
    public static var modelOnDisk: Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
    }

    /// `directory` is the model folder; tests point it at a broken one.
    init(directory: URL) {
        self.directory = directory
        models = ModelCache(directory: directory)
    }

    public func assetStatus(for locale: Locale) async -> AssetStatus {
        guard Self.language(locale) != nil else { return .unsupportedLocale }
        return AsrModels.modelsExist(at: directory, version: .v3) ? .ready : .needsDownload
    }

    public func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard Self.language(locale) != nil else { throw TranscriptionError.speechLocaleUnsupported }
        try await AsrModels.download(to: directory, version: .v3) { progress($0.fractionCompleted) }
        progress(1)
    }

    public func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
        guard let language = Self.language(locale) else { throw TranscriptionError.speechLocaleUnsupported }
        guard await assetStatus(for: locale) == .ready else { throw TranscriptionError.speechModelNotInstalled }
        let loaded = try await models.load()
        let final = SlidingWindowAsrManager(config: SlidingWindowAsrConfig.default.applying(language: language))
        try await final.loadModels(loaded)
        // Short windows show words early but cost accuracy, so they only feed the partials.
        let preview = partials ? SlidingWindowAsrManager(config: Self.previewWindows.applying(language: language)) : nil
        try await preview?.loadModels(loaded)
        return try await ParakeetStream.start(final, preview: preview)
    }

    /// One window per second of audio. On the FLEURS fixtures the first partial
    /// came within about 2 s of speech onset, against 13 s of audio for the
    /// default windows, at 4 to 9 more WER points (docs/bench).
    private static let previewWindows = SlidingWindowAsrConfig(
        chunkSeconds: 1, leftContextSeconds: 13, rightContextSeconds: 1)

    /// Parakeet v3 covers 25 European languages; Oatmeal offers English and Portuguese (PRD 01).
    private static func language(_ locale: Locale) -> Language? {
        switch locale.language.languageCode {
        case .english: .english
        case .portuguese: .portuguese
        default: nil
        }
    }
}

/// Loads the models once per engine. Loading compiles them for this Mac, and
/// every stream, a meeting's two included, can share one copy.
private actor ModelCache {
    private let directory: URL
    private var loading: Task<AsrModels, Error>?

    init(directory: URL) {
        self.directory = directory
    }

    func load() async throws -> AsrModels {
        // `loadLocal` never downloads. `AsrModels.load` can delete a broken cache and fetch 470 MB inside `start`.
        let task = loading ?? Task { [directory] in
            do {
                return try AsrModels.loadLocal(from: directory, version: .v3)
            } catch {
                Log.transcription.error("Parakeet model failed to load: \(error)")
                // ponytail: `prepare` keeps files that exist, so it cannot repair a broken cache.
                // Delete the folder by hand, or add a forced re-download if this is ever seen.
                throw TranscriptionError.speechModelNotInstalled
            }
        }
        loading = task
        do {
            return try await task.value
        } catch {
            loading = nil
            throw error
        }
    }
}

/// One session: the final manager decodes 11 s windows for the transcript,
/// and an optional preview manager decodes short windows for partials. The
/// managers are actors and `feed` is synchronous, so one task forwards
/// buffers to both in feed order.
/// ponytail: one final segment, at `finish`. Enough for dictation; a meeting
/// needs confirmed windows as finals while it runs (PRD 02 final lag).
final class ParakeetStream: TranscriptionStream, @unchecked Sendable {
    let segments: AsyncThrowingStream<Segment, Error>
    private let output: AsyncThrowingStream<Segment, Error>.Continuation
    private let input: AsyncStream<AVAudioPCMBuffer>.Continuation
    private let manager: SlidingWindowAsrManager
    private let preview: SlidingWindowAsrManager?
    private let lock = NSLock()
    private var fed: TimeInterval = 0
    private var failure: Error?
    private var forwarder: Task<Void, Never>?
    private var hypotheses: Task<Void, Never>?

    private init(
        _ manager: SlidingWindowAsrManager, preview: SlidingWindowAsrManager?,
        input: AsyncStream<AVAudioPCMBuffer>.Continuation
    ) {
        (segments, output) = AsyncThrowingStream.makeStream(of: Segment.self)
        self.manager = manager
        self.preview = preview
        self.input = input
    }

    static func start(_ manager: SlidingWindowAsrManager, preview: SlidingWindowAsrManager?) async throws -> ParakeetStream {
        try await manager.startStreaming()
        try await preview?.startStreaming()
        let (buffers, input) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        let stream = ParakeetStream(manager, preview: preview, input: input)
        if let preview {
            // Subscribed before any audio is forwarded, so no window is missed.
            let updates = await preview.transcriptionUpdates
            stream.hypotheses = Task { [weak stream] in
                for await _ in updates {
                    // An update carries one window; the manager holds the whole text so far.
                    let text = [await preview.confirmedTranscript, await preview.volatileTranscript]
                        .filter { !$0.isEmpty }.joined(separator: " ")
                    if !text.isEmpty { stream?.yield(text, isFinal: false) }
                }
            }
        }
        stream.forwarder = Task {
            for await buffer in buffers {
                await manager.streamAudio(buffer)
                await preview?.streamAudio(buffer)
            }
        }
        return stream
    }

    deinit {
        input.finish()
        hypotheses?.cancel()
        Task { [manager, preview] in
            await manager.cancel()
            await preview?.cancel()
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        // A deep copy, because the caller may reuse its buffer.
        guard let copy = buffer.copy() as? AVAudioPCMBuffer else { return }
        lock.withLock { fed += Double(buffer.frameLength) / buffer.format.sampleRate }
        input.yield(copy)
    }

    func finish() async throws {
        input.finish()
        await forwarder?.value
        do {
            try lock.withLock { if let failure { throw failure } }
            // Partials end at release. Awaiting the task keeps every volatile before the final,
            // and stopping the preview leaves the final flush the Neural Engine to itself.
            await preview?.cancel()
            hypotheses?.cancel()
            await hypotheses?.value
            let text = try await manager.finish()
            try lock.withLock { if let failure { throw failure } }
            if !text.isEmpty { yield(text, isFinal: true) }
            output.finish()
        } catch {
            fail(error)
            throw lock.withLock { failure } ?? error
        }
    }

    func cancel() { fail(CancellationError()) }

    private func yield(_ text: String, isFinal: Bool) {
        let end = lock.withLock { fed }
        output.yield(Segment(start: 0, end: end, text: text, isFinal: isFinal, confidence: nil, engineID: .parakeet))
    }

    /// The first failure wins and ends `segments`.
    private func fail(_ error: Error) {
        let first = lock.withLock {
            guard failure == nil else { return false }
            failure = error
            return true
        }
        guard first else { return }
        input.finish()
        forwarder?.cancel()
        hypotheses?.cancel()
        output.finish(throwing: error)
        Task { [manager, preview] in
            await manager.cancel()
            await preview?.cancel()
        }
    }
}
