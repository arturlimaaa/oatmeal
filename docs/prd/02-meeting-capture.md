# PRD 02: Meeting capture with live transcript (M2)

> Written on 2026-10-22, before this work. The problem section describes the code on that date, not the app today. File paths and line numbers have moved since.

Owner: Artur. Date: 2026-10-22. Milestone: M2. Modules: `SystemAudioCapture`, `MeetingSession`, `AudioEngine`, `Transcription`, `HistoryStore`.

## Problem

Oatmeal has never recorded the other side of a call and proven it.

- v2 captured through ScreenCaptureKit. One `SCStream` mixed system audio and the mic into one file (`oatmeal_v2:Sources/OatmealApp/MeetingCaptureEngine.swift:998-1011`), so Me and Them could not be separated. Transcription ran a `whisper-cli` subprocess (`oatmeal_v2:Sources/OatmealEdge/WhisperCPPTranscriptionBackend.swift:148-152`). On failure it fell back to a placeholder transcript (`oatmeal_v2:Sources/OatmealEdge/TranscriptionPipeline.swift:161,179`). None of it was verified on real audio.
- The process-tap attempt stopped at commit `d336386` on `audio-migration/a-system-audio-tap-controller`, titled "WIP: streamFormat input-scope fix + test fix (unverified)". Its message says "Real-recording verification still pending". Its real-recording test included the test process by passing PID 1, so own-PID exclusion was never exercised. Its device-change test is an `XCTSkip`.
- Branch `audio-migration/b-capture-audio-pipeline` never consumed system audio. `attachSystemAudioBuffers` discards the stream (`oatmeal_v2:Sources/OatmealApp/CaptureAudioPipeline.swift:282-286`). The master file is AAC `.m4a` (same file, lines 153-167), which a crash leaves unrecoverable (`OatmealCore/Sources/AudioEngine/CAFWriter.swift:20-23`).
- v2's tap differs from the working reference, AudioCap (https://github.com/insidegui/AudioCap, commit `6f609e8`, `AudioCap/ProcessTap/ProcessTap.swift`), in four ways:
  - v2 creates the aggregate with no sub-device (`SystemAudioTapController.swift:504-516`). AudioCap sets an output device as main sub-device and sub-device list (`ProcessTap.swift:113-131`).
  - v2 reads the format from the aggregate input scope and needed a fallback (`SystemAudioTapController.swift:622-672`). AudioCap reads `kAudioTapPropertyFormat` from the tap (`ProcessTap.swift:133`).
  - v2 installs the IO block with a nil queue and allocates an `AVAudioPCMBuffer` per callback on the real-time thread (`SystemAudioTapController.swift:562-575`). AudioCap passes a dispatch queue and wraps the buffer with `bufferListNoCopy` (`ProcessTap.swift:154,230`).
  - v2 disables tap drift compensation. AudioCap enables it.

## Goals

- A user starts a meeting by hand and sees a live transcript with Me and Them channels.
- Every final segment is in the meeting folder's `segments.jsonl` and the SQLite index before the meeting ends.
- A crash, quit, or kill loses no audio that reached disk.
- Silent capture failure is impossible: zero audio becomes a visible error, never an empty transcript.

## Non-goals

- Diarization beyond Me and Them.
- Per-app audio isolation. Them is every process except Oatmeal, including music players.
- Recording video.
- Cloud transcription of meetings.
- Automatic start. Detection and its prompt are [PRD 04](04-meeting-detection.md) (M4).
- Restyled transcript UI. M2 ships a plain window; M5 replaces it with the note workspace's transcript column ([PRD 05, Main window](05-design-system-and-screens.md#main-window)).

## Decisions for the review pass

- The hardware test gate is the environment variable `OATMEAL_HARDWARE_TESTS=1`. v2 used `OATMEAL_TAP_REAL_RECORDING`.
- `AudioEngine` gains one buffer-subscriber API so dictation and `MeetingSession` share one mic engine (R11).

## Session state machine

```mermaid
stateDiagram-v2
    [*] --> idle
    idle --> armed: Start
    armed --> recording: Me channel opened
    armed --> failed: mic open failed
    recording --> finalizing: Stop / call ended / 15 min silence / sleep / quit
    finalizing --> done: all segments final
    finalizing --> failed: engine error (audio kept)
    failed --> finalizing: Retry
```

