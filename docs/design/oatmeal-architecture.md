# Oatmeal architecture

This doc is the module, storage and permission contract.

Design doc, 2026-10-22. It describes the code on that date, so file paths, line numbers and target counts have moved since. v2 paths carry the `oatmeal_v2:` prefix. Labels: V vendor, S single source, U unverified, ME author inference or proposed default.

## 1. Goal

Oatmeal is one menu bar macOS app that inserts hold-to-talk dictation into any app and records meetings as two channels, Me and Them, without a bot. Speech-to-text runs on device, notes stay local, and only text reaches an LLM, only when the user enabled a provider. Every stage either produces real output or shows an error while keeping the audio for retry.

## 2. Decisions

1. **One audio core for both modes.** Mic and system audio both conform to `AudioCapturing` (`OatmealCore/Sources/AudioEngine/AudioCapturing.swift:52-72`), write a crash-safe CAF, and emit 16 kHz mono buffers (section 5.3). Why: one set of invariants (zero-frame detection, gap markers, tail drain) instead of two.
2. **Streaming is the primary engine interface.** `TranscriptionEngine` takes buffers and yields segments; batch is a file-feeding adapter over it. Why: dictation latency and the live meeting transcript need the same path.
3. **Core Audio process tap, not ScreenCaptureKit.** Why: SCK re-prompts Screen Recording monthly on Sequoia [S] and an audio-only `SCStream` still needs a screen handler [S].
4. **Me/Them by channel, no acoustic diarization.** Why: the channel is ground truth; streaming diarization is 10-15 DER points worse than offline [V, FluidAudio]; Granola does the same [V].
5. **Two engine instances in a meeting, one per channel.** Recommended over one mixed stream, because mixing destroys the attribution that decision 4 depends on. The [speech spike](spike-apple-speech.md) (Q4) ran two, three and four `SpeechAnalyzer` instances in one process with no errors and the same words as single runs. `AppleSpeechEngineTests.testTwoStreamsTranscribeConcurrently` keeps that checked (section 6.5).
6. **Extend `history.sqlite` with a GRDB migration, no new store.** Why: GRDB, WAL, quarantine-and-rebuild and launch reindex already exist (`OatmealCore/Sources/HistoryStore/HistoryStore.swift:79-147`).
7. **Folders stay the source of truth, for meetings too.** Each meeting folder holds `meta.json`, `segments.jsonl`, `notes.md`; the DB is a rebuildable index. Why: `openOrRecreate` quarantines a corrupt DB and starts empty (`HistoryStore.swift:99-111`), which is safe only if nothing lives solely in the DB.
8. **No placeholder output.** A failed stage shows a typed error and keeps audio and typed notes. Why: brief decision 8; v2 wrote placeholder transcripts on failure.
9. **Never auto-record.** Detection produces a prompt; only a user click starts a meeting. Why: brief decision 9.
10. **LLM is text-only and opt-in.** `Notes` may not import `AudioEngine`, `SystemAudioCapture` or `Transcription`, and its request type, `EnhancementInput`, holds only text, times and a language tag, with no audio field. Why: makes "audio never goes to an LLM" true by construction.
11. **Cloud transcription is dictation-only.** Cloud transcription is an explicit opt-in engine for dictation only. Settings labels it as sending audio, and it is off by default. Meeting audio never leaves the machine. It is the Gemini engine (`OatmealCore/Sources/SessionCoordinator/Services.swift:35-41`). It runs only when the user selected it. When the selected on-device engine is not ready, the dictation fails with a visible reason and never falls back to cloud (section 9). Why: brief decision 4 says only text leaves the machine, so this departure is an owner decision (open question 2).
12. **Minimum macOS 26, Apple Silicon.** Removes `@available(macOS 26, *)` (`TranscriptionClient/AppleTranscriptionService.swift:30`), the `#available` fallback (`SelectedTranscriptionService.swift:39-42`), the "needs macOS 26" copy (`Services.swift:26-27,36`) and the 14.2 tap guard v2 needed. `SpeechTranscriber.isAvailable` stays: it reports hardware and locale, not OS.
13. **Dictation modules that stay.** `HotkeyEngine`, `AudioEngine`, `FormattingPipeline`, `InsertionEngine`, `HistoryStore`, `SessionCoordinator`, `Settings`, `Support`: dictation is complete and tested (182 tests, 5 skipped, per brief). `TranscriptionClient` stays and is renamed `Transcription`.
14. **`DesignSystem` lives in the core package.** It is its own SwiftUI library target in `OatmealCore`, with the fonts as resources, so `scripts/test.sh` runs the font-loading test ([PRD 05](../prd/05-design-system-and-screens.md) R2). It replaces `App/Sources/DesignSystem/`.
15. **Calendar link is columns on `meeting`, not a `calendar_link` table.** A meeting links to at most one event. Departure from the requested table list.
16. **Module boundaries are a rule, not yet compiler-enforced.** `OatmealCore/Package.swift:29-38` declares one target, and existing folders reference each other in cycles (section 4). Splitting targets is deferred; open question 6.
17. **A dictation's locale is fixed when it starts.** This agrees with [PRD 01](../prd/01-dictation.md) R6 and R7. One locale per stream is what `TranscriptionEngine.start(locale:partials:)` takes (section 6.1), and SpeechTranscriber needs one locale per instance (`AppleTranscriptionService.swift:32-35`). The optional second key binds to the other locale. `HotkeyIntent.begin` (`HotkeyEngine/HotkeyIntent.swift:20`) gains the key that fired, and `EventTapEngine` watches a list of keys instead of one (`EventTapEngine.swift:45`). The coordinator maps key to locale through `SettingsStore`.
18. **F5 becomes a selectable key, Right Option stays the default.** This agrees with [PRD 01](../prd/01-dictation.md) R14. Rebase `al/f5-hotkey` onto `main` after M0's renames land, so it does not conflict with them.
19. **The Apple engine is `SpeechTranscriber` with converted input, and `.fastResults` only when streaming.** Its stream converts every buffer to 16 kHz mono Int16, because other formats trap or fail late. A live stream reports `[.volatileResults, .fastResults]`, which brings the first partial from 4 to 12 s down to about 1 s. Batch decoding reports finals only, because `.fastResults` also changes finals: the pt-BR fixture's "R$25.000" became "5.000". Dictionary terms stay a post-hoc `ReplacementEngine` pass, because `SpeechTranscriber` ignores contextual strings. Why: [speech spike](spike-apple-speech.md) Q3 and Q5; section 6.2 has the details.

