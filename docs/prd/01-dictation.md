# PRD 01: Dictation (M0, M1)

> Written on 2026-10-22, before this work. The problem section describes the code on that date, not the app today. File paths and line numbers have moved since.

Owner: Artur. Date: 2026-10-22. Scope: milestones M0 and M1 of the build brief.
Architecture: [oatmeal-architecture.md](../design/oatmeal-architecture.md).

## 1. Problem

Dictation is reliable but batch-only. A Wispr Flow class experience needs text visible while speaking and near-instant insertion after release, in English and Brazilian Portuguese.

What the code did on that date:

- **Batch after key-up.** The coordinator calls the engine only after finalize, with the finished CAF file (`OatmealCore/Sources/SessionCoordinator/DictationCoordinator.swift:567`). The engine protocol is file in, result out (`OatmealCore/Sources/SessionCoordinator/Services.swift:18`).
- **No partial results.** `AppleTranscriptionService` builds `SpeechTranscriber` with `reportingOptions: []` and keeps only `isFinal` results (`OatmealCore/Sources/Transcription/AppleTranscriptionService.swift:55`, `:73`). It runs the analyzer over the whole file with `finishAfterFile: true` (`:83`).
- **en-US only on device.** The locale is a constant with a `ponytail:` note (`AppleTranscriptionService.swift:32-35`).
- **First dictation blocks on asset download.** `ensureModelInstalled` awaits `downloadAndInstall()` with no progress UI, and its `ponytail:` note says so (`AppleTranscriptionService.swift:110-120`).
- **Cloud is the default engine.** `TranscriptionProviderID` documents cloud as the default (`Services.swift:26`). Gemini uses non-streaming `generateContent` (`OatmealCore/Sources/Transcription/GeminiClient.swift:41`). Sending `language_codes` breaks smart mode (`GeminiClient.swift:308`).
- **The pill has no text state.** `PillState` has listening, processing, success, notice and error only (`App/Sources/HUD/PillModel.swift`).
- **Dictionary bias is post-hoc.** `SpeechTranscriber` ignores `contextualStrings`, so near-misses are repaired by `ReplacementEngine.applyVocabulary` (`OatmealCore/Sources/FormattingPipeline/ReplacementEngine.swift:63`).
- **The cleanup gate is English-only.** `ValidationGate` maps English number words and English answer preambles only (`OatmealCore/Sources/FormattingPipeline/ValidationGate.swift:106-132`).

What is missing for the target experience: streaming partials in the pill, a release-to-text path that does not re-decode the whole utterance, pt-BR, a measured engine choice, and a non-blocking model download.

## 2. Goals and non-goals

Goals:

1. Partial text appears in the pill while the key is held.
2. Final text is inserted once, after release, within the latency target in section 5.
3. en-US and pt-BR dictation run on device by default.
4. The engine per locale is chosen by the Bench bake-off, not by assumption.
5. Every existing reliability guarantee survives: crash-safe audio, the insertion ladder, secure-input refusal, History retry.

Non-goals:

- Context-aware rewriting from screen content.
- Voice commands ("new line", "delete that", "send").
- LLM cleanup as a default. It stays opt-in.
- Streaming insertion into the target app or retro-editing inserted text. Text is inserted once, at the end (`docs/design/product-reliability.md:239`).
- Automatic language detection. `SpeechTranscriber` needs one locale per instance (`AppleTranscriptionService.swift:32`).
- Languages beyond en-US and pt-BR.
- Per-app tone modes beyond the existing `PromptV1` map.

## 3. Prerequisites (M0)

M0 is done: identity, signing, fonts, license notices and the macOS 26 minimum are in place, and `scripts/test.sh` is green.

## 4. Requirements (M1)

This flow replaces the batch path. The CAF still records from t=0, so recovery and retry are unchanged.

