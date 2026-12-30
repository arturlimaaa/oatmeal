# Oatmeal PRDs

Oatmeal is one menu bar macOS app for system-wide dictation and meeting notes. The architecture, module contract and storage model are in [oatmeal-architecture.md](../design/oatmeal-architecture.md).

The PRDs were written on 2026-10-22, before the work. Their problem sections describe the code on that date. `oatmeal_v1` and `oatmeal_v2` are earlier versions of Oatmeal, cited as background. The build brief and the operator queue are not published.

- [PRD 01: Dictation](01-dictation.md), M0 and M1.
- [PRD 02: Meeting capture with live transcript](02-meeting-capture.md), M2.
- [PRD 03: Meeting notes with LLM enhancement](03-meeting-notes.md), M3.
- [PRD 04: Meeting detection](04-meeting-detection.md), M4.
- [PRD 05: Design system and screens](05-design-system-and-screens.md), M2 for tokens and M5 for screens.
- [PRD 06: Search](06-search.md), M6.

## Milestones

This table is the only place sequencing lives. Each milestone ends in a re-runnable check.

| M | Scope | Oracle |
|---|---|---|
| M0 | Set the app's identity (bundle id, team id, URL scheme, log subsystem), drop Google fonts, keep Apache notices, min macOS 26, sign with owner's Apple Development identity | Core tests green, app builds, manual dictation into TextEdit |
| M1 | Fixture harness (en, pt-BR) scoring WER and latency; bake-off Apple SpeechAnalyzer vs Parakeet v3 (FluidAudio); dictation switched from batch-after-release to streaming | WER thresholds per fixture in the test suite; measured release-to-inserted latency |
| M2 | Manual "Start meeting": mic = Me, Core Audio process tap = Them, live transcript in a plain window, SQLite storage; design tokens ported | Test plays a known clip through speakers and asserts non-silent buffers and expected words; kill-mid-meeting recovery test |
| M3 | Typed notes during meeting; after stop one LLM call merges transcript + notes + calendar event; one OpenAI-compatible client for OpenAI/Gemini/Ollama plus Anthropic | Prompt fixture tests; fixture meeting yields note with expected sections |
| M4 | Meeting detection: another process holds the mic, plus calendar; prompt | Decision function tested on recorded signal traces; manual matrix: Zoom, Meet in Chrome, Slack huddle, FaceTime, Bluetooth mic |
| M5 | Restyle the dictation screens (onboarding, settings, history, dictation pill) and build main window on v2's design; bundle the three fonts | Side-by-side review against v2 running |
| M6 | Search with SQLite FTS5; EmbeddingGemma 2 only if keyword search is insufficient | Search fixture |

Deferred, in no PRD: speaker separation beyond Me/Them, speaker names, template library, source links from note lines, cross-meeting chat, Sparkle auto-update, App Store.

## Decisions needed from the owner

Each row is an open question from one or more docs, with the default the docs recommend. A doc proceeds on the default until the owner overrides it.

