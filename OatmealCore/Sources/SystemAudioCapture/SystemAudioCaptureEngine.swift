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

import Accelerate
import AVFoundation
import CoreAudio
import Synchronization

/// The Them channel: every process except Oatmeal, through a Core Audio process tap.
///
/// The IO block only copies into a preallocated ring (PRD 02 R5). A serial queue drains the ring
/// every 50 ms, converts to 16 kHz mono Int16, writes the CAF, and hands that same buffer to its
/// buffer subscribers. The watchdog (R7) ticks on the same queue, which owns all mutable state.
public final class SystemAudioCaptureEngine: AudioCapturing, AudioBufferSource, @unchecked Sendable {
    public var onLevel: ((Float) -> Void)?
    public var onDeviceChange: ((String) -> Void)?
    public var onWriteFailure: (() -> Void)?
    public var onEngineDied: ((String) -> Void)?
    /// The watchdog's verdict each time it changes, on the capture queue. nil means healthy again.
    public var onFault: ((SystemAudioFault?) -> Void)?

    static let fileFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private static let maxRebuilds = 5

    private let backend: TapBackend
    private let buildTimeout: TimeInterval
    private let writeToFile: (CAFWriter, AVAudioPCMBuffer) throws -> Void
    private let fanOut = BufferFanOut()
    private let queue = DispatchQueue(label: "com.arturlimaaa.oatmeal.them", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "com.arturlimaaa.oatmeal.them.io", qos: .userInteractive)

    // Everything below is confined to `queue`.
    private var tap: ProcessTap?
    private var run: Run?
    private var writer: CAFWriter?
    private var timer: DispatchSourceTimer?
    private var watchdog = SystemAudioWatchdog(startedAt: 0)
    private var lastWatchdogTick: TimeInterval = 0
    private var intervalPeak: Float?
    private var reportedFault: SystemAudioFault?
    private var framesWritten: Int64 = 0
    private var gapMarkers: [Double] = []
    private var peakLevel: Float = 0
    private var droppedTotal = 0
    private var rebuilds = 0
    private var rebuildPending = false
    /// Counts tap builds. The HAL can deliver a notification it queued before its listener was
    /// removed, so a listener acts only while its own tap is the current one.
    private var generation = 0
    private var consecutiveWriteFailures = 0
    private var writeFailureReported = false
    private var stopped = true

    /// `write` exists so a test can fail a CAF write mid-stream.
    init(
        backend: TapBackend, buildTimeout: TimeInterval = ProcessTap.buildTimeout,
        write: @escaping (CAFWriter, AVAudioPCMBuffer) throws -> Void = { try $0.write($1) }
    ) {
        self.backend = backend
        self.buildTimeout = buildTimeout
        writeToFile = write
    }

    public convenience init() {
        self.init(backend: HALTapBackend())
    }

    deinit {
        timer?.cancel()
        tap?.destroy(backend)
    }

    /// Builds the tap and starts writing `url`. Never call it from a callback: it waits on the capture queue.
    /// ponytail: an unanswered permission prompt blocks the caller, the main actor in a meeting, for up to
    /// `ProcessTap.buildTimeout`: on Retry before the person answers, or when a probed grant was reset.
    /// Make `AudioCapturing.start` async if that stall matters.
    public func start(writingTo url: URL) throws {
        try queue.sync {
            writer = try CAFWriter(url: url, format: Self.fileFormat)
            framesWritten = 0
            gapMarkers = []
            peakLevel = 0
            droppedTotal = 0
            rebuilds = 0
            consecutiveWriteFailures = 0
            writeFailureReported = false
            reportedFault = nil
            do {
                try buildTap()
            } catch {
                writer?.close()
                writer = nil
                throw error
            }
            stopped = false
            startTimer()
        }
    }

    public func addBufferSubscriber(_ onBuffer: @escaping (AVAudioPCMBuffer, UInt64) -> Void) -> UUID {
        fanOut.add(onBuffer)
    }

    public func removeBufferSubscriber(_ id: UUID) {
        fanOut.remove(id)
    }