```mermaid
sequenceDiagram
  participant K as HotkeyEngine
  participant C as SessionCoordinator
  participant A as AudioEngine
  participant E as Transcription engine
  participant P as Pill HUD
  participant F as FormattingPipeline
  participant I as InsertionEngine
  K->>C: begin (locale fixed here)
  C->>A: start (CAF from t=0)
  A->>E: buffers while held
  E-->>P: volatile segments (partial text)
  K->>C: finalize
  C->>E: finish stream
  E-->>C: final segments
  C->>F: joined final text
  F->>I: insert once
```

| ID | Requirement | Acceptance criterion |
|---|---|---|
| R1 | The Apple engine streams. It uses `reportingOptions: [.volatileResults, .fastResults]`, which the [speech spike](../design/spike-apple-speech.md) measured at about 1 s to the first partial instead of 4 to 12 s, and takes capture buffers through the [architecture doc's engine protocol](../design/oatmeal-architecture.md#61-protocol). | `AppleSpeechEngineTests` feeds the committed `say` fixtures (en-US, pt-BR) at real-time pace in 100 ms buffers. It asserts the first partial within 2 s, at least one volatile segment before the first final one, and final text within WER 0.25 of the reference. |
| R2 | The pill shows the tail of the latest partial text while the key is held, in both the held and locked states. | New `DictationCoordinatorTests.testPartialTextPublishedWhileRecording` drives a fake streaming engine. Manual step: hold the key in TextEdit and speak for 10 s. Words appear in the pill before release. |
| R3 | After release, the engine finishes the stream, finals are joined, and the text goes through `FormattingPipeline` and is inserted once. Volatile text is never inserted. | New `testOnlyFinalTextIsInserted`: the fake emits volatile "helo" then final "hello", and the inserter receives "hello". Existing `testHappyPathInserts` passes. |
| R4 | A stream error or a stream that ends without finals falls back to a batch decode of the CAF. If that also fails, the session fails with History retry. | New `testStreamFailureFallsBackToBatchDecode` and `testStreamEndingWithoutFinalInsertsNothing`. |
| R5 | The hotkey grammar is unchanged: hold, hold+Space lock, tap to stop a locked session, Esc cancel, accidental chord abort. | `HotkeyProcessorTests` and `DictationStateMachineTests` pass with no edits to existing cases. Manual step in TextEdit: hold, then lock, then Esc. Each behaves as the README table says. |
| R6 | A language setting offers en-US and pt-BR. The locale is read once at begin and never changes mid-session. The pill shows the language code when it is not the primary language. | New `testLocaleIsReadOnceAtBegin`. Manual step: set pt-BR, dictate "Bom dia, tudo bem?" into TextEdit, and the text lands with accents. |
| R7 | Per-dictation override (proposal): an optional second dictation key, bound to the other language. It is off by default. The key pressed at begin decides the locale, so no mid-session engine restart exists. `HotkeyIntent.begin` carries the key that fired ([architecture doc, decision 17](../design/oatmeal-architecture.md#2-decisions)). | New `HotkeyProcessorTests` case: a begin from the second key carries the secondary locale. Manual step: primary key dictates English, second key dictates Portuguese, in the same TextEdit document. |
| R8 | Dictionary rules and fuzzy repair work for both languages: accented words, word boundaries next to accented letters, and no rewriting of ordinary Portuguese words. | New `ReplacementEngineTests` cases: an accented wrong-to-right rule, a fuzzy repair of an English term inside a pt-BR sentence, and `testFuzzyVocabularyDoesNotRewriteOrdinaryPortugueseWords`. |
| R9 | The engine is selected per locale. Defaults come from the Bench decision in section 6. The on-device engine is the default for both locales. Cloud transcription is an explicit opt-in engine for dictation only. Settings labels it as sending audio, and it is off by default. Meeting audio never leaves the machine. | `SelectedTranscriptionServiceTests` asserts per-locale routing and the local default. The PR that sets each default links its run JSON in `docs/bench/`. |
| R10 | Optional LLM cleanup is off by default and sends text only. It runs on any engine's final text. `ValidationGate` stays, and on rejection or timeout the raw text is inserted. The gate's number words and answer preambles cover pt-BR. | `SettingsStore` default-off test. New `ValidationGateTests` cases: pt-BR number words ("vinte e um" vs "21") and a pt-BR answer preamble ("Claro, aqui está"). Existing gate tests pass. |
| R11 | Secure-input and no-editable-field fallbacks are preserved. Begin is refused under secure input (`DictationCoordinator.swift:247`). Insertion refuses with no clipboard leak, never blind-pastes after a focus change, and ends on the "Copied" chip (`OatmealCore/Sources/InsertionEngine/InsertionCoordinator.swift`). | `testSecureFieldHoldsTextInHistoryOnly`, `testFocusChangeNeverBlindPastes` and `testClipboardFallbackOutcome` pass. Manual steps: dictate over a Safari password field and nothing is inserted or copied. Dictate with Finder frontmost and the pill offers the paste chip. |
| R12 | No placeholder output. An empty or failed transcription never inserts anything. The pill states why: no speech, too noisy, or failed and saved to History. Audio with speech energy is kept for retry. | Existing `testEmptyTranscriptWithSpeechEnergyIsARealFailure`, `testQuietLongHoldIsNoSpeechNotFailed` and `testZeroFramesOnRealHoldIsNoAudioFailure` pass, plus R4's new tests. |
| R13 | Locale assets download in the background with progress, shown in Settings and the pill. The download starts on locale selection and at launch for configured locales. A dictation during the download records, queues as "Speech model downloading, saved to History", and transcribes when the install completes. This removes the blocking `ponytail:` at `AppleTranscriptionService.swift:110`. | New `testDictationDuringAssetInstallQueues` with an injected asset-status source. Manual step: on a user account without pt-BR assets, select pt-BR. Progress shows, and a dictation made meanwhile lands in History, then transcribes. |
| R14 | F5 decision. Rebase `al/f5-hotkey` (1890b77: `.f5`, regular-key support, autorepeat consumed) onto post-M0 main. F5 ships as a selectable key, and Right Option stays the default (`OatmealCore/Sources/Settings/SettingsStore.swift:113`). The branch's change of default is dropped. | The branch's `HotkeyKeyTests` additions pass on the rebased branch. Manual step on an Apple keyboard, with "Use F1, F2 as standard function keys" both on and off: F5 starts dictation and types nothing into the focused field. |

## 5. Measurable targets

All targets are proposals [ME]. The first M1 Bench run confirms or adjusts them. Lowering a threshold after measurement is an explicit owner decision recorded in the PR that changes it, never a silent edit.

| Metric | Definition | Proposed target |
|---|---|---|
| Release-to-inserted latency | From the key-up timestamp (`keyUpAt`, `DictationCoordinator.swift:444`) to the insertion outcome. Utterances up to 30 s, cleanup off. Includes trailing-speech capture, which is capped at 1.5 s (`DictationCoordinator.swift:67`) and reported separately. | p50 at most 400 ms. p95 at most 700 ms. |
| First-partial latency | From speech onset to the first non-empty volatile segment. Onset is the first 20 ms frame above -40 dBFS in the fixture. | p95 at most 1000 ms. |
| WER, public clean set | Corpus WER under the section 6 normalization. | en at most 4%. pt-BR at most 8%. |
| WER, owner set | Same, on the owner-recorded fixtures. | en at most 8%. pt-BR at most 12%. |

References, for scale only:

- Wispr Flow reports under 700 ms end-to-end p99, and cleanup of 100+ tokens under 250 ms [V].
- A competitor measured Wispr at a 1805 ms average cloud round trip, 2.1% conversational WER and 5.4% jargon WER [C, biased].
- SpeechAnalyzer reports 2.12% WER on LibriSpeech clean [S], and Parakeet TDT v3 reports 2.5% on test-clean [V].

## 6. Bake-off harness (Bench)

`Bench` is a test-only target. It reuses the opt-in pattern of `LiveInteractionsProbeTests`, so the default gate stays fast:

```
OATMEAL_BENCH=1 swift test --package-path OatmealCore --filter BenchTests
```

**Fixtures.**

- **Owner set.** 20 utterances per language, recorded by the owner, 3 to 30 s each. They cover numbers and dates, people and product names, mixed-language terms (English jargon inside Portuguese), and technical jargon from the Dictionary. Each is a FLAC plus a verbatim `.txt` reference, committed under `OatmealCore/Tests/Fixtures/dictation/{en-US,pt-BR}/`.
- **Public clean set, en.** LibriSpeech test-clean, CC BY 4.0. The license was confirmed on its Hugging Face card on 2026-10-22.
- **Public clean set, pt-BR.** FLEURS `pt_br` test split, CC BY 4.0. The license and the `pt_br` config were confirmed on its Hugging Face card on 2026-10-22. FLEURS is read speech.
- **Public alternative, pt.** Common Voice Portuguese is reported as CC0 [U, not confirmed in this pass]. Its accents mix pt-PT and pt-BR, so FLEURS is preferred.
- **Public subsets.** 100 utterances per locale, chosen by a fixed seed. They are downloaded to a cache, not committed. A committed manifest pins file ids and SHA-256 checksums.

**WER normalization.** The same rules apply to the reference and the hypothesis:

1. Unicode NFC, then lowercase. Accents are kept, because "é" and "e" are different words.
2. Strip punctuation. A hyphen becomes a space. An apostrophe inside a word is kept.
3. Convert number words to digits per locale with `NumberFormatter` `.spellOut` parsing. Example: "twenty one" and "vinte e um" both become "21". A unit test proves the parse for both locales [ME].
4. Drop a fixed filler list ("uh", "um", "hum", "é...", "tipo" only as an isolated filler token), then collapse whitespace.
5. Corpus WER is the total edits divided by the total reference words. It is not the mean of per-file WER.

**Latency measurement points.** Fixtures are fed through the engine protocol at real-time pace, as capture buffers would arrive. The harness records feed start, speech onset, first volatile segment, end of feed (the simulated key-up), and last final segment. Release-to-final is engine-only. The in-app release-to-inserted figure comes from `pipelineSeconds` in session meta (`DictationCoordinator.swift:597`) over 20 manual TextEdit dictations per locale.

**Results.** Each run writes one JSON to `OatmealCore/.build/bench/<UTC timestamp>-<engine>-<locale>.json`. It holds the git SHA, Mac model, chip, macOS version, engine id and model version, locale, and mode. Per fixture it holds the id, reference, hypothesis, WER, first-partial ms and release-to-final ms. Aggregates are corpus WER per set and p50/p95 latencies. A run that decides a default is copied into `docs/bench/` in the deciding PR.

**Candidates.**

| Row | Engine | Mode | Locales |
|---|---|---|---|
| Required | Apple `SpeechTranscriber` | streaming (`volatileResults`) | en-US, pt-BR if supported |
| Required | Apple `SpeechTranscriber` | batch (today's path, the baseline) | same |
| Required | Parakeet TDT v3 via FluidAudio | chunked (`SlidingWindowAsrManager`) | en-US, pt-BR |
| Optional | Apple `DictationTranscriber` with `contextualStrings` | streaming | en-US, pt-BR if supported |
| Optional | Parakeet EOU 120M via FluidAudio | streaming | en-US only [V] |
| Optional | Nemotron streaming 0.6B via FluidAudio | streaming | if pt is among its locales [S] |

FluidAudio is added to the Bench target only. It enters the app target only if a Parakeet row wins a locale.

**Decision rule.** The rule applies per locale, for dictation:

1. Discard candidates that miss the section 5 latency targets.
2. Among the rest, pick the lowest corpus WER on the owner set.
3. A tie (within 1.0 percentage point) goes to Apple, because it needs no download.
4. If no candidate meets the latency targets, the owner decides, and the decision goes in the PR.

Meeting defaults reuse these rows per locale, subject to the M2 two-analyzer check ([architecture doc section 6.5](../design/oatmeal-architecture.md#65-selection-and-the-two-analyzer-check)).

**Hardware.** Every row runs on the owner's Mac with macOS 26.6.2, and the chip is recorded in each JSON. Every number in the brief is vendor-published or single-source, measured on other chips such as M2 Pro and M4 Pro. None of them counts as evidence until this harness reproduces it.

## 7. Dependencies

The only dependency is the [architecture doc's streaming engine protocol](../design/oatmeal-architecture.md#61-protocol) in `Transcription`, which delivers segments with `isFinal` and an engine id. This PRD depends on nothing else. Cleanup keeps using the existing `GeminiClient.cleanup` text call. It moves to the shared provider client when `Notes` lands in M3.

## 8. Risks and unknowns

| Risk | Resolution step |
|---|---|
| Resolved: `SpeechTranscriber` ignores `contextualStrings`; its output was byte-identical with and without hints. `DictationTranscriber` honours them partly but scored WER 0.29 with hints against `SpeechTranscriber`'s 0.10 ([speech spike](../design/spike-apple-speech.md) Q5). | Fuzzy repair (R8) is the vocabulary path. The optional `DictationTranscriber` Bench row stays optional. |
| Resolved: pt-BR is in `SpeechTranscriber.supportedLocales`. It is not preinstalled and installs in about 19 s with no prompt ([speech spike](../design/spike-apple-speech.md) Q1). | `AppleSpeechEngineTests` streams the pt-BR fixture, and skips with a stated reason when the assets are missing. |
| Resolved: two to four concurrent analyzers run in one process with no errors and unchanged words ([speech spike](../design/spike-apple-speech.md) Q4). | `AppleSpeechEngineTests.testTwoStreamsTranscribeConcurrently` ([architecture doc section 6.5](../design/oatmeal-architecture.md#65-selection-and-the-two-analyzer-check)). |
| The Globe/fn key works only on Apple keyboards. | Right Option stays the default. fn and F5 are selectable (R14). The onboarding Globe screen is shown only when fn is chosen (1890b77). |
| Clipboard-restore race. Restore runs after 1.0 s (`PasteInserter.swift:32`) and is skipped if `changeCount` moved. Slow apps may read the pasteboard after restore under load [S]. | Add a manual matrix row: paste-tier apps (Electron, Terminal) with the CPU loaded by a Bench run. Log the insertion tier per session. If a wrong paste is seen, add the app to `AppQuirks` with a longer delay. |
| An app may silently drop a paste into a non-editable field. There is no supported editability check [S]. | Text always reaches History and "Paste Last Transcript". The manual Finder step in R11 confirms the chip. |
| A FluidAudio model download size for Parakeet is not documented here [U]. | The Bench run records the model size on disk. It is decided only if Parakeet wins a locale. |

## 9. Open questions for the owner

1. **Default dictation key.** Right Option or F5? Recommended default: Right Option, because it works on every keyboard. F5 is selectable.
2. **Per-dictation override.** A second key (R7) or Shift held at key-down? Recommended default: the second key, because a key is easier to teach than a modifier.
3. **First-launch language.** Recommended default: the first system preferred language that is en-US or pt-BR, else en-US.
4. **Dictionary scope.** One dictionary shared by both languages, or one per language? Recommended default: shared, because names and jargon are language-independent.
5. **Keep the cloud dictation engine, which sends audio?** Recommended default: keep it, off by default and outside the bake-off. After M1, delete the Gemini transcription path if on-device engines meet section 5 targets in both locales. `GeminiClient` stays until cleanup moves to `Notes` at M3.
6. **Owner fixtures in git.** Your voice would be committed to the repo. Recommended default: commit them as FLAC, at roughly 10 MB in total [ME], because a fixture that is not in the repo cannot be re-run by a later session.
7. **Partial text during screen sharing.** The pill shows words on screen. Recommended default: show partials, with no setting until someone asks for one.
