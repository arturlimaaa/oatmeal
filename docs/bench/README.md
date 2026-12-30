<!-- Copyright 2026 Artur Lima. SPDX-License-Identifier: Apache-2.0 -->
# M1 engine bake-off

Run on 2026-10-23 from 05:21 to 05:48 UTC, on a MacBook Air (Mac15,12, Apple M3, 8 cores, 16 GB) with macOS 26.6.2 (25G83) and Xcode 26.1.1. The code was commit `5975f6b` on `al/lane-a2-bench`, before a rebase onto `main` commits that touch neither the engines nor the Bench. The ten JSON files beside this one are the run's output, one per row and locale. Re-run with:

```
OATMEAL_BENCH=1 scripts/gate.sh ./scripts/test.sh --filter BenchTests
```

## Decision

PRD 01 section 6 sets the rule per locale. Rows that miss the latency targets are discarded, the lowest FLEURS WER wins, a tie within 1 point goes to Apple, and the owner decides when no row passes.

The owner decided all four rows on 2026-10-24: Apple `SpeechTranscriber` streaming is the default for dictation and meetings in en-US and pt-BR. Parakeet stays an opt-in engine in Settings › Dictation.

| Mode | Locale | Rule outcome | Decision |
|---|---|---|---|
| Dictation | en-US | No row passes. The best first partial p95 is 1710 ms, and the target is 1000 ms. Owner decides. | Apple `SpeechTranscriber` streaming (owner, 2026-10-24) |
| Dictation | pt-BR | No row passes. The best first partial p95 is 1093 ms. Owner decides. | Apple `SpeechTranscriber` streaming (owner, 2026-10-24) |
| Meeting | en-US | No row passes. The best first partial p95 is 1710 ms, and the target is 1500 ms. Owner decides. | Apple `SpeechTranscriber` streaming (owner, 2026-10-24) |
| Meeting | pt-BR | No rule settles it. Apple streaming passes the borrowed 1500 ms filter by 31 ms, and fails it with PRD 01's own onset. Owner decides. | Apple `SpeechTranscriber` streaming (owner, 2026-10-24) |

- **Dictation targets.** First partial p95 at most 1000 ms, and release-to-final p50 at most 400 ms and p95 at most 700 ms. Release-to-final is engine-only, so it is a floor under PRD 01's release-to-inserted target. Every streaming row passes the release targets.
- **Meeting targets.** PRD 01 reuses its rows for meetings but sets no meeting latency filter. The nearest is PRD 02's volatile lag target, p95 at most 1500 ms, borrowed here. First partial includes startup, so it is a pessimistic stand-in for steady lag.
- **Why pt-BR meetings went to the owner.** Apple streaming's first partial p95 is 1469 ms with this run's noise-floor onset. With PRD 01's -40 dBFS onset, which fires on all 20 pt-BR clips, it is 1669 ms and fails. Parakeet also fails PRD 02's final lag target by construction, because its stream emits its only final at stop.
- **Why Apple streaming.** It has the fastest first partial among rows within 3 WER points of the best. The app asks macOS to install its model for the configured languages at launch and when the language settings change, rather than managing a 470 MB download itself, and `AppleSpeechEngineTests` already covers two concurrent streams. `DictationTranscriber` is faster to a first partial but 3.5 points worse in English and dropped speech in Portuguese.
- **What moves the choice.** Parakeet transcribes 2.0 to 2.3 points better in both locales, outside the tie band. With a 2000 ms first-partial target, the rule picks Apple streaming for en-US and Parakeet for pt-BR dictation. Parakeet's English first partial, 3382 ms at p95, fails any target under 3.4 s.

## Results