## 3. System map

Arrows mean "imports" or "calls".

```mermaid
flowchart LR
  subgraph APP["Oatmeal.app (App/Sources)"]
    AD[AppDelegate] --> DC[DictationController] & MC[MeetingController]
    DC --> HUD[Pill HUD]
    MC --> MW[Main, prompt and session windows]
    UI[Settings, Onboarding, StatusItem]
  end
  subgraph CORE["OatmealCore package"]
    SC[SessionCoordinator] --> HK[HotkeyEngine] & AE[AudioEngine] & TR[Transcription] & FP[FormattingPipeline] & IE[InsertionEngine] & HS[HistoryStore]
    MS[MeetingSession] --> AE & SAC[SystemAudioCapture] & TR & HS
    SAC --> AE
    NT[Notes] --> HS & CAL[Calendar]
    MD[MeetingDetection] --> CAL
    SR[Search] --> HS
    TR --> FP
    HS --> ST[Settings] --> SUP[Support]
    DS[DesignSystem] --> SUP
  end
  subgraph OS["Apple frameworks"]
    AVF[AVFoundation]
    HAL[CoreAudio HAL process tap + aggregate]
    SP[Speech: SpeechAnalyzer]
    EK[EventKit]
    AX[ApplicationServices AX + CGEvent]
  end
  subgraph PKG["Swift packages"]
    GRDB[GRDB 7]
    FA[FluidAudio, if M1 picks Parakeet]
  end
  subgraph EXT["External, opt-in"]
    LLM[OpenAI, Anthropic, Gemini via BYOK]
    OL[Ollama on localhost]
    GST[Gemini transcription, dictation only]
  end
  MW & UI & HUD --> DS
  DC --> SC
  MC --> MS & NT & MD
  AE --> AVF
  SAC & MD --> HAL
  TR --> SP & FA & GST
  CAL --> EK
  HK & IE --> AX
  HS --> GRDB
  NT --> LLM & OL
```

## 4. Module contract

A module is a source folder under `OatmealCore/Sources/`. `OatmealCore/Package.swift:29-38` builds them as one target, so the compiler does not enforce the "may import" column. `DesignSystem` is the exception, a library target of its own (decision 14). Existing cycles, recorded and not fixed here: `TranscriptionServicing` is declared in `SessionCoordinator/Services.swift:18` and used by `Transcription` (`AppleTranscriptionService.swift:31`) and `HistoryStore` (`RecoveryScanner.swift:83`, `RetryQueue.swift:149`); `Settings` references `TranscriptionProviderID` (`Settings/SettingsStore.swift:122`) while `RetentionPolicy` reads `SettingsStore` (`HistoryStore/RetentionPolicy.swift:23`). M1 moves the transcription types in `Services.swift:17-108` into `Transcription/`, which removes the first cycle with no code change. New code follows the column.

### Existing, kept

| Module | Responsibility | Owner types | May import | Keeps | Oracle |
|---|---|---|---|---|---|
| HotkeyEngine | System-wide hold, lock, cancel grammar | `EventTapEngine` (class), `HotkeyProcessor` (pure) | Support | `HotkeyEngine/*` | `HotkeyProcessorTests`, `HotkeyKeyTests` |
| AudioEngine | Mic capture, prewarm, CAF, device rebuild, metering; adds `onBuffer` subscribers so one mic engine feeds dictation and a meeting | `AudioCaptureEngine` (class), `AudioCapturing` (protocol), `CAFWriter` | Support | `AudioEngine/*` | `AudioMeteringTests`, `AudioLevelCurveTests`, new `AudioEngineFanOutTests` |
| FormattingPipeline | Dictionary replacement, fuzzy repair, cleanup validation | `ReplacementEngine`, `ValidationGate`, `PromptV1` | Support | `FormattingPipeline/*` | `ReplacementEngineTests`, `ValidationGateTests` |
| InsertionEngine | AX insert with read-back, guarded paste, clipboard floor | `InsertionCoordinator` (struct), `AXInserter`, `PasteInserter`, `SecureInput` | Support, SessionCoordinator (`DictationContext`) | `InsertionEngine/*` | Manual app matrix |
| HistoryStore | GRDB index, recovery, retry, retention; adds meeting tables | `HistoryStore` (class), `RecoveryScanner` (@MainActor class), `RetryQueue`, `RetentionPolicy` | Support, Settings, Transcription | `HistoryStore/*` | `HistoryStoreTests`, new `MeetingMigrationTests` |
| SessionCoordinator | Dictation lifecycle | `DictationCoordinator` (@MainActor class), `DictationStateMachine` (pure) | HotkeyEngine, AudioEngine, Transcription, FormattingPipeline, InsertionEngine, HistoryStore, Settings, Support | `SessionCoordinator/*` | `DictationStateMachineTests`, `DictationCoordinatorTests` |
| Settings | UserDefaults settings, dictionary; adds engine selection, meeting and provider settings | `SettingsStore`, `DictionaryStore`, new `EngineSelection` (struct) | Support, value types of HotkeyEngine and Transcription | `Settings/*` | `SettingsLiveUpdateTests`, new `EngineSelectionTests` |
| Support | Log, Keychain, FileLayout, reachability | `Log`, `KeychainStore`, `FileLayout` (enums) | nothing | `Support/*` minus `LegacyMigration.swift` | Covered by callers' tests |

### Existing, renamed

| Module | Responsibility | Owner types | May import | Keeps | Oracle |
|---|---|---|---|---|---|
| Transcription (was TranscriptionClient) | Engines behind one streaming protocol; batch adapter; Gemini dictation path | `TranscriptionEngine`, `TranscriptionStream` (protocols), `AppleSpeechEngine`, `ParakeetEngine` (if M1 picks it), `FileTranscriber` (was `AppleTranscriptionService`), `GeminiTranscriptionService` | Support, Settings, FormattingPipeline | `TranscriptionClient/*`, `Services.swift:17-108` | `AppleSpeechEngineTests`, `FileTranscriberTests` (was `AppleTranscriptionServiceTests`), `SelectedTranscriptionServiceTests`, `InteractionsClientTests`, `TimeoutPolicyTests`, Bench thresholds |
| OatmealCore | The package | n/a | n/a | `OatmealCore/Package.swift` | `scripts/test.sh` green |

