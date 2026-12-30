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
import Speech

/// On-device streaming transcription with `SpeechTranscriber`. Inference runs in
/// a system XPC service and audio never leaves the Mac. The measurements behind
/// each choice here are in docs/design/spike-apple-speech.md.
public struct AppleSpeechEngine: TranscriptionEngine {
    public var id: EngineID { .appleSpeech }

    /// False on hardware that cannot run `SpeechTranscriber` at all.
    public static var isAvailable: Bool { SpeechTranscriber.isAvailable }

    public init() {}

    public func assetStatus(for locale: Locale) async -> AssetStatus {
        guard let locale = await Self.supported(locale) else { return .unsupportedLocale }
        // `AssetInventory.status` said "supported" for an installed en_US; this does not.
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [Self.transcriber(locale, partials: false)])
        return format == nil ? .needsDownload : .ready
    }

    public func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let locale = await Self.supported(locale) else { throw TranscriptionError.speechLocaleUnsupported }
        // Unreserved locales log that they will stop working, even when installed system-wide.
        try await AssetInventory.reserve(locale: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [Self.transcriber(locale, partials: false)]) {
            let observation = request.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
            defer { observation.invalidate() }
            try await request.downloadAndInstall()
        }
        progress(1)
    }

    public func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
        guard let locale = await Self.supported(locale) else { throw TranscriptionError.speechLocaleUnsupported }
        let transcriber = Self.transcriber(locale, partials: partials)
        // 16 kHz mono Int16. Anything else traps or fails late, so the stream converts.
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriptionError.speechModelNotInstalled
        }
        _ = try? await AssetInventory.reserve(locale: locale)
        // `.lingering` keeps the model warm between dictations: repeat setup drops to about 5 ms.
        let analyzer = SpeechAnalyzer(
            modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        try await analyzer.prepareToAnalyze(in: format)
        return try await AppleSpeechStream.start(analyzer, transcriber: transcriber, format: format)
    }

    /// `supportedLocale(equivalentTo:)` alone also maps locales this transcriber
    /// cannot run, such as ru_RU, so membership is checked too.
    private static func supported(_ locale: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable,
              let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        else { return nil }
        let supported = await SpeechTranscriber.supportedLocales
        return supported.contains { $0.identifier == equivalent.identifier } ? equivalent : nil
    }

    /// `.fastResults` brings the first partial to about 1 s, from 4 to 12 s, but
    /// changes finals too: a pt-BR "R$25.000" came back as "5.000". Batch callers
    /// therefore get finals only, with the options dictation always used.
    private static func transcriber(_ locale: Locale, partials: Bool) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale, transcriptionOptions: [],
            reportingOptions: partials ? [.volatileResults, .fastResults] : [],
            attributeOptions: [.transcriptionConfidence])
    }
}

/// One analyzer session. `feed` converts on the caller's queue. A task drains
/// results for the stream's whole life, because a wrong-format error arrives
/// only there, while input is still being accepted.
final class AppleSpeechStream: TranscriptionStream, @unchecked Sendable {
    let segments: AsyncThrowingStream<Segment, Error>
    private let output: AsyncThrowingStream<Segment, Error>.Continuation
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var failure: Error?
    private var results: Task<Void, Never>?

    private init(_ analyzer: SpeechAnalyzer, format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation) {
        (segments, output) = AsyncThrowingStream.makeStream(of: Segment.self)
        self.analyzer = analyzer
        self.format = format
        self.input = input
    }

    static func start(
        _ analyzer: SpeechAnalyzer, transcriber: SpeechTranscriber, format: AVAudioFormat
    ) async throws -> AppleSpeechStream {
        try await start(analyzer, results: transcriber.results.map { Segment($0) }, format: format)
    }

    /// Any analyzer module whose results map to segments; the Bench runs `DictationTranscriber` through it.
    static func start(
        _ analyzer: SpeechAnalyzer, results: some AsyncSequence<Segment, any Error> & Sendable, format: AVAudioFormat
    ) async throws -> AppleSpeechStream {
        let (inputs, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let stream = AppleSpeechStream(analyzer, format: format, input: input)
        stream.results = Task { [weak stream, output = stream.output] in
            do {
                for try await segment in results { output.yield(segment) }
                output.finish()
            } catch {
                stream?.fail(error)
                output.finish(throwing: error)
            }
        }
        do {
            try await analyzer.start(inputSequence: inputs)
        } catch {
            stream.cancel()
            throw error
        }
        return stream
    }

    deinit {
        input.finish()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }

    func feed(_ buffer: AVAudioPCMBuffer) { push(buffer) }

    func finish() async throws {
        push(nil)
        input.finish()
        if lock.withLock({ failure == nil }) {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { fail(error) }
        }
        await results?.value
        if let failure = lock.withLock({ failure }) { throw failure }
    }

    func cancel() { fail(CancellationError()) }

    /// The first failure wins. Cancelling the analyzer is what keeps `finish` from hanging.
    private func fail(_ error: Error) {
        let first = lock.withLock {
            guard failure == nil else { return false }
            failure = error
            return true
        }
        guard first else { return }
        input.finish()
        output.finish(throwing: error)
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }

    /// A nil buffer drains the frames the resampler holds back at end of input.
    private func push(_ buffer: AVAudioPCMBuffer?) {
        let error: Error? = lock.withLock {
            do {
                try convertAndYield(buffer)
                return nil
            } catch {
                return error
            }
        }
        if let error { fail(error) }
    }

    /// Caller holds the lock, so frames reach the analyzer in feed order.
    private func convertAndYield(_ buffer: AVAudioPCMBuffer?) throws {
        if let buffer, converter?.inputFormat != buffer.format {
            guard let fresh = AVAudioConverter(from: buffer.format, to: format) else {
                throw CocoaError(.featureUnsupported, userInfo: [NSDebugDescriptionErrorKey: "\(buffer.format)"])
            }
            fresh.downmix = true
            converter = fresh
        }
        guard let converter else { return }
        let frames = buffer.map { Double($0.frameLength) * format.sampleRate / $0.format.sampleRate } ?? 0
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames) + 1024) else {
            throw CocoaError(.featureUnsupported)
        }
        var pending = buffer
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            guard let next = pending else {
                inputStatus.pointee = buffer == nil ? .endOfStream : .noDataNow
                return nil
            }
            pending = nil
            inputStatus.pointee = .haveData
            return next
        }
        if status == .error { throw error ?? CocoaError(.featureUnsupported) }
        if out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
    }
}

private extension Segment {
    init(_ result: SpeechTranscriber.Result) {
        let confidences = result.text.runs.compactMap(\.transcriptionConfidence)
        self.init(
            start: result.range.start.seconds,
            end: result.range.end.seconds,
            text: String(result.text.characters),
            isFinal: result.isFinal,
            confidence: confidences.isEmpty ? nil : confidences.reduce(0, +) / Double(confidences.count),
            engineID: .appleSpeech)
    }
}