| Row | Locale | FLEURS WER | Numbers missed | Terms missed | `say` WER | First partial p50 / p95 ms | Release-to-final p50 / p95 ms | Load |
|---|---|---|---|---|---|---|---|---|
| apple-speech-streaming | en-US | 6.5% (28/430) | 1/18 | 10/52 | 7.7% | 970 / 1854 | 68 / 189 | 4.2 to 3.1 |
| apple-speech-batch | en-US | 7.0% (30/430) | 1/18 | 10/52 | 7.7% | none / none | 215 / 258 | 5.1 to 4.9 |
| apple-dictation-streaming | en-US | 10.0% (43/430) | 1/18 | 15/52 | 20.5% | 819 / 1710 | 128 / 251 | 12.9 to 5.8 |
| parakeet-v3-streaming | en-US | 4.2% (18/430) | 2/18 | 8/52 | 7.7% | 1610 / 3382 | 87 / 185 | 3.4 to 3.7 |
| parakeet-v3-batch | en-US | 4.2% (18/430) | 2/18 | 8/52 | 7.7% | none / none | 99 / 254 | 4.6 to 4.6 |
| apple-speech-streaming | pt-BR | 4.5% (22/483) | 2/18 | 11/44 | 13.2% | 1305 / 1469 | 32 / 129 | 3 to 12.9 |
| apple-speech-batch | pt-BR | 4.3% (21/483) | 0/18 | 13/44 | 10.5% | none / none | 136 / 184 | 4.7 to 4.7 |
| apple-dictation-streaming | pt-BR | 6.2% (30/483) | 3/18 | 15/44 | 76.3% | 751 / 1093 | 19 / 51 | 5.8 to 3.4 |
| parakeet-v3-streaming | pt-BR | 2.5% (12/483) | 0/18 | 7/44 | 5.3% | 1111 / 1592 | 103 / 194 | 3.7 to 3.5 |
| parakeet-v3-batch | pt-BR | 2.5% (12/483) | 0/18 | 7/44 | 5.3% | none / none | 199 / 228 | 4.4 to 4.2 |

- **Rows.** `apple-speech-streaming` is `SpeechTranscriber` with `[.volatileResults, .fastResults]`. `apple-speech-batch` is `SpeechTranscriber` with no reporting options, decoding the whole recording after release. Dictation's inserted text uses the same options on a live stream. `apple-dictation-streaming` is `DictationTranscriber` with `.progressiveShortDictation`. The Parakeet rows are TDT v3 through FluidAudio 0.17.7, with partials on and off.
- **FLEURS WER.** Corpus WER, total edits over total reference words, on 20 read-speech clips per locale ([fixtures](../../OatmealCore/Tests/Bench/Fixtures/fleurs/README.md)). Both sides are normalized per PRD 01 section 6. It is the decision set, because no owner recordings exist.
- **Numbers and terms missed.** Over FLEURS and `say` together. A number is a reference word written with digits. A term is a capitalized word that does not start a sentence: names, products and jargon. Each counts as missed when the normalized hypothesis lacks it.
- **`say` WER.** One synthetic clip per locale, dense with numbers and jargon (`OatmealCore/Tests/Fixtures/say/`). One clip, so it is reported and never decides.
- **First partial.** From speech onset to the first non-empty volatile segment, with 100 ms buffers fed in real time. Onset is the first 20 ms frame 20 dB above the clip's noise floor, its 10th-percentile frame. PRD 01 says -40 dBFS, but 15 of the 20 FLEURS en clips never reach it.
- **Release-to-final.** Streaming rows measure from the end of feed, the simulated key-up, to `finish` returning. Batch rows start after release, so theirs includes engine start and the whole decode.
- **Load.** The one-minute load average at the row's start and end. The Mac is shared with other agents. In the run that set the thresholds, the batch rows ran at load 42 to 60, and their release-to-final p95 was 2 to 4 times this run's.

## Findings

