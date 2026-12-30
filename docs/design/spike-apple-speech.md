<!-- Copyright 2026 Artur Lima. SPDX-License-Identifier: Apache-2.0 -->
# Spike: Apple on-device speech (SpeechAnalyzer) on macOS 26

Run 2026-10-22 on macOS 26.6.2, Xcode 26.1.1, Swift 6.2.1, Apple Silicon (8 cores, 16 GB). Unsandboxed command-line client. Fixtures are synthetic `say` voices (Samantha, Fred for en_US; Luciana for pt_BR), so error rates are sanity checks, not benchmarks. Source (`spike.swift`, `phonemes.swift`), raw outputs and fixtures are the spike's source, not committed. The test fixtures in `OatmealCore/Tests/Fixtures/say/` use the same texts and voices: the en_US clip is byte-identical to the spike's, and the pt_BR clip is a fresh render, 17.3 s instead of 16.7 s.

## Verdicts
- pt-BR on-device: yes. `SpeechTranscriber` (30 locales) and `DictationTranscriber` (54) both support `pt_BR`. Not preinstalled. `AssetInventory` downloaded it in 18.7 s with no prompt and no TCC activity. Creating the install request reserved the locale.
- Two concurrent analyzers: yes. Two, three and four analyzers in one process, mixed and same locales, ran in parallel with no errors or stalls and the same words as single runs. Unpaced, three analyzers cost 1.34x the wall time of one. Limit: an app may reserve at most 5 locales (`maximumReservedLocales`).
- Contextual strings: honoured by `DictationTranscriber` only. `SpeechTranscriber` output was byte-identical with and without hints. `DictationTranscriber` went from 0/3 to 1/3 correct "Oatmealify", WER 0.48 to 0.29. Custom language model (`customizedLanguage`) exists only on `DictationTranscriber`; inconclusive because the sandboxed `localspeechrecognition` daemon was denied read access to model files in `/private/tmp`. Retest from the app container.
- `DictationTranscriber` was slower and less accurate on the vocabulary clip: RTF 0.07 to 0.12, WER 0.48 (0.29 with hints), against `SpeechTranscriber` RTF 0.02 to 0.04, WER 0.10.
- Streaming first-result latency: about 1.0 s with `reportingOptions: [.volatileResults, .fastResults]`; 3.9 s (en) and 11.6 s (pt-BR) with `.volatileResults` alone, then bursts every 3.8 to 5 s. Final result 50 to 120 ms after the last buffer (en), 125 to 475 ms (pt-BR). Finals are driven by pauses: a pt-BR clip without a long pause produced its only final at end of input.
- Input format: convert in the app to 16 kHz mono Int16 with `AVAudioConverter`. `bestAvailableAudioFormat(compatibleWith:)` returns that even for 48 kHz stereo input; the framework does not convert.
- No speech-recognition authorization needed. `SFSpeechRecognizer.authorizationStatus()` stayed `notDetermined` and every run worked. Microphone permission for live capture is separate and untested.

## Architecture findings
- Reserve every locale, including en_US. Unreserved use logs "Cannot use modules with unallocated locales ... This will be an error in a future release!" even when installed system-wide; `AssetInventory.status` reported en_US as `supported`, not `installed`. Reserve via `AssetInventory.reserve(locale:)` or `assetInstallationRequest(supporting:)`; max 5.
- Readiness check: before installation, `bestAvailableAudioFormat` returns nil and `availableCompatibleAudioFormats` is empty for the locale.
- Install progress is coarse: 0% for 15 s, then 50%, then done. pt_PT installed for `SpeechTranscriber` alongside pt_BR.
- Inference is out of process: sandboxed `localspeechrecognition` XPC service, one instance per client PID. Client cost for two concurrent 61 s transcriptions: 0.25 s CPU, 35 MB peak RSS. Neural Engine use unverified (daemon logs mention "ane model initialization").
- Format errors arrive late and in two forms. Wrong sample format or channel count traps inside the framework (uncatchable). Wrong sample rate ends the input with an error that appears only on the `results` sequence while the feeder keeps yielding. Convert before feeding and watch the results task.
- Stable bundle identifier required: a CLI logs "Application does not have a bundle identifier; using unstable "spike" as client identifier"; reservations are keyed to that id.
- Model retention: `.lingering` and `.processLifetime` cut repeat setup to about 5 ms. Retention does not cross processes.