## Requirements

Each criterion names a test in `OatmealCoreTests` or a step in the manual matrix (Oracle section).

- **R1. Manual start and stop.** The menu bar item shows "Start meeting" when idle and "Stop meeting" while recording. The floating session controller shows elapsed time and Stop. Pass: manual step M-1 starts and stops a meeting from each surface.
- **R2. Me channel.** Me comes from the existing `AudioEngine` on the system default input, without device pinning (`OatmealCore/Sources/AudioEngine/AudioCaptureEngine.swift:25-29`). Pass: `MeetingSessionLoopbackTests.testMeChannelRecordsMic` asserts non-zero frames in `me.caf`.
- **R3. Them channel.** `SystemAudioCapture` creates a `CATapDescription(stereoGlobalTapButExcludeProcesses:)` holding only Oatmeal's own process object. The tap sits in a private aggregate device whose main sub-device is the built-in output. Teardown stops and destroys the IO proc, the aggregate, and the tap, in that order. Pass: `SystemAudioCaptureLoopbackTests.testCapturesOtherProcessAudio` and `testExcludesOwnProcess`.
- **R4. Stale device sweep.** Aggregate UIDs carry a fixed Oatmeal prefix. Manual step M-5 lists audio devices after relaunch. Only if an aggregate with that prefix survives, launch destroys it by porting `oatmeal_v2:Sources/OatmealApp/SystemAudioTapController.swift:164-168,608-618` ([architecture doc section 5.6](../design/oatmeal-architecture.md#56-device-changes)). Pass: M-5 finds no leftover aggregate, or `SystemAudioCaptureTests.testLaunchSweepsPrefixedAggregates` passes against a fake backend.
- **R5. Real-time safety.** The IO block runs on a dispatch queue passed to `AudioDeviceCreateIOProcIDWithBlock`. It wraps input with `bufferListNoCopy` and copies into a preallocated ring. Conversion and file writes happen off that queue. Pass: code review checklist item, plus no dropped-buffer log lines in loopback test runs.
- **R6. Info.plist key.** `NSAudioCaptureUsageDescription` is written in the Info.plist file. The `INFOPLIST_KEY_*` build setting drops it (brief, research facts). Pass: this command prints a non-empty string.

  ```
  plutil -extract NSAudioCaptureUsageDescription raw Oatmeal.app/Contents/Info.plist
  ```

- **R7. Permission flow and watchdog.** The TCC prompt fires on `AudioDeviceStart`, not on tap creation. There is no public API to pre-check it; AudioCap only does so through private TCC SPI behind a build flag (`AudioCap/ProcessTap/AudioRecordingPermission.swift`), and Oatmeal does not use it. Denial is silent: every call returns `noErr` and buffers are zero [S, https://dev.to/nickdelv/2000-buffers-of-nothing-3i8]. The watchdog runs for the whole meeting ([architecture doc section 5.5](../design/oatmeal-architecture.md#55-non-silence-watchdog)). It raises the error when either holds:
  - no IO callback arrived for 2 s (ME) while at least one non-Oatmeal process reports `kAudioProcessPropertyIsRunningOutput`, or
  - every Them sample for 30 s (ME) is exactly 0.0 while at least one non-Oatmeal process reports `kAudioProcessPropertyIsRunningOutput`.

  With no other process producing output, digital silence is expected and raises nothing. So is the absence of IO callbacks: the aggregate uses tap auto-start, as AudioCap does, and runs no IO until a tapped process plays. On macOS 26 the tap delivered no callbacks in 3 s of silence, then callbacks from the first `afplay` onward, including zeros after it stopped. The error is a banner in the session controller ([PRD 05, Floating session controller](05-design-system-and-screens.md#floating-session-controller)), and in the note workspace ([PRD 05, Main window](05-design-system-and-screens.md#main-window)) while the controller is not on screen. The copy is:

  > **Oatmeal can't hear the other side.** Your microphone is still recording. Allow Oatmeal under System Settings > Privacy & Security > Screen & System Audio Recording, then click Retry.

  It has two buttons. "Open System Settings" opens `x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture` (anchor unverified; fallback `?Privacy_ScreenCapture`). "Retry" rebuilds the tap and aggregate. Me keeps recording throughout. Pass: `MeetingSessionTests.testWatchdogRaisesOnZeroSamplesWhileOtherProcessOutputs` and `testWatchdogSilentWhenNothingPlays` with a fake tap. Manual step M-2 denies the permission, sees the banner, and checks that the button lands on the right pane.
- **R8. Format conversion.** Read the tap format from `kAudioTapPropertyFormat`. Convert each channel with `AVAudioConverter` to the format the selected engine requests from `Transcription`. Write each channel's CAF at 16 kHz mono Int16, the format `AudioEngine` already writes (`AudioCaptureEngine.swift:37-39`). Pass: `SystemAudioCaptureTests.testConvertsTapFormatToEngineFormat` feeds 48 kHz stereo Float32 and 44.1 kHz buffers and asserts output rate, channel count, and duration within one buffer.
- **R9. Two engines, merged by time.** Each channel feeds its own engine instance. Segment times come from host-time anchors taken at every channel (re)start, so a mic rebuild cannot shift Me against Them. The merged view orders by start time, with Me first on ties. Pass: `MeetingSessionLoopbackTests.testInterleavedFixtureOrdersSegments` plays a fixture with alternating speakers on the two channels and asserts the expected order.
- **R10. Live transcript.** It is the note workspace's transcript column in the main window ([PRD 05, Main window](05-design-system-and-screens.md#main-window)), opened from the session controller. Volatile text renders in secondary color and italic. Final text renders in primary color. Volatile text is replaced in place, never appended. Pass: manual step M-3, plus a snapshot test of the row view in both states.
- **R11. Dictation during a meeting is allowed.** One `AudioEngine` instance owns the mic. Converted buffers go to the meeting's Me writer and, while the hotkey is held, to dictation through a subscriber. Dictation still writes its own CAF, preserving its crash-safe path. Dictated speech also appears in the Me transcript, because it was spoken aloud in the room. A second engine on the same device is rejected because it would run two rebuild loops on every device change (`AudioCaptureEngine.swift:319-368`). Pass: `AudioEngineFanOutTests.testTwoSubscribersReceiveIdenticalFrames`, plus manual step M-4: dictate into TextEdit mid-meeting and see the text inserted and the meeting still recording.
- **R12. Segment storage.** When a segment turns final, it is appended to `meetings/<id>/segments.jsonl`, the source of truth, and then upserted into the `segment` table of the existing GRDB database (`OatmealCore/Sources/HistoryStore/HistoryStore.swift:71`), a rebuildable index ([architecture doc section 7.2](../design/oatmeal-architecture.md#72-meeting-folders)). The stored fields are meeting id, channel, start, end, text and engine id. Only finals are stored, so `isFinal` is not a column. Volatile text is never persisted. Search indexes the `segment` rows, not the file ([PRD 06](06-search.md) R1). Pass: `MeetingStoreTests.testFinalSegmentPersistsBeforeNextFinal` asserts both the line and the row.
- **R13. Audio retention.** Audio lives in `meetings/<id>/me.caf` and `them.caf`. Both files are kept until the meeting reaches `done`, then deleted unless "Keep meeting audio" is on (default off). A `failed` meeting keeps its audio for Retry, as `OatmealCore/Sources/HistoryStore/RetentionPolicy.swift:17-19` already does for dictation. Pass: `MeetingRetentionTests.testAudioDeletedOnDone`, `testAudioKeptOnFailed`, `testAudioKeptWhenSettingOn`.
- **R14. Crash and quit recovery.** On launch, meeting folders are reindexed from `meta.json` and `segments.jsonl`. The most recent meeting left in `armed`, `recording`, or `finalizing` moves to `finalizing`. The engine transcribes each CAF from the end of that channel's last stored final segment. The meeting then reaches `done`, or `failed` with audio kept. Older interrupted meetings become `failed(interrupted)` with Retry ([architecture doc section 7.5](../design/oatmeal-architecture.md#75-crash-recovery)). Quit runs the normal stop path before the app exits. Pass: `MeetingRecoveryTests.testTruncatedCAFRecoversExpectedWords` and manual step M-5 (`kill -9` mid-meeting).
- **R15. Stop conditions.** Recording stops on any of the following:
  - manual Stop;
  - the linked call ended ([PRD 04](04-meeting-detection.md), M4);
  - 15 minutes without non-silent audio on either channel [V, Granola docs, see brief];
  - `NSWorkspace.willSleepNotification`;
  - app quit.

  Non-silent means above the `AudioEngine` silence threshold (`OatmealCore/Sources/SessionCoordinator/DictationCoordinator.swift:52`), measured relative to `NoiseFloorEstimator` once it reports a floor. Each stop records its reason on the meeting. Pass: `MeetingSessionStateMachineTests` covers every reason with an injected clock.
- **R16. Device changes.** Me keeps the v3 policy: rebuild on the new default input, add a gap marker, and trip a circuit breaker after 5 rebuilds (`AudioCaptureEngine.swift:64-65,319-368`). Them listens for `kAudioDevicePropertyDeviceIsAlive` on the aggregate and its main sub-device. On loss it rebuilds the tap and aggregate within 2 s (proposal, ME) and adds a gap marker. Hosting on the built-in output keeps a default-output switch from tearing down the aggregate (brief, [S]). The mic engine is opened before the aggregate is created, so a Bluetooth A2DP to HFP switch happens before Them exists. If the Mac has no built-in output, the default output is used and the rebuild path covers switches. Pass: manual steps M-6 and M-7.
- **R17. No placeholders.** No code path writes a segment the engine did not produce. A failed engine marks the meeting `failed`, shows the error, and keeps the audio. Pass: `MeetingSessionTests.testEngineFailureYieldsFailedWithAudioAndNoSegments`.
- **R18. Meeting language.** A meeting starts in the language of the last meeting the user started, and with no previous meeting in the primary dictation language ([PRD 01](01-dictation.md) R6). The Mac's preferred languages, the calendar and language detection never choose it (owner decision 44). The meeting prompt and the floating session controller show an EN | PT switch with the current choice, and the switch never starts a meeting. The prompt's choice counts only when its Start is clicked. A switch while recording transcribes each channel's audio so far again in the new language, replacing its lines, then continues live in it; typed notes and audio are untouched, and the new language becomes the last meeting's. A missing speech model installs through dictation's installer with progress ([PRD 01](01-dictation.md) R13) while audio records, and the audio is transcribed once it lands. The language is stored in `meta.json`, so Retry and launch recovery use it. Pass: `MeetingLanguageTests` and manual step M-9.

## Measurable targets (proposals, ME; first M2 run sets the baseline)

| Metric | Target | Measured by |
|---|---|---|
| Start click to first volatile Them text, fixture already playing | at most 3 s | loopback test timestamps |
| Final segment lag behind audio, p95 | at most 4 s | loopback test: segment arrival minus fixture word end |
| Volatile text lag, p95 | at most 1.5 s | same |
| Oatmeal CPU, 30 min fixture meeting, M-series laptop | at most 30% of one core average | `top -l` sampling during M-8 |
| Oatmeal resident memory growth over 60 min | at most 50 MB | `footprint` at minute 5 and 60 |

SpeechAnalyzer does its work in the `localspeechrecognition` system XPC service, one instance per client process; two concurrent 61 s transcriptions cost the client 0.25 s CPU and 35 MB peak memory ([speech spike](../design/spike-apple-speech.md)). M-8 therefore also records total system CPU.

Disk use: 16 kHz mono Int16 is 32 KB/s per channel, about 115 MB per hour per channel (arithmetic, ME).

## Oracle

Automated, in `OatmealCoreTests`:

1. **`SystemAudioCaptureLoopbackTests`**, gated on `OATMEAL_HARDWARE_TESTS=1`. It starts `SystemAudioCapture`, then plays an English fixture and a pt-BR fixture through the default output with `/usr/bin/afplay`. Using `afplay` puts playback in a separate PID, so own-PID exclusion stays real. It asserts:
   - non-zero samples within 2 s;
   - the transcript contains the fixture's expected words within the M1 WER threshold for that fixture.

   `testExcludesOwnProcess` plays a tone from the test process and asserts that the tap reads exact zero. The host app running `xctest` needs the audio-capture grant once.
2. **`MeetingSessionStateMachineTests`** is pure and needs no hardware. It covers every transition in the diagram, every stop reason, Retry from `failed`, and the rule that `done` is never reached with a non-final segment.
3. **`MeetingRecoveryTests`** copies fixture CAFs truncated at an arbitrary byte offset, which is what `kill -9` leaves behind for growing CAF (`CAFWriter.swift:20-23`). It builds a meeting folder whose `meta.json` says `recording`, with a partial `segments.jsonl`, runs recovery, and asserts `done`, the expected words, no duplicated segments, and audio deleted.

Manual matrix (run before M2 is called done, results recorded in the PR):

| Step | Action | Pass |
|---|---|---|
| M-1 | Start and stop from the menu bar and from the session controller | both work, meeting reaches `done` |
| M-2 | Fresh TCC state (`tccutil reset All <bundle id>`), deny audio capture | banner text exact; button opens the right pane; Retry after granting restores Them |
| M-3 | Speak and play audio | volatile and final render differently; volatile replaced in place |
| M-4 | Dictate into TextEdit mid-meeting | text inserted; meeting still recording |
| M-5 | `kill -9` the app mid-meeting, relaunch | meeting finalizes from disk; no Oatmeal aggregate device remains |
| M-6 | Connect AirPods mid-meeting, then join a call so they switch A2DP to HFP | both channels continue; gap markers logged |
| M-7 | Unplug an external USB mic mid-meeting | Me continues on new default |
| M-8 | 30 min Zoom call | targets table filled in |
| M-9 | Start a meeting in EN while `say -v Luciana` speaks Portuguese, then switch to PT | the transcript holds Portuguese lines from the first sentence on |

Call apps and routes to cover: Zoom, Google Meet in Chrome, FaceTime, and Slack huddle. Each runs once on built-in speakers and once on AirPods, plus Zoom with an external USB mic. Each run passes when both channels contain the expected side's words.

## Risks

- **Echo on speakers.** Them bleeds into the Me mic. Voice processing cancels only audio from the same engine (WWDC19 510) [U for far-end bleed]. There is no sourced fix. M2 measures the echo rate: play a fixture on built-in speakers in a quiet room with nobody speaking, and count the fraction of Them words that also appear in Me segments within plus or minus 2 s. The result goes in the PR. Later option, not M2: hide Me segments whose text duplicates a Them segment within that window.
- **Two concurrent SpeechAnalyzer instances.** Resolved: the [speech spike](../design/spike-apple-speech.md) (Q4) ran two, three and four analyzers in one process, mixed and same locales, with no errors and the same words as single runs. `AppleSpeechEngineTests.testTwoStreamsTranscribeConcurrently` runs two `AppleSpeechEngine` streams on the en and pt-BR fixtures at once ([architecture doc section 6.5](../design/oatmeal-architecture.md#65-selection-and-the-two-analyzer-check)). A mixed stream is never used, because it loses Me and Them.
- **Sample-rate mismatches.** The tap format, the built-in output's nominal rate, and the mic rate can all differ, and rates can change mid-session. Handling is unverified. Mitigations: tap drift compensation on, as in AudioCap; per-channel converters rebuilt on any format change; and the R8 test.
- **Continuity and daemon audio.** iPhone Continuity calls and FaceTime may play through system daemons. A global tap that excludes only Oatmeal should include them, but this is unverified. ScreenCaptureKit is reported to miss them [S]. The FaceTime row of the manual matrix plus one Continuity call settles it.
- **Permission state is invisible.** Without SPI, Oatmeal cannot tell denied from not-yet-asked before the first start. `SystemAudioProbe` is the definitive check at onboarding and at the first meeting start ([architecture doc section 5.7](../design/oatmeal-architecture.md#57-system-audio-permission)). The R7 watchdog catches a later loss.

## Open questions (recommended default in bold)

1. Keep meeting audio after `done`? **Off by default**, with a Settings toggle. Granola never saves audio [V].
2. Use AudioCap's private TCC SPI to pre-check permission? **No.** It is private API with unverified behaviour on macOS 26.
3. Maximum meeting length? **No cap.** Disk use is about 230 MB per hour for both channels (ME), and the 15-minute silence stop bounds runaway sessions.
4. Show volatile text at all, or finals only? **Show it**, styled as in R10. The transcript otherwise looks stalled.
5. Mic selection for meetings? **System default**, following the v3 rule that pinning kills the tap (`OatmealCore/Sources/AudioEngine/AudioInputDevices.swift:25-31`).