    /// Runs on the capture queue, so every buffer delivery has happened when it returns.
    public func stop() async -> AudioCaptureResult {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.finish()) }
        }
    }

    /// Retry (PRD 02 R7): rebuilds tap and aggregate, keeps appending to the CAF, adds a gap marker.
    /// It resets the rebuild circuit breaker, because the user asked for it.
    public func rebuild() {
        queue.async { [self] in
            guard !stopped else { return }
            rebuilds = 0
            rebuildTap()
        }
    }

    /// Samples lost to ring overflow this session. Zero unless the capture queue stalled for seconds.
    var droppedSamples: Int {
        queue.sync { droppedTotal + (run?.ring.dropped ?? 0) }
    }

    // MARK: - Capture queue

    private func buildTap() throws {
        generation += 1
        let generation = generation
        // The build runs on its own thread; `make` returning orders that write before this read.
        var built: Run?
        tap = try ProcessTap.make(
            backend: backend, queue: queue, ioQueue: ioQueue, timeout: buildTimeout,
            ioBlock: { format in
                let run = try Run(format: format)
                built = run
                return run.ioBlock()
            },
            onInvalidated: { [weak self] in self?.scheduleRebuild(generation: generation) })
        run = built
        let now = ProcessInfo.processInfo.systemUptime
        watchdog = SystemAudioWatchdog(startedAt: now)
        lastWatchdogTick = now
        intervalPeak = nil
        report(nil)
    }

    private func tearDownTap() {
        // AudioDeviceStop returns after the last IO block, so draining now loses nothing.
        tap?.destroy(backend)
        tap = nil
        drain(flushing: true)
        droppedTotal += run?.ring.dropped ?? 0
        run = nil
    }

    private func scheduleRebuild(generation: Int) {
        // With no live tap (the breaker tripped, or a rebuild failed) there is nothing to rebuild.
        guard !stopped, !rebuildPending, tap != nil, generation == self.generation else { return }
        rebuildPending = true
        // A lost device fires several listeners at once; one rebuild answers them all.
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            rebuildPending = false
            guard !stopped, generation == self.generation else { return }
            rebuilds += 1
            guard rebuilds <= Self.maxRebuilds else {
                tearDownTap()
                Log.audio.error("SystemAudioCapture: circuit breaker tripped after \(Self.maxRebuilds) rebuilds; them.caf is kept")
                onEngineDied?("System audio kept reconnecting")
                return
            }
            if rebuildTap() {
                onDeviceChange?("System audio device changed, kept recording")
            }
        }
    }

    @discardableResult
    private func rebuildTap() -> Bool {
        tearDownTap()
        gapMarkers.append(Double(framesWritten) / Self.fileFormat.sampleRate)
        do {
            try buildTap()
            return true
        } catch {
            Log.audio.error("SystemAudioCapture: rebuild failed: \(String(describing: error), privacy: .public)")
            onEngineDied?("System audio stopped")
            return false
        }
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        drain()
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastWatchdogTick >= 1 else { return }
        lastWatchdogTick = now
        let fault = watchdog.tick(at: now, peak: intervalPeak, othersPlaying: backend.otherProcessIsOutputting)
        intervalPeak = nil
        report(fault)
    }

    private func report(_ fault: SystemAudioFault?) {
        guard fault != reportedFault else { return }
        reportedFault = fault
        if let fault {
            Log.audio.error("SystemAudioCapture: watchdog raised \(String(describing: fault), privacy: .public)")
        } else {
            Log.audio.info("SystemAudioCapture: watchdog cleared")
        }
        onFault?(fault)
    }

    /// `flushing` also empties the resampler, which otherwise keeps the last ~16 ms of the run.
    private func drain(flushing: Bool = false) {
        guard let run, let writer else { return }
        let chunk = run.chunk
        let samples = chunk.floatChannelData![0]
        while true {
            let count = run.ring.read(into: samples, maxCount: Int(chunk.frameCapacity))
            guard count > 0 else { break }
            chunk.frameLength = AVAudioFrameCount(count)
            var peak: Float = 0
            var rms: Float = 0
            vDSP_maxmgv(samples, 1, &peak, vDSP_Length(count))
            vDSP_rmsqv(samples, 1, &rms, vDSP_Length(count))
            intervalPeak = max(intervalPeak ?? 0, peak)
            let level = AudioLevelCurve.level(fromRMS: rms)
            peakLevel = max(peakLevel, level)
            onLevel?(level)
            if let out = run.convert(chunk) { emit(out, run: run, writer: writer) }
        }
        if flushing, let tail = run.convert(nil) { emit(tail, run: run, writer: writer) }
        let dropped = run.ring.dropped
        if dropped > run.reportedDropped {
            Log.audio.error("SystemAudioCapture: ring overflow, \(dropped - run.reportedDropped) samples dropped")
            run.reportedDropped = dropped
        }
    }

    private func emit(_ buffer: AVAudioPCMBuffer, run: Run, writer: CAFWriter) {
        let hostTime = run.hostTime(of: buffer)
        // Only what reached the CAF, so subscribers can treat a frame count as a CAF offset.
        guard write(buffer, to: writer) else { return }
        fanOut.send(buffer, hostTime: hostTime)
    }

    private func write(_ buffer: AVAudioPCMBuffer, to writer: CAFWriter) -> Bool {
        do {
            try writeToFile(writer, buffer)
            framesWritten += Int64(buffer.frameLength)
            consecutiveWriteFailures = 0
            return true
        } catch {
            Log.audio.error("SystemAudioCapture: CAF write failed: \(error)")
            consecutiveWriteFailures += 1
            // About 0.75 s of sustained failure, as the mic engine's F22 rule.
            guard consecutiveWriteFailures >= 15, !writeFailureReported else { return false }
            writeFailureReported = true
            onWriteFailure?()
            return false
        }
    }

    private func finish() -> AudioCaptureResult {
        if !stopped {
            stopped = true
            timer?.cancel()
            timer = nil
            tearDownTap()
            writer?.close()
            writer = nil
        }
        return AudioCaptureResult(
            framesWritten: framesWritten,
            durationSeconds: Double(framesWritten) / Self.fileFormat.sampleRate,
            gapMarkers: gapMarkers,
            peakLevel: peakLevel,
            writtenPeakLevel: peakLevel,
            peakIsTrustworthy: framesWritten > 0)
    }
}