- **`.fastResults` costs Portuguese numbers.** Streaming turned "R$25.000" into "de5.000" and 1940 into "19entos e quarenta". Batch decoding kept both. FLEURS WER barely moved: 6.5% streaming and 7.0% batch in English, 4.5% and 4.3% in Portuguese.
- **Jargon.** Both Apple rows wrote "Kubernites" for "Kubernetes", and Parakeet spelled it right. Every row missed "PostgreSQL".
- **Apple's partial cadence.** Volatile results arrive about once per second of audio from stream start. The first partial therefore lands 1 to 2 s after onset, depending on where speech starts against that cadence. Dictation now staggers three pill streams against it, as [First partial in the app](#first-partial-in-the-app) shows.
- **Parakeet numbers as words.** Parakeet writes some numbers as words, such as "nineteen sixty six" and "four hundred". FluidAudio's NeMo inverse text normalization would turn them into digits, but it is the `NemoTextProcessing` trait this package leaves off.
- **`DictationTranscriber` drops speech.** On the pt-BR `say` clip it returned "Bom dia aqui é a Fernanda Oliveira" and then only "sexta-feira", losing 5 s in between.
- **A FLEURS retake.** The pt_br recording of sentence 1662 reads the sentence twice, and every engine scored about 1.0 WER on it, so 1673 replaced it.
- **Notation misses count as number errors.** The normalizer does not join "35mm" with "35 millimeter" or "35 mm", so every English row misses that number.

## First partial in the app

Run on 2026-10-25 on the same Mac, macOS and Xcode as the bake-off, from branch `al/dictation-latency`, in two sets. The first set ran from 03:35 to 05:25 UTC on `d28b489` plus the branch. Its twelve JSON files are in [2026-10-25-first-partial/](2026-10-25-first-partial/), where `dictation-live` is the taking-turns pill. The second set ran from 18:34 to 20:05 UTC on `a0bfbe0`. Its twelve files are in [2026-10-25-survivor/](2026-10-25-survivor/), where `dictation-live` is the shipped pill. Its two `taking-turns` files ran `e908683`'s pill code on `a0bfbe0`, so their `gitDescribe` ends in `-dirty`. The second set started only when no other gate run was waiting and the load was under 8. Re-run with:

```
OATMEAL_BENCH=1 scripts/gate.sh ./scripts/test.sh --filter BenchTests/testDictationLive
OATMEAL_BENCH=1 scripts/gate.sh ./scripts/test.sh --filter CadenceProbeTests
```

Dictation's pill now shows its first words at a p95 of 1420 ms in English and 855 ms in Portuguese, from 1856 to 1862 ms and 1475 to 1486 ms. Apple emits volatile results about once per second of audio. Dictation therefore starts three pill streams, and the second and third first hear 1/3 s and 2/3 s of silence, so their first results interleave. The first stream to show words keeps the pill, and the other two are cancelled. Letting all three take turns was as fast, but the streams word the same audio differently, so more than a third of the pill's updates rewrote an earlier word.

From the second set. The shipped row is the median of three runs, the control lists both of its runs, and taking turns ran once. The first set's three taking-turns runs had first partial p95 of 1414 to 1426 ms in English and 855 to 860 ms in Portuguese.

| Pill | Locale | First partial p50 / p95 ms | Pill rewrites | FLEURS WER | Numbers missed | Release-to-final p50 / p95 ms | Speech service CPU s, peak MB | Load per run |
|---|---|---|---|---|---|---|---|---|
| 1 stream (control) | en-US | 975 / 1856, 973 / 1862 | 10 of 212, 11 of 215 | 7.7%, 7.0% | 1/18, 1/18 | 156 / 215, 156 / 218 | 12.2, 115; 12.7, 143 | 4.6 to 3.3, 5.6 to 7.3 |
| 3 streams taking turns | en-US | 621 / 1417 | 341 of 588 | 7.4% | 1/18 | 204 / 362 | 34.5, 233 | 2.7 to 5.6 |
| 3 streams, first keeps (shipped) | en-US | 616 / 1420 | 11 of 216 | 6.7% | 1/18 | 153 / 225 | 16.0, 190 | 7.9 to 3.8, 7.2 to 3.2, 7.3 to 3.5 |
| 1 stream (control) | pt-BR | 1315 / 1475, 1315 / 1486 | 9 of 289, 12 of 281 | 5.0%, 5.0% | 1/18, 1/18 | 65 / 107, 74 / 108 | 11.0, 144; 11.2, 130 | 7.2 to 2.7, 3.0 to 5.6 |
| 3 streams taking turns | pt-BR | 715 / 852 | 295 of 748 | 4.3% | 0/18 | 72 / 126 | 29.7, 203 | 5.6 to 9.4 |
| 3 streams, first keeps (shipped) | pt-BR | 717 / 855 | 7 of 294 | 5.0% | 1/18 | 71 / 102 | 14.8, 211 | 4.1 to 2.9, 2.7 to 7.2, 3.6 to 3.9 |