## Evidence
### Q1 locales and installation
```
SpeechTranscriber.supportedLocales (30) = de_AT de_CH de_DE en_AU en_CA en_GB en_IE en_IN en_NZ en_SG en_US en_ZA es_CL es_ES es_MX es_US fr_BE fr_CA fr_CH fr_FR it_CH it_IT ja_JP ko_KR pt_BR pt_PT yue_CN zh_CN zh_HK zh_TW
SpeechTranscriber.installedLocales = en_AU en_CA en_GB en_IE en_IN en_NZ en_SG en_US en_ZA fr_BE fr_CA fr_CH fr_FR
DictationTranscriber.supportedLocales (54) = ar_SA ca_ES ... pt_BR pt_PT ... zh_TW
DictationTranscriber.installedLocales = en_US fr_FR
pt_BR / pt-BR: supportedLocale(equivalentTo:) = pt_BR, status = supported (both transcribers)
AssetInventory.reservedLocales = (none) (max 5)
```
```swift
let modules: [any SpeechModule] = [SpeechTranscriber(locale: l, preset: .transcription), DictationTranscriber(locale: l, preset: .longDictation)]
guard let req = try await AssetInventory.assetInstallationRequest(supporting: modules) else { return }  // nil = already installed
try await req.downloadAndInstall()
```
```
[     2ms] status before = supported
[   124ms] request created; progress total=0; reservedLocales = pt_BR
[ 17333ms] progress 50.0% status=supported
[ 18811ms] downloadAndInstall finished in 18686ms; status after = installed
```
Install process had zero TCC log entries. SDK names checked against `Speech.swiftmodule/arm64e-apple-macos.swiftinterface`.

### Q2 authorization
All 24 `kTCCServiceSpeechRecognition` entries from the spike were `preflight=yes`, `authValue=1` (not determined), matching explicit `authorizationStatus()` calls. Runs that never called it produced zero TCC entries. TCC attributed requests to the terminal (`responsible=com.cmuxterm.app`). Holds for an unsandboxed CLI; recheck once in the app.

### Q3 streaming (100 ms chunks paced at real time, `finalizeAndFinishThroughEndOfInput()`; times from first buffer)
| Run | First volatile | First final | Last buffer to final | Largest gap |
|---|---|---|---|---|
| en, `.volatileResults` | 3921 ms | 4017 ms | 69 ms | about 3.8 s |
| en, `+ .fastResults` | 1008 ms | 1927 ms | 67 ms | 1.0 s |
| pt-BR, `.volatileResults` | 11577 ms | 16772 ms | 167 ms | 5008 ms |
| pt-BR, `+ .fastResults` | 1008 ms | 16720 ms | 125 ms | 1002 ms |

Setup (analyzer creation plus `prepareToAnalyze`) 89 to 301 ms. Final results carry word-level `audioTimeRange`. Sample (en, `.volatileResults`): volatile "Kubernates" became final "Kubernites"; "postgSQL" became "post-GerSQL"; "Priya Ramman" became "Priya Raman".

| Buffers fed | Result |
|---|---|
| 16 kHz mono Int16 | Works |
| 48 kHz stereo Float32 converted by `AVAudioConverter` to 16 kHz mono Int16 | Works, same transcript |
| 16 kHz mono Float32 | SIGTRAP: `Failed precondition: Audio sample data must be 16-bit signed integers` |
| 48 kHz stereo Float32 | Same trap |
| 48 kHz stereo Int16 | SIGTRAP: `Failed precondition: Multi-channel audio is not supported` |
| 48 kHz mono Int16 | No crash; `SFSpeechErrorDomain Code=4 "Model not available for LiveTranscription en_US 48 000"` thrown from `results` |

`availableCompatibleAudioFormats` for en_US: `<1 ch, 16000 Hz, Int16>`, `<1 ch, 8000 Hz, Int16>`.