/// One tap lifetime: the ring the IO block fills, and what the capture queue drains it with.
private final class Run {
    let ring: SampleRing
    /// The capture queue's scratch: mono Float32 at the tap rate, refilled from the ring.
    let chunk: AVAudioPCMBuffer
    var reportedDropped = 0
    private let converter: AVAudioConverter
    private let channels: Int
    private let interleaved: Bool
    /// Host time of the run's first frame, stored once by the IO block.
    private let anchor = Atomic<UInt64>(0)
    private var frames: Int64 = 0

    init(format: AudioStreamBasicDescription) throws {
        guard format.isFloat32PCM, format.mSampleRate > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.mSampleRate, channels: 1, interleaved: false),
              let chunk = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(format.mSampleRate / 10)),
              let converter = AVAudioConverter(from: mono, to: SystemAudioCaptureEngine.fileFormat)
        else {
            throw SystemAudioCaptureError.unsupportedTapFormat(String(describing: format))
        }
        channels = Int(format.mChannelsPerFrame)
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        // Four seconds of slack before a stalled capture queue costs samples.
        ring = SampleRing(capacity: Int(format.mSampleRate) * 4)
        self.chunk = chunk
        self.converter = converter
    }

    func ioBlock() -> AudioDeviceIOBlock {
        { [self] _, input, inputTime, _, _ in ingest(input, hostTime: inputTime.pointee.mHostTime) }
    }

    /// Real-time: no allocation, locks, logging or Swift concurrency. Mixes the tap's channels to mono straight into the ring.
    private func ingest(_ list: UnsafePointer<AudioBufferList>, hostTime: UInt64) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let tapBuffers = interleaved ? 1 : channels
        // ponytail: assumes the tap's streams follow the host device's input streams, which the
        // built-in output does not have. Read the aggregate's stream layout if a fallback host with inputs misbehaves.
        guard buffers.count >= tapBuffers else { return }
        let first = buffers.count - tapBuffers
        let frames = Int(buffers[first].mDataByteSize) / MemoryLayout<Float>.size / (interleaved ? channels : 1)
        guard frames > 0 else { return }
        if anchor.load(ordering: .relaxed) == 0 { anchor.store(hostTime, ordering: .relaxed) }
        let channels = channels
        let scale = 1 / Float(channels)
        if interleaved {
            guard let data = buffers[first].mData?.assumingMemoryBound(to: Float.self) else { return }
            ring.write(count: frames) { i in
                var sum: Float = 0
                for c in 0..<channels { sum += data[i * channels + c] }
                return sum * scale
            }
        } else {
            ring.write(count: frames) { i in
                var sum: Float = 0
                for c in 0..<channels {
                    if let data = buffers[first + c].mData { sum += data.assumingMemoryBound(to: Float.self)[i] }
                }
                return sum * scale
            }
        }
    }

    /// Converts one drained chunk, or with nil, flushes the resampler at the end of the run.
    /// The converter keeps its resampler state across chunks.
    func convert(_ chunk: AVAudioPCMBuffer?) -> AVAudioPCMBuffer? {
        let target = SystemAudioCaptureEngine.fileFormat
        let frames = chunk.map { Double($0.frameLength) * target.sampleRate / $0.format.sampleRate } ?? 0
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(frames) + 1024) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            guard let chunk, !fed else {
                status.pointee = chunk == nil ? .endOfStream : .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return chunk
        }
        if let error {
            Log.audio.error("SystemAudioCapture: convert failed: \(error)")
            return nil
        }
        return out.frameLength > 0 ? out : nil
    }

    /// The host time of the buffer's first frame: the run's first frame plus the frames converted since.
    func hostTime(of buffer: AVAudioPCMBuffer) -> UInt64 {
        let rate = SystemAudioCaptureEngine.fileFormat.sampleRate
        defer { frames += Int64(buffer.frameLength) }
        return anchor.load(ordering: .relaxed) + AVAudioTime.hostTime(forSeconds: Double(frames) / rate)
    }
}