### New

| Module | Responsibility | Owner types (proposed) | May import | Borrows | Oracle |
|---|---|---|---|---|---|
| SystemAudioCapture | Them channel: process tap, private aggregate device, CAF, buffers | `SystemAudioCaptureEngine` (final class, conforms to `AudioCapturing` and `AudioBufferSource`), `ProcessTap` (struct of tap and aggregate IDs with `destroy()`), `TapBackend` (protocol, real and test fake), `SystemAudioProbe` (enum) | AudioEngine, Support | Call sequence and rollback `oatmeal_v2:Sources/OatmealApp/SystemAudioTapController.swift:476-606` (branch a), PID translation `:680-701`, backend protocol `:93-128`, gated tests `Tests/OatmealUITests/SystemAudioTapControllerTests.swift:225-336` | `SystemAudioCaptureTests` (fake backend); `SystemAudioCaptureLoopbackTests` with `OATMEAL_HARDWARE_TESTS=1` |
| MeetingSession | Meeting lifecycle idle, armed, recording, finalizing, done or failed; segments; channel health; crash recovery of meeting folders | `MeetingCoordinator` (@MainActor final class), `MeetingStateMachine` (pure enum), `MeetingState`, `MeetingEvent`, `Channel` (`me`, `them`), `MeetingSegment` (struct) | AudioEngine, SystemAudioCapture, Transcription, HistoryStore, Calendar (snapshot type), Settings, Support | Shapes of `TranscriptSegment` `oatmeal_v2:Sources/OatmealCore/OatmealModels.swift:115-139`, `LiveCaptureSourceID` `:822-834` | `MeetingSessionStateMachineTests` (exhaustive), `MeetingSessionTests` (fake captures and engines), `MeetingSessionLoopbackTests` ([PRD 02](../prd/02-meeting-capture.md) Oracle), `MeetingRecoveryTests` |
| Notes | Typed note persistence, enhancement after stop, providers | `Enhancer` (struct), `LLMClient` (protocol), `ChatCompletionsClient` (OpenAI, Gemini, Ollama), `AnthropicClient`, `Provider` (enum), `NoteEnhancementPromptV3` (caseless enum), `EnhancementInput` (struct, no audio field), `EnhancedNoteV3` | HistoryStore, Calendar (snapshot type), Settings, Support, FormattingPipeline (`ValidationGate.stripArtifacts`, [PRD 03](../prd/03-meeting-notes.md) R4) | Section names from `EnhancedNote` `OatmealModels.swift:528-548`; `NoteTemplate` shape `:1430-1446` | `NotesTests` (golden prompts, recorded responses, `ProviderContractTests` on a local fake server); manual `scripts/notes-live-check.sh` ([PRD 03](../prd/03-meeting-notes.md) R16) |
| MeetingDetection | Signals to a pure decision to a prompt | `SignalMonitor` (@MainActor class), `DetectionSignals` (struct), `MeetingDetection.decide(state, snapshot)` (pure; time comes from the snapshot), `DetectionPrompt` (struct) | Calendar, Settings, Support | Ideas from `oatmeal_v2:Sources/OatmealApp/NativeMeetingDetectionService.swift`, `MeetingCandidateResolver.swift` | `MeetingDetectionTraceTests` on recorded traces, `MeetingDetectionDecisionTests`; M4 manual matrix |
| Calendar | EventKit access, event snapshots | `CalendarService` (final class over `EKEventStore`), `CalendarEventSnapshot` (struct) | Support | Field subset of `CalendarEvent` `OatmealModels.swift:39-51` | `CalendarSnapshotTests`; manual grant and deny |
| Search (M6) | FTS5 over dictations, segments, typed notes and enhanced notes | `HistoryStore.search`, `SearchHit`, in `HistoryStore/Search.swift`, because the FTS tables live in its database | HistoryStore, Support | n/a | `SearchTests` fixture |
| Bench (test target) | WER and latency on fixtures | `wordErrorRate(reference:hypothesis:)` (pure), `Fixture` (struct), `BenchRunner` | Transcription, AudioEngine, Support | n/a | `WERTests`; `BenchTests` with `OATMEAL_BENCH=1` |
| DesignSystem (library target) | Tokens, primitives, bundled fonts | Ported from `oatmeal_v2:Sources/OatmealApp/DesignSystem/` per the [PRD 05](../prd/05-design-system-and-screens.md) inventory | SwiftUI, Support | Whole folder | `DesignSystemTests.testBundledFontsRegister`; M5 side-by-side review against v2 |

App glue gains `MeetingController` (@MainActor), the counterpart of `App/Sources/DictationController.swift`. It owns the meeting windows, wires `MeetingCoordinator` to `CurrentMeetingNotes` (Notes), which runs `Enhancer` once each meeting reaches `done`, and turns `DetectionPrompt` into the prompt window. `MeetingSession` never calls `Notes`, so a meeting completes with no provider configured.

## 5. Audio core

### 5.1 Dictation