The shipped row's first partial p95 per run was 1423, 1420 and 1414 ms in English and 851, 865 and 855 ms in Portuguese. Its FLEURS edits were 29, 29 and 30 of 430, and 24, 22 and 24 of 483.

- **Rows.** Every row runs `DictationCoordinator.startLive`, which the app calls at key-down. It feeds a finals-only stream, whose text is inserted, and pill streams with `[.volatileResults, .fastResults]`. `dictation-live` uses the shipped leads of 0, 1/3 and 2/3 s. `dictation-live-1-pill` passes one lead of 0, the path before this change, and stays as the control.
- **Feeding.** Key-down is zero. Each 100 ms buffer arrives when its last frame would be captured, as the tap delivers it. The mic's own start, about 25 ms when prewarmed, is outside the measure.
- **First partial.** From speech onset, defined as in Results, to the first non-empty pill text, timed on the main actor where the app publishes it.
- **Pill rewrites.** The pill's text is taken as the last update in each 20 ms frame from key-down. Each frame whose text changed is one update. An update is a rewrite when it changes any word but the last one shown before. Words are compared as space-separated tokens, so a comma added or dropped counts. Each JSON keeps every pill update, so another definition can be recomputed from it. The PR verifier's method drops repeated texts, chains updates less than 20 ms apart into one frame, and counts every frame. Recomputed from these JSONs on the first ten FLEURS clips, it gives 5 of 91 rewrites for one stream, 144 of 266 for taking turns and 5 or 6 of 94 to 96 for the shipped pill in English. In Portuguese it gives 3 of 108, 76 of 315, and 4 of 112 or 113.
- **First audio.** From key-down to the finals-only stream's first audio. The pill streams get theirs in the same feed pass. It is the part of the delay the app controls, and it stayed at a p50 of 106 to 108 ms and a p95 of 109 to 125 ms in every row.
- **Speech service.** CPU time and peak resident memory of the `localspeechrecognition` instance serving the run, sampled with `ps` every 2 s, as a median per run for the shipped row.
- **WER.** Of the inserted text. The engine rows in Results score their `.fastResults` finals instead, so their WER differs.

What the measurements show:

- **The cadence follows audio, not the clock.** A stream whose feed starts 500 ms late and then catches up on the backlog puts out its results at the same audio times as one fed from its start. On the first ten FLEURS clips, first partial p95 was 1775 ms against 1776 ms in English and 1407 ms against 1416 ms in Portuguese (`CadenceProbeTests`, load 96.6 to 3.7 and 11.5 to 6.1). The app's start-up, from analyzer setup and asset reservation to `prepareToAnalyze` and four stream starts, therefore costs no first-partial time while it stays under about 1 s. In the first set, under load, first audio took 400 to 866 ms on seven clips, and each first partial stayed within 80 ms of the same clip's other runs. On one clip at load 144, first audio took 3.8 s and the first partial came 3.8 s late. Warming the analyzer at launch would gain nothing on an idle Mac.
- **Smaller buffers do not help.** With 20 ms buffers, first partial p95 was 1806 ms against 1775 ms in English and 1447 ms against 1407 ms in Portuguese. The tap cannot deliver less than 100 ms anyway.
- **Where the time goes.** A stream's results land near 1.1, 2.0 and 3.0 s of its audio. A word shows at the first such result that has heard enough of it, which took from under 0.2 s to about 1.5 s of speech on these clips. The first partial is that need plus the wait for the next result, up to 1 s. The app can shorten only the wait.
- **Leads interleave the results.** Silence fed ahead of the capture moves a stream's results earlier by its length. Concurrent streams with spread leads take turns. On the first ten FLEURS clips, where p95 is the slowest clip, at load 3.7 to 4.0 for English and 6.1 to 8.6 for Portuguese:

| Streams and leads (s) | en-US first partial p50 / p95 ms | pt-BR first partial p50 / p95 ms |
|---|---|---|
| 1: 0 | 977 / 1776 | 953 / 1412 |
| 2: 0, 1/2 | 748 / 1372 | 648 / 1015 |
| 3: 0, 1/3, 2/3 (shipped) | 614 / 1174 | 655 / 809 |
| 4: 0, 1/4, 1/2, 3/4 | 575 / 1076 | 618 / 712 |

- **Why three streams.** The third stream cut p95 by another 198 ms in English and 206 ms in Portuguese. A fourth cut 98 ms and 97 ms more, for one more analyzer in every dictation's first second.
- **Why the first stream keeps the pill.** Taking turns rewrote an earlier word in 341 of 588 English updates and 295 of 748 Portuguese ones, against 9 to 12 for one stream: "Chile's" became "Chili's" and back, and commas came and went. Keeping the first stream to show words brought rewrites back to one stream's level, 10 to 11 in English and 7 to 8 in Portuguese, with the same first partial.
- **Cost.** Four analyzers run until the first words show, then two. The speech service used 14.6 to 16.2 s of CPU per run, against 11.0 to 12.7 s for one stream and 29.7 to 34.5 s for taking turns. Peak memory, reached while all four run, was 183 to 214 MB, against 115 to 144 MB for one stream. Release-to-final matched the control. Taking turns had added about 35 ms in English.
- **Inserted text.** The finals-only stream decodes a few clips differently from run to run, in every row. Shipped English FLEURS edits were 29 to 30, against 30 and 33 for the control in the same set and 29 to 32 in the first set. Portuguese matched the control at 24 edits in two of three runs. Portuguese 1705's "mil novecentos e quarenta", which the control writes as "e40", came only with all four analyzers running to the end, as in taking turns. The shipped row inserted "e40" in all three runs.
- **Parakeet keeps one pill stream.** Its preview decodes in-process on the Neural Engine, and the stagger was not measured for it.
- **Still above target in English.** English p95 stays above PRD 01's 1000 ms. What remains is the speech Apple needs before it shows a word.

## Parakeet

- **Model.** `FluidInference/parakeet-tdt-0.6b-v3-coreml` with the int8 encoder, CC BY 4.0. It takes 470 MB in `~/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3/`. `ParakeetEngine.prepare` downloaded it in about a minute at 20 MB/s.
- **Cold start.** The first `start` of a row loads the models, in 0.4 to 0.6 s in this run.
- **Two window sizes.** The transcript comes from FluidAudio's default windows: 2 s left context, 11 s chunk, 2 s right context. Partials come from a second manager on 1 s chunks that stops at release. Smaller windows show words sooner but transcribe worse, as this unpaced sweep shows. It ran before sentence 1662 was swapped, so pt-BR includes that retake.

| Windows: chunk, left, right (s) | en FLEURS WER | pt FLEURS WER | First window after |
|---|---|---|---|
| 11, 2, 2 (default) | 4.5% | 6.9% | 13 s of audio |
| 2, 11, 2 | 7.3% | 9.6% | 4 s |
| 1, 12, 2 | 9.4% | 11.0% | 3 s |
| 1, 13, 1 (partials) | 13.1% | 10.4% | 2 s |
| 1, 13.5, 0.5 | 12.9% | 12.1% | 1.5 s |
| 0.5, 13, 1.5 | 22.8% | 21.2% | 2 s |

Fed in real time on six clips per locale, the 1, 13, 1 windows put the first partial within 2.1 s of onset. The 1, 13.5, 0.5 and 0.5, 14, 0.5 windows took 4 to 4.7 s on some clips, because a short first window decodes to nothing.

## Thresholds

`BenchTests.limits` asserts each row and locale against the run before this one, made the same day from 04:46 to 05:12 UTC with the same engines and fixtures, before the limits existed. Each FLEURS WER limit is the measured WER plus 2 points. Each latency limit is the measured p95 doubled or plus 500 ms, whichever is larger, rounded up to 100 ms. The latency margin is wide because the Mac is shared. This run passed all ten. The `dictation-live` rows use the same rule on the median of their three runs in [First partial in the app](#first-partial-in-the-app): the shipped row from the second set, the control from the first. Lowering a limit is an owner decision (PRD 01 section 5).