### Q4 concurrency (each analyzer its own transcriber and analyzer in a TaskGroup child, `.fastResults`)
| Paced run | First volatile (ms) | Last buffer to final (ms) | Wall clock (ms) |
|---|---|---|---|
| 1 x en, 15.2 s | 1008 | 118 | 15457 |
| 1 x pt-BR, 16.7 s | 1031 | 475 | 17324 |
| en + pt-BR | 1007 / 1042 | 84 / 169 | 17040 |
| en + en2 (same locale) | 1009 / 1018 | 53 / 65 | 17565 |
| en + en2 + pt-BR | 1001 / 1010 / 1045 | 51 / 63 / 172 | 17556 |
| en + en2 + pt-BR + pt-BR | 1009 / 1011 / 1039 / 1043 | 57 / 56 / 128 / 137 | 17624 |

Concurrent WER matched single runs (en 0.13, en2 0.23, pt-BR 0.15); only punctuation differed in two of four pt-BR runs.

| Unpaced run | Per analyzer (ms) | Wall clock (ms) |
|---|---|---|
| 1 x en_long, 61.3 s | 1164 | 1164 |
| 2 x en_long | 1174 / 1202 | 1203 |
| en_long + pt_long | 1177 / 817 | 1177 |
| 3 x en_long | 1548 / 1563 / 1520 | 1564 |

### Q5 custom vocabulary (runs deterministic: repeats byte-identical)
Contextual strings set with `AnalysisContext.contextualStrings[.general]` via `SpeechAnalyzer.setContext(_:)`. `SpeechTranscriber` has no hint or language-model parameter. `DictationTranscriber.ContentHint.customizedLanguage(modelConfiguration:)`, built with `SFCustomLanguageModelData`, `export(to:)`, `SFSpeechLanguageModel.prepareCustomLanguageModel(for:configuration:)`; macOS 26 adds `weight:`.

| Configuration | "Oatmealify" of 3 | Name | WER |
|---|---|---|---|
| SpeechTranscriber, no hint | 2 (lowercase; third "owed mealify") | Tomash | 0.10 |
| SpeechTranscriber + contextual strings | byte-identical to no hint | Tomash | 0.10 |
| DictationTranscriber, no hint | 0 | Tomash | 0.48 |
| DictationTranscriber + `["Oatmealify"]` | 1 | Tomasz | 0.29 |
| DictationTranscriber + `customizedLanguage`, default weight | 0 | Tomash | 0.48 |
| Same, weight 1.0, phrase counts only | 0, worse | Tomasz | 0.42 |
| Same + `CustomPronunciation` | 0 | Tomash | 0.48 |

Custom model compiled in 0.7 to 1.0 s, but the daemon logged `Dynamic LM ... was not valid`, `Failed to load Dynamic Vocab ... Code=257`, and `Sandbox: localspeechrecognition deny(1) file-read-data .../lm/lm.bin`. Retest with model files inside the app container.

### Q6 speed (unpaced, total includes setup)
| File | Audio | Total | RTF |
|---|---|---|---|
| en_long, en_US | 61.3 s | 1231 ms, 1040 ms | 0.017 to 0.020 (50 to 59x real time) |
| pt_long, pt_BR | 67.4 s | 664 ms, 667 ms | 0.010 (about 100x) |

WER en_long 0.14, pt_long 0.20. pt-BR errors were mostly number formatting ("três" for 3, "10h00" for "10 horas", "R$25.000" for "25 mil reais") and the technical term (PostgreSQL as "PSQL" or "Pigre SQL").

### Q7 warm start (setup / first volatile, three runs in one process, unpaced, `.fastResults`)
| `modelRetention` | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| default | 303 / 14 ms | 32 / 11 ms | 35 / 11 ms |
| `.whileInUse` | 150 / 12 ms | 34 / 10 ms | 32 / 11 ms |
| `.lingering` | 101 / 10 ms | 4 / 24 ms | 6 / 28 ms |
| `.processLifetime` | 90 / 11 ms | 5 / 26 ms | 5 / 26 ms |
| pt_BR, default | 211 / 63 ms | 33 / 11 ms | 31 / 13 ms |

## Not tested
Live capture (microphone and system-audio TCC prompts); sandboxed `.app` behaviour; `DictationTranscriber` streaming latency; real human speech, crosstalk and noise; cold start after reboot.

## State left on the machine
pt_BR and pt_PT speech assets installed system-wide; pt_BR reserved for client id `spike`; binaries, fixtures and model files in the spike's folder, not committed.