1. Key down: `DictationCoordinator` takes a prewarmed `AudioCaptureEngine` (`App/Sources/WarmEnginePool.swift:36-45`) and starts engine streams on the same buffers: one finals-only whose text is inserted, and three with partials for the pill. Live finals with `.fastResults` turned the pt-BR fixture's "R$25.000" into "5.000"; `DictationCoordinatorTests.testPortugueseLiveDictationShowsPartialsAndKeepsTheAmount` guards this. Apple's volatile results come once per second of audio, so the second and third pill streams first hear 1/3 s and 2/3 s of silence and their first results interleave. The first stream to show words keeps the pill and the other two are cancelled, because their wordings differ ([bench](../bench/README.md#first-partial-in-the-app)). Parakeet gets one pill stream.
2. The input-node tap delivers hardware-format buffers (`AudioCaptureEngine.swift:273`). The callback meters and hops to the serial write queue (`:372-376`).
3. On the write queue: convert to 16 kHz mono, write the CAF (`:404`), then call `onBuffer` with the converted buffer. The engine sees exactly the audio on disk, in order.
4. Key up: `stop()` drains the tail buffer (`:152`), then the coordinator calls `stream.finish()` and joins the final segments. `FormattingPipeline` applies the dictionary, then insertion runs unchanged.
5. If the stream failed, the coordinator falls back to `FileTranscriber` over the CAF. `DictationStateMachine` needs no new state.

### 5.2 Meeting

1. Click Start: `MeetingCoordinator` creates the folder, then starts Me on the app's one mic `AudioCaptureEngine` with a subscriber that writes `me.caf`, and waits for its first buffer. A dictation during the meeting subscribes to the same engine and keeps its own CAF ([PRD 02](../prd/02-meeting-capture.md) R11).
2. Only then does it create the tap and aggregate (Them, `them.caf`). Opening the mic first lets a Bluetooth headset finish its A2DP to HFP switch before the aggregate exists [S].
3. Each channel's `onBuffer` feeds its own engine stream. Final segments are appended to `segments.jsonl`, then upserted to the `segment` table. Volatile segments go only to the UI.
4. Segment times are meeting-relative: each channel records its host-time offset from meeting start at its first buffer and again after every rebuild, so a rebuild cannot shift Me against Them. Within a run, engines time segments by frame count, not wall clock. Every buffer carries the host time of its first frame. Them anchors at each run's first buffer, never at meeting start or at its `start` call: tap auto-start (section 5.5) holds Them's IO until another process plays, so its first buffer can arrive minutes into the meeting.
5. Stop: both captures stop, both streams finish, status becomes `done`. A channel whose live stream failed is re-transcribed from its CAF during `finalizing`.

### 5.3 Sample formats

- The mic hardware format varies by device. The tap delivers the format in `kAudioTapPropertyFormat`, which is the output mixdown format (sample rate and channel count U; read it, never assume it).
- The core contract is a 16 kHz mono `AVAudioPCMBuffer`. Them hands consumers exactly the buffer it wrote to `them.caf`, which is Int16, and the mic converts to Int16 too (`AudioCaptureEngine.swift:37-39`). Int16 is `AppleSpeechEngine`'s native input, and `TranscriptionStream.feed` accepts any PCM format.
- On disk, CAF stays 16 kHz mono Int16, so `FileLayout.estimatedDuration` (`Support/FileLayout.swift:50-54`, 32,000 B/s) stays true. `CAFWriter` opens the file with Int16 settings and an Int16 processing format (`AudioEngine/CAFWriter.swift:31-38`), so callers hand it Int16 buffers.
- Conversion happens once per channel, on that channel's serial queue, with `AVAudioConverter`. An engine that needs a different format converts inside its stream: `AppleSpeechEngine` converts every fed buffer to `SpeechAnalyzer.bestAvailableAudioFormat`, which is 16 kHz mono Int16 for every locale ([speech spike](spike-apple-speech.md) Q3).
- v2 branch a read the format from the aggregate's input scope (`SystemAudioTapController.swift:622-672`). Use `kAudioTapPropertyFormat` on the tap instead, per the brief.

### 5.4 Threading

- Mic: AVAudioEngine's tap thread runs only metering and one `queue.async` (`AudioCaptureEngine.swift:372-376`). Conversion, CAF write and `onBuffer` run on the write queue.
- Tap: install the IOProc with `AudioDeviceCreateIOProcIDWithBlock` and a dispatch queue, as AudioCap does. The HAL dispatches IO blocks synchronously, so the IO thread waits on the block and real-time rules apply. The block only mixes the tap's channels to mono into a preallocated lock-free ring and returns. Nothing holds the input past the block. A serial queue drains the ring every 50 ms. It converts, writes the CAF, measures the peak and delivers the buffer to subscribers ([PRD 02](../prd/02-meeting-capture.md) R5).
- With a nil queue the block runs on the real-time IO thread, where only copies into preallocated memory are allowed: no allocation, locks, `Date()`, Swift concurrency or file I/O. v2 branch a broke all of these (`SystemAudioTapController.swift:566-575`, `:775`, `:435-448`); do not borrow its IOProc.
- `TranscriptionStream.feed` converts and enqueues into an unbounded `AsyncStream`. It takes a lock and allocates, so it is not real-time safe: call it from the channel's serial queue, never a Core Audio IOProc thread. Memory grows if an engine lags; the CAF is authoritative, so finalizing can always recover from disk.
- State transitions run on the main actor, as in `DictationCoordinator`.

### 5.5 Non-silence watchdog

Two checks per channel, computed on the channel queue:

- **No callbacks.** Mic: no buffer for 2 s (ME), at start or later in the meeting, is `captureNotRunning`, through the existing zero-frame rule (`DictationState.failed(.noAudio)`, `SessionCoordinator/DictationStateMachine.swift:24-25`). Tap: no IO callback for 2 s (ME) while another process reports `kAudioProcessPropertyIsRunningOutput` is `themStatus = failed(tap_not_running)`. The aggregate sets `kAudioAggregateDeviceTapAutoStartKey`, as AudioCap does, and the SDK header says its IO waits for the first tapped audio. With nothing else playing, no callbacks is therefore expected and raises nothing.
- **All-zero buffers.** The tap can fire with buffers of exact zeros [S]; digital silence is also what a muted call produces. Track the peak with `vDSP_maxmgv`. Raise the "Oatmeal can't hear the other side" banner ([PRD 02](../prd/02-meeting-capture.md) R7 has the copy) only when Them has been exact zeros for 30 s (ME) while the capture's own HAL process query reports another process producing output via `kAudioProcessPropertyIsRunningOutput`. Without that second signal, silence is not an error. The 30 s count from when another process was first seen playing. The fault holds until a non-zero sample arrives or the tap is rebuilt, so the banner does not flap.

The definitive permission check is `SystemAudioProbe` (section 5.7), not the watchdog.

### 5.6 Device changes

- Mic: unchanged. Rebuild on `AVAudioEngineConfigurationChange`, keep appending to the same CAF, add a gap marker, trip after 5 rebuilds (`AudioCaptureEngine.swift:65`, `:319-366`).
- Tap: build the aggregate with the built-in output as main sub-device (`kAudioAggregateDeviceMainSubDeviceKey`), falling back to the default output if there is none [S]. v2 branch a set no main sub-device (`SystemAudioTapController.swift:504-516`).
- On a default-output change, or `kAudioDevicePropertyDeviceIsAlive` false on the main sub-device: destroy and rebuild tap and aggregate, add a Them gap marker, and trip after 5 rebuilds (ME, mirrors the mic).
- A listener acts only for the tap build that registered it. The HAL can deliver a notification it queued before the listener was removed: on macOS 26 an IsAlive event arrived during teardown. Acting on it would rebuild again after every rebuild until the breaker tripped. Bursts from one device loss coalesce into one rebuild.
- Bluetooth: the mic-first order in 5.2 avoids the A2DP to HFP switch moving the output mid-setup [S]. Manual matrix: connect and disconnect AirPods mid-meeting.
- Leftover aggregates after a crash: the M2 kill test lists devices with the Oatmeal UID prefix. Add v2's sweep (`SystemAudioTapController.swift:608-618`) only if that test finds one.

### 5.7 System audio permission

- `NSAudioCaptureUsageDescription` must be in Info.plist. Without it every call returns `noErr` and buffers stay silent [S].
- The TCC prompt fires on the first `AudioDeviceStart`, not on tap creation. There is no public API to read or request the grant [S].
- `SystemAudioProbe.run()` builds a tap that includes Oatmeal's own process, plays a 300 ms tone at -40 dBFS (ME), and returns `.granted` if any sample is non-zero, else `.deniedOrMissingKey`. v2's real test used the same self-include trick (`SystemAudioTapControllerTests.swift:255-284`).
- Onboarding runs the probe at its "System audio" step, which is also where the prompt appears. On `.deniedOrMissingKey` it shows the copy in [PRD 05](../prd/05-design-system-and-screens.md) onboarding step 4 (pane name on macOS 26 is U), with Open System Settings and Try again.
- If onboarding skipped the step, the first meeting start runs the probe. On failure the meeting continues Me-only with the [PRD 02](../prd/02-meeting-capture.md) R7 banner, and `themStatus = failed(permission)`.

## 6. Transcription engine interface

### 6.1 Protocol

As shipped in `OatmealCore/Sources/Transcription/TranscriptionEngine.swift`:

```swift
public enum EngineID: String, Codable, Sendable { case appleSpeech, parakeet }

public enum AssetStatus: Sendable {
    case ready
    case needsDownload       // prepare(for:progress:) installs the model
    case unsupportedLocale   // this Mac or this locale cannot run the engine
}

public struct Segment: Equatable, Sendable {
    public let start: TimeInterval   // seconds from stream start, by frame count
    public let end: TimeInterval
    public let text: String          // finals concatenated in order are the transcript
    public let isFinal: Bool
    public let confidence: Double?   // mean per-token confidence, when reported
    public let engineID: EngineID
}

public protocol TranscriptionEngine: Sendable {
    var id: EngineID { get }
    func assetStatus(for locale: Locale) async -> AssetStatus
    /// Reserves the locale and installs its model. Never called by start().
    func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
    /// partials: volatile segments as early as possible, at some cost to finals. False: finals only.
    func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream
}

public protocol TranscriptionStream: AnyObject, Sendable {
    /// A volatile segment replaces the previous volatile one.
    /// A final segment replaces all volatile text up to its end and is never revised.
    var segments: AsyncThrowingStream<Segment, Error> { get }
    /// Any PCM format; the engine converts and copies. Not real-time safe: call from a serial queue.
    func feed(_ buffer: AVAudioPCMBuffer)
    /// Ends input. Returns after the last final, or throws the stream's error.
    func finish() async throws
    /// `segments` and `finish` end with CancellationError.
    func cancel()
}
```

`start` throws `TranscriptionError.speechModelNotInstalled` or `.speechLocaleUnsupported` when `assetStatus` is not `.ready`. The first dictation no longer blocks on a silent download (`AppleTranscriptionService.swift:110-123`); onboarding and Settings call `prepare` with visible progress. `EngineID` gains a case when another engine conforms. `start` takes a locale and no vocabulary, because the only engine ignores vocabulary; Parakeet's CTC boosting adds the parameter when it lands. `Channel` (`me`, `them`) lives in `MeetingSession/Channel.swift`; engines never see it.

### 6.2 Apple SpeechAnalyzer

`AppleSpeechEngine` follows the [speech spike](spike-apple-speech.md):

- `SpeechTranscriber(locale:, reportingOptions: [.volatileResults, .fastResults], attributeOptions: [.transcriptionConfidence])` when `partials` is true. `.fastResults` brings the first partial to about 1.0 s, from 3.9 s (en) and 11.6 s (pt-BR) without it. It also changes finals: on the pt-BR fixture "R$25.000" became "5.000", and one en batch run on a loaded machine gave "Cubernates" for "Kubernetes", which fuzzy repair missed. With `partials` false the options are `[]`, as the existing batch path used, and `FileTranscriberTests.testPortugueseBatchKeepsTheMoneyAmount` guards the amount. The M1 Bench measures `.fastResults` on WER, not only latency. Segment times come from each result's `range`, so word-level `.audioTimeRange` is off.
- `analyzer.start(inputSequence:)` consumes an `AsyncStream<AnalyzerInput>`. `feed` converts with one `AVAudioConverter` per stream (rebuilt if the input format changes, `downmix` on) and yields; `finish` drains the converter, ends the input and calls `finalizeAndFinishThroughEndOfInput()`.
- Input must be 16 kHz mono Int16. Float32 or multi-channel buffers trap inside the framework, uncatchably. A wrong sample rate ends the input with an error that appears only on `results`. A task therefore drains `results` for the stream's whole life; on error it cancels the analyzer, so `finish` throws instead of hanging. `AppleSpeechEngineTests.testResultsErrorSurfacesFromFinish` feeds 48 kHz Int16 to prove it.
- Locales: `SpeechTranscriber.supportedLocales` has 30, including pt_BR, which is not preinstalled and installed in 18.7 s with no prompt. `supportedLocale(equivalentTo:)` also maps locales the transcriber cannot run (it returns ru_RU), so support is membership in `supportedLocales` (found by `testUnsupportedLocaleReportsUnsupported`).
- Readiness is `bestAvailableAudioFormat(compatibleWith:)` returning non-nil. `AssetInventory.status` reported an installed en_US as `supported`, so it is not used.
- Every locale is reserved through `AssetInventory`, including en_US: unreserved use logs that it will become an error. An app may reserve 5. `prepare` reserves and fails visibly; `start` reserves best effort. Install progress is coarse: 0% for 15 s, then 50%, then done.
- No speech-recognition authorization is requested or needed. Inference runs out of process in the `localspeechrecognition` XPC service.
- `contextualStrings` is ignored by `SpeechTranscriber`: output was byte-identical with and without hints. `DictationTranscriber` honours them partly but was slower and less accurate (WER 0.29 with hints against 0.10). Vocabulary therefore stays the dictionary pass (`ReplacementEngine.applyVocabulary`).
- `.lingering` model retention stays; repeat setup drops to about 5 ms.

### 6.3 Parakeet via FluidAudio

`ParakeetEngine` wraps FluidAudio 0.17.7's `SlidingWindowAsrManager` with Parakeet TDT v3, which covers English and Portuguese among 25 European languages [V].

- The transcript comes from the default windows: 2 s left context, 11 s chunk, 2 s right context. The first of them needs 13 s of audio.
- With `partials` true, a second manager on 1 s chunks feeds the volatile segments and stops at release. Alone it scored 4 to 9 WER points worse on the FLEURS fixtures ([bench](../bench/README.md)), so its text never becomes final.
- A stream emits one final segment, at `finish`. That suits dictation. A meeting needs confirmed windows as finals while it runs ([PRD 02](../prd/02-meeting-capture.md) final lag), which is a `ponytail:` in `ParakeetStream`.
- `prepare` downloads the model, about 470 MB and CC BY 4.0, to `~/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3/`. One load is shared by every stream of an engine instance.
- FluidAudio is Apache 2.0 and is in the package, linked without its default `NemoTextProcessing` trait. Vocabulary could map to its CTC boosting [V]; that is not wired.

### 6.4 Batch and cloud

- `FileTranscriber(engine:locale:)` conforms to the existing `TranscriptionServicing` (`Services.swift:18-24`). It starts the stream with `partials: false`, reads a CAF in 1 s chunks, feeds it unpaced and joins the finals. `RecoveryScanner`, `RetryQueue` and meeting finalizing use it unchanged. When the engine throws `speechModelNotInstalled`, it starts `prepare` in the background and rethrows, so the dictation fails visibly while the model installs.
- `GeminiTranscriptionService` stays batch-only and file-based. `DictationCoordinator` takes the batch path when the selected dictation engine is `gemini`. It is not offered for meetings.

### 6.5 Selection and the two-analyzer check

- `EngineSelection` in `SettingsStore` maps (mode, locale) to `EngineID`, where mode is `dictation` or `meeting`. Defaults come from the M1 bake-off results, checked in with the fixtures. Settings shows the choice per mode.
- One locale per meeting at a time: the last meeting's, and an EN | PT switch changes it (owner decision 44). A switch starts each channel's stream over in the new locale, fed its CAF from the start and then the live buffers. Code-switching within one stream is out of scope.
- **Two-analyzer check:** `AppleSpeechEngineTests.testTwoStreamsTranscribeConcurrently` starts two `AppleSpeechEngine` streams in one process and feeds the en and pt-BR fixtures concurrently. It passes if each stream's WER is within the single-stream bound, and skips only when a locale's assets are not installed. The spike ran up to four analyzers at 1.34x the wall time of one, unpaced, so no fallback is planned.

## 7. Data model and storage

### 7.1 Existing schema

`history.sqlite` (`HistoryStore.swift:114-116`) has one table, `dictation`, built by migrations `v1`, `v2-errorMessage`, `v3-provider` (`:120-145`). It holds `id` TEXT PK, `folder`, `startedAt`, `status`, `targetAppName`, `targetAppBundleID`, `durationSeconds`, `rawTranscript`, `cleanedTranscript`, `errorCode`, `pipelineSeconds`, `errorMessage`, `providerID`, `meanConfidence`. WAL with `synchronous = NORMAL` (`:91-95`). `meta.json` per folder is the source of truth; `reindex()` rebuilds rows and prunes orphans (`:207-231`).

### 7.2 Meeting folders

`FileLayout` gains `meetingsRoot` and `makeMeetingFolder(id:now:)`, reusing the naming in `FileLayout.swift:36-44`. Meetings sit under `meetings/`, not `recordings/`, so dictation's `reindex` and `deleteAll` sweeps (`HistoryStore.swift:179-201`) never touch them.

```
Application Support/Oatmeal/meetings/20261022-140500-1a2b3c4d/
  meta.json        MeetingMeta: status, title, locale, origin, channel status, gap markers, calendar snapshot
  me.caf           16 kHz mono Int16, CAFWriter
  them.caf         same
  segments.jsonl   one final MeetingSegment per line, append-only
  notes.md         typed note body, atomic write on edit
  enhanced.json    the enhanced_note row: blocks, plainText, provider metadata
```

### 7.3 Migration sketch

Sketch only; it is compile-checked at M2 by `MeetingMigrationTests`. The FTS5 tables land at M6 (section 7.3, last paragraph).

```swift
migrator.registerMigration("v4-meetings") { db in
    try db.create(table: "meeting") { t in
        t.primaryKey("id", .text)
        t.column("folder", .text).notNull()
        t.column("startedAt", .datetime).notNull().indexed()
        t.column("endedAt", .datetime)
        t.column("status", .text).notNull().indexed()      // MeetingState raw value
        t.column("title", .text).notNull()
        t.column("locale", .text).notNull()
        t.column("origin", .text).notNull()                // manual | calendar | micInUse
        t.column("meStatus", .text).notNull()              // ok | failed reason code
        t.column("themStatus", .text).notNull()
        t.column("keepAudio", .boolean).notNull().defaults(to: false)
        t.column("errorCode", .text)
        t.column("errorMessage", .text)
        t.column("calendarEventID", .text)                 // EKEvent.calendarItemExternalIdentifier
        t.column("calendarTitle", .text)
        t.column("calendarStart", .datetime)
        t.column("calendarEnd", .datetime)
        t.column("calendarAttendees", .jsonText)           // [String]
    }
    try db.create(table: "segment") { t in
        t.autoIncrementedPrimaryKey("id")
        t.belongsTo("meeting", onDelete: .cascade).notNull()
        t.column("channel", .text).notNull()               // me | them
        t.column("startSeconds", .double).notNull()        // meeting-relative
        t.column("endSeconds", .double).notNull()
        t.column("text", .text).notNull()
        t.column("engineID", .text).notNull()
        t.column("confidence", .double)
    }
    try db.create(index: "segment_on_meeting_start", on: "segment", columns: ["meetingId", "startSeconds"])
    try db.create(table: "note") { t in
        t.autoIncrementedPrimaryKey("id")                  // stable rowid for note_ft
        t.belongsTo("meeting", onDelete: .cascade).notNull().unique()
        t.column("body", .text).notNull()                  // markdown
        t.column("updatedAt", .datetime).notNull()
    }
    try db.create(table: "enhanced_note") { t in
        t.autoIncrementedPrimaryKey("id")                  // stable rowid for enhanced_note_ft
        t.belongsTo("meeting", onDelete: .cascade).notNull().unique()
        t.column("promptTemplateVersion", .text).notNull()
        t.column("providerID", .text).notNull()
        t.column("model", .text).notNull()
        t.column("createdAt", .datetime).notNull()
        t.column("inputTokens", .integer)
        t.column("outputTokens", .integer)
        t.column("coveredUntil", .double).notNull()        // meeting-relative seconds of transcript used
        t.column("blocks", .jsonText).notNull()            // PRD 03 block model, user vs AI text
        t.column("plainText", .text).notNull()             // derived from blocks, for search
    }
}
```

Only final segments are stored, so the stored type has no `isFinal` column. `note` and `enhanced_note` hold at most one row per meeting; re-enhancing replaces the enhanced row, as Granola does [V]. [PRD 03](../prd/03-meeting-notes.md) R15 owns the `blocks` schema.

At M6, search adds one external-content FTS5 table per source: `segment_ft`, `note_ft`, `enhanced_note_ft`, `dictation_ft`. Each uses tokenizer `unicode61 remove_diacritics 2` and is kept in sync by GRDB `synchronize(withTable:)` triggers. External content keys on rowid, so no content table is `WITHOUT ROWID`. The new tables have an `INTEGER PRIMARY KEY`, so their rowids are stable. `dictation` has a TEXT key (`HistoryStore.swift:122`), and `VACUUM` may renumber the rowids of such a table (SQLite documentation, ME). Rule: never `VACUUM` without then running `INSERT INTO dictation_ft(dictation_ft) VALUES('rebuild')`.

### 7.4 Retention

- Dictation: unchanged. `RetentionPolicy` purges CAF and FLAC after N days, default 7 (`Settings/SettingsStore.swift:242-243`), never before a transcript exists (`RetentionPolicy.swift:45`).
- Meeting: delete `me.caf` and `them.caf` when the meeting reaches `done`, unless `keepAudio` is true. Settings sets the default for `keepAudio`, which starts false. A `failed` meeting keeps its audio until a retry succeeds or the user deletes it. Text files stay until the user deletes the meeting.

### 7.5 Crash recovery

Meeting recovery, in `MeetingSession`, runs after `RecoveryScanner` at launch (`HistoryStore/RecoveryScanner.swift:33` pattern):

1. Reindex meeting folders from `meta.json` and `segments.jsonl`.
2. For each meeting left in `armed`, `recording` or `finalizing`: the finals are already in `segments.jsonl` and both CAFs are playable without header repair (`CAFWriter.swift:20-22`).
3. The most recent interrupted meeting is re-transcribed by `FileTranscriber` from each channel's last final `end` to the end of its CAF. Older ones become `failed(interrupted)` with Retry. This is the same policy as `RecoveryScanner.swift:71-108`.
4. Typed notes survive because `notes.md` is written on every edit.

## 8. Permissions, signing, distribution

| Permission | Needed for | Prompt fires | Key or entitlement |
|---|---|---|---|
| Microphone | Me channel, dictation | Onboarding button, `AVCaptureDevice.requestAccess` (`App/Sources/Windows/OnboardingWindow.swift:632`). The warm pool never touches the mic first (`WarmEnginePool.swift:51`). | `NSMicrophoneUsageDescription` (`project.yml:81`); `com.apple.security.device.audio-input` (`App/Oatmeal.entitlements:7-8`) |
| Accessibility | Active event tap, AX insertion, synthetic paste | Onboarding, `AXIsProcessTrustedWithOptions` (`OnboardingWindow.swift:751-774`) | None |
| Input Monitoring | Not needed. The tap is an active `.defaultTap` (`HotkeyEngine/EventTapEngine.swift:148-151`), which Accessibility covers; only listen-only taps need it (ME) | n/a | n/a |
| System audio capture | Them channel | First `AudioDeviceStart`, driven by `SystemAudioProbe` in onboarding | `NSAudioCaptureUsageDescription`; hardened-runtime entitlement U, verify at the first Developer ID build |
| Calendar | Meeting titles, detection | Onboarding optional step or the Settings toggle, `EKEventStore.requestFullAccessToEvents()` | `NSCalendarsFullAccessUsageDescription`; `com.apple.security.personal-information.calendars` under hardened runtime |
| Speech | On-device engine | None. The spike saw no speech-recognition prompt and no TCC entry from `SpeechTranscriber` ([spike](spike-apple-speech.md) Q2) | None; the app uses `SpeechTranscriber` without a usage key (`App/Info.plist` has none) |

- **Info.plist keys go in `project.yml` under `targets.Oatmeal.info.properties`** (`project.yml:70-86`). xcodegen writes them into `App/Info.plist`. Never add `INFOPLIST_KEY_NSAudioCaptureUsageDescription` as a build setting: that key is not in Xcode's list and the build setting drops it [S], which silently denies capture.
- **Signing now:** the owner's Apple Development identity, automatic, for Debug too. TCC grants key off the signature, so an ad-hoc rebuild can drop Accessibility and audio grants.
- **Signing later:** Developer ID, hardened runtime on (off for local builds in `project.yml`), notarize, staple. That is a release task, not a milestone gate.
- **Not the App Store:** consuming event taps and AX insertion are incompatible with App Sandbox (`App/Oatmeal.entitlements:5-6`; Apple DTS thread in the brief).
- **Cloud audio:** Cloud transcription is an explicit opt-in engine for dictation only. Settings labels it as sending audio, and it is off by default. Meeting audio never leaves the machine.

## 9. Failure rules

| Layer | Failure | User sees | Kept |
|---|---|---|---|
| Hotkey | Tap creation fails (`EventTapEngine.State.permissionDenied`) | Status item warning, link to onboarding | n/a |
| Mic | Zero frames, engine died, write failure | Pill error (`DictationFailure.noAudio`, `.audio`, `.storage`); meeting banner "Microphone stopped", Me marked failed | CAF up to the failure |
| Tap | Not running, permission, rebuild breaker | Banner "Oatmeal can't hear the other side" with the fix; meeting continues Me-only | `them.caf` up to the failure |
| Engine | Assets missing | Dictation fails with "Downloading the on-device speech model"; the install starts; cloud never substitutes | The recording, in History |
| Engine | Locale unsupported on this Mac | Dictation fails with that reason; cloud never substitutes | The recording, in History |
| Engine | Stream error mid-session | Live transcript shows "Live transcript paused"; finalizing re-runs from CAF; if that fails, meeting `failed` with Retry | All audio |
| Engine | Empty text on non-silent audio | Error, never an empty note (`TranscriptionError.emptyTranscript`) | Audio |
| Insertion | Focus changed, secure field, ladder exhausted | Chip, History-only, or "Copied" (`InsertionOutcome`, `Services.swift:128-134`) | Text in History |
| Storage | DB write fails | Error toast; folder files still written | Folder |
| Notes | Provider error, timeout, invalid output | Enhanced pane shows the error and Retry; no stub sections | Transcript, typed note |
| Calendar | Denied or no event | Meeting titled by its start time; no invented attendees | n/a |
| Detection | Signal unavailable | No prompt; never auto-start | n/a |
| Search | Query fails | Error state, not "No results" | n/a |

## 10. Testing strategy

- **Pure functions get unit tests:** `MeetingStateMachine` (exhaustive, as `DictationStateMachineTests`), `MeetingDetection.decide` on recorded traces, `wordErrorRate`, segment merging, prompt template rendering, `EngineSelection` defaults.
- **Bench:** fixtures live in `OatmealCore/Tests/Fixtures/dictation/{en-US,pt-BR}/` as FLAC plus reference text ([PRD 01](../prd/01-dictation.md) section 6), with per-fixture WER thresholds in one checked-in JSON. `BenchTests` runs each enabled engine through `FileTranscriber` and a real-time feed. It records WER and release-to-final latency and fails on any threshold breach. It is gated by `OATMEAL_BENCH=1` because models are large; M1's oracle is a run with it set.
- **Real hardware:** `SystemAudioCaptureLoopbackTests` is gated by `OATMEAL_HARDWARE_TESTS=1`, the gate for every hardware test. v2 branch a used `OATMEAL_TAP_REAL_RECORDING` (`SystemAudioTapControllerTests.swift:228-336`). It plays the en fixture through speakers, then asserts non-zero Them buffers and that the transcript contains the fixture's expected words. It also covers the self-exclusion check and the probe.
- **Recovery:** `MeetingRecoveryTests` builds a folder mid-`recording` with partial `segments.jsonl` and CAFs and asserts the recovered result. The manual step is `kill -9` during a meeting, relaunch, compare.
- **Manual matrix** in `docs/testing/manual-matrix.md` (planned, not written yet): dictation app matrix, meetings in Zoom, Meet in Chrome, Slack huddle and FaceTime, AirPods connect and disconnect mid-meeting, permission denied paths.
- **Gate:** `scripts/test.sh` runs the default suite. Nothing is called done until the relevant oracle ran and its output was read. A skipped gated test counts as not run.

## 11. Migration (M0)

Done. License notices live in [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md) and in the source headers.

## 12. Open questions

1. **Bundle id.** Default: `com.arturlimaaa.oatmeal`, matching the GitHub owner. It fixes TCC identity, Keychain service and log subsystem, so decide before M0.
2. **Keep the cloud dictation engine, which sends audio?** It conflicts with brief decision 4 (decision 11). Default: keep it, off by default and outside the bake-off. After M1, delete the Gemini transcription path (`GeminiTranscriptionService`, `FLACEncoder`) if on-device engines meet [PRD 01](../prd/01-dictation.md) section 5 targets in both locales. `GeminiClient` stays until cleanup moves to `Notes` at M3.
3. **Dictation during a meeting.** Default: allow it. One mic `AudioCaptureEngine` fans buffers out to the Me writer and to dictation (section 5.2), because a second engine on the device would run a second rebuild loop on every device change (`AudioCaptureEngine.swift:319-366`). The spoken words also appear in the Me transcript, which is true to what the other side heard.
4. **`al/f5-hotkey` timing.** Decision 18 settles the outcome. Default: rebase after M0 and land it with M1's streaming work.
5. **Speaker bleed.** On laptop speakers, Them audio reaches the mic and appears in Me. No sourced fix exists [U]. Default: measure the echo rate at M2 ([PRD 02](../prd/02-meeting-capture.md) Risks), document it, show a "headphones recommended" hint when the output is built-in speakers, and do not de-duplicate in M2.
6. **Enforce module boundaries.** Default: stay one target and review imports by hand. Split into SwiftPM targets only when a cycle causes a bug or the build gets slow.
7. **Meeting audio default.** Default: `keepAudio` false, with a Settings toggle, matching Granola [V]. The owner may prefer keeping audio until the enhanced note is accepted.