| # | Question | Recommended default | Source |
|---|---|---|---|
| 1 | Bundle id | `com.arturlimaaa.oatmeal`, matching the GitHub owner. Decide before M0, because it fixes TCC identity, Keychain service and log subsystem. | Architecture Q1 |
| 2 | Keep the cloud dictation engine, which sends audio and so departs from brief decision 4? | Keep it as an explicit opt-in engine for dictation only, labelled in Settings as sending audio, off by default, outside the bake-off. Meeting audio never leaves the machine. After M1, delete the Gemini transcription path if on-device engines meet PRD 01 section 5 targets in both locales. | Architecture Q2, PRD 01 Q5 |
| 3 | Enforce module boundaries with SwiftPM targets? | No. Stay one target and review imports by hand. Split when a cycle causes a bug or the build gets slow. | Architecture Q6 |
| 4 | Default dictation key | Right Option, which works on every keyboard. F5 is selectable. | PRD 01 Q1 |
| 5 | When to land `al/f5-hotkey` | Rebase after M0 and land it with M1's streaming work. | Architecture Q4 |
| 6 | Per-dictation language override: a second key or Shift held at key-down? | A second key bound to the other language. | PRD 01 Q2 |
| 7 | First-launch language | The first system preferred language that is en-US or pt-BR, else en-US. | PRD 01 Q3 |
| 8 | One dictionary for both languages, or one per language? | One shared dictionary. | PRD 01 Q4 |
| 9 | Commit the owner's voice fixtures to git? | Yes, as FLAC, about 10 MB in total (ME). | PRD 01 Q6 |
| 10 | Show partial text in the pill during screen sharing? | Yes, with no setting. | PRD 01 Q7 |
| 11 | Dictation during a meeting | Allow it. One mic engine fans buffers out to the Me writer and to dictation. | Architecture Q3, PRD 02 R11 |
| 12 | Keep meeting audio after `done`? | Off by default, with a Settings toggle, matching Granola [V]. | Architecture Q7, PRD 02 Q1 |
| 13 | Speaker bleed into Me on laptop speakers | Measure the echo rate at M2, show a "headphones recommended" hint on built-in speakers, and do not de-duplicate in M2. | Architecture Q5, PRD 02 Risks |
| 14 | Use AudioCap's private TCC SPI to pre-check permission? | No. | PRD 02 Q2 |
| 15 | Maximum meeting length | No cap. The 15-minute silence stop [V, Granola] bounds runaway sessions. | PRD 02 Q3 |
| 16 | Show volatile transcript text? | Yes, styled apart from final text. | PRD 02 Q4 |
| 17 | Mic selection for meetings | System default. | PRD 02 Q5 |
| 18 | Default LLM provider | None. The user picks one in Settings. | PRD 03 Q1 |
| 19 | Ollama first-class at M3? | Yes. | PRD 03 Q2 |
| 20 | Title of a meeting with no calendar link | "Meeting <date> <time>" until enhancement, then the model's title as editable AI text. A user-typed title always wins. | PRD 03 Q3 |
| 21 | Runtime language gate on the enhanced note? | No. The manual check covers language. | PRD 03 Q4 |
| 22 | Enhance automatically on stop? | Yes, when a provider is enabled. | PRD 03 Q5 |
| 23 | Prompt when an unknown app holds the mic with no calendar match? | No. | PRD 04 Q1 |
| 24 | Call-end gap N | 10 s (ME), until the back-to-back and Bluetooth traces say otherwise. | PRD 04 Q2 |
| 25 | Stop a recording when its linked call ends? | Yes, matching Granola [V]. | PRD 04 Q3 |
| 26 | Does dismissing a calendar prompt suppress the call that links to it? | Yes. | PRD 04 Q4 |
| 27 | Browser URL signal for Meet | Not in M4. Add it only if the `meet-chrome` trace fails on attribution. | PRD 04 Q5 |
| 28 | Persist dismissals across relaunch? | No. | PRD 04 Q6 |
| 29 | Earcons | Keep the existing ones. | PRD 05 Q1 |
| 30 | App icon | The bowl, re-exported without "TM" and checked at 16 and 32 px. The leaf stays for the menu bar and lockups. | PRD 05 Q2 |
| 31 | Menu bar sprig and in-app leaf differ | Keep both and decide at the M5 review. | PRD 05 Q3 |
| 32 | Main window minimum size | Keep v2's 1120x720. | PRD 05 Q4 |
| 33 | Dark prompt under the light-only rule | Keep it through `.darkAqua`. | PRD 05 Q5 |
| 34 | Menu bar recording indicator | A template dot, not a red one. | PRD 05 Q6 |
| 35 | Variable-font weights | Set `wght` through `GTFont.variable`. | PRD 05 Q7 |
| 36 | v2 may not build for the side-by-side review | Try it first, else review against v2's SwiftUI previews. | PRD 05 Q8 |
| 37 | Pill legibility over Liquid Glass | Keep the existing Reduce Transparency fallback. | PRD 05 Q9 |
| 38 | pt-BR stemming | No in M6. Count plural misses first. | PRD 06 Q1 |
| 39 | Index typed notes while a meeting is live? | Yes. | PRD 06 Q2 |
| 40 | Search titles and attendee names? | Titles yes. Attendees only if the miss list asks. | PRD 06 Q3 |
| 41 | Should enhanced-note hits outrank segment hits? | Let bm25 decide. | PRD 06 Q4 |
| 42 | Default transcription engine, after the M1 bake-off left every row to the owner | Decided by the owner on 2026-10-24: Apple `SpeechTranscriber` streaming for dictation and meetings, in en-US and pt-BR. Parakeet stays an opt-in dictation engine in Settings. | [M1 bake-off](../bench/README.md#decision), PRD 01 section 6 |
| 43 | What a live meeting shows before its first transcript line | Decided by the owner on 2026-10-25: the empty state "No transcript yet." / "Once audio is captured, Oatmeal transcribes locally and lines appear here.", instead of only "transcribing locally…". | Operator queue item 114, PRD 05 Transcript column |
| 44 | How a meeting's language is chosen | Decided by the owner on 2026-10-27: "Switch only, no guess". A meeting starts in the language of the user's last meeting, and an EN \| PT switch changes it. No guessing from the calendar and no automatic language detection. | PRD 02 R18 |
| 45 | Collapse spoken self-corrections ("1pm, actually, no, 2pm") in dictation? | Decided by the owner on 2026-10-27: no. The default on-device engine writes what was said. Only the opt-in cloud engine collapses corrections, through Smart transcription (on by default for that engine) or its Match tone pass. Onboarding does not promise it. | Onboarding step 7 "Try it", PRD 05 Onboarding |
