# PRD 05: Design system and screens (M2 tokens, M5 screens)

> Written on 2026-10-22, before this work. The problem section describes the code on that date, not the app today. File paths and line numbers have moved since.

Owner: Artur. Date: 2026-10-22. Module: `DesignSystem`. Milestones: M2 (token port), M5 (screens and fonts).

## Problem

v2 holds the design the owner wants, but it cannot be lifted whole.
- Every v2 screen reads one view model: `@Environment(AppViewModel.self)` (`oatmeal_v2:Sources/OatmealApp/OatmealRootView.swift:32`), and `AppViewModel.swift` is 2564 lines.
- v2 never shipped its fonts. `OatmealTypography` asks for `InstrumentSerif-Regular`, `InterTight-Regular` and `JetBrainsMono-Regular` (`oatmeal_v2:Sources/OatmealApp/DesignSystem/OatmealTypography.swift:17-30`). The v2 tree contains no `.ttf` or `.otf` file, so `Font.custom` fell back to the system font everywhere.
- v2 screens contain fake output. The prompt shows a "decorative auto-start countdown" (`oatmeal_v2:Sources/OatmealApp/SessionControllerScenes.swift:1139`). The Share button has an empty action (`OatmealRootView.swift:816`). `OMWaveform` animates a sine wave, not audio (`DesignSystem/OatmealPrimitives.swift:216-236`).

The dictation screens work, but they predate this design system.
- Fonts are Google Sans Flex and Google Sans Code (`App/Sources/DesignSystem/FontLoader.swift:22-23`).
- Motion is Material 3 springs (`App/Sources/DesignSystem/MotionTokens.swift:25-39`). Colors are GM3 values plus the Google four-color quad (`App/Sources/DesignSystem/DesignTokens.swift:25-56`), which the waveform paints (`App/Sources/HUD/WaveformView.swift:84-89`).

## Goals

1. Port v2's `DesignSystem/` files so every screen styles through `Color.om`, `Font.om`, `OMSpacing` and `OMRadius`.
2. Bundle the three fonts with their licenses and prove at test time that they load.
3. Restyle the existing screens and build the new meeting screens on v2's layouts, with one set of design tokens.
4. Keep the existing HUD behavior and timing exactly.
5. Make "uses tokens" a re-runnable check, not a review comment.

## Non-goals

- Dark mode. Light is the only supported scheme (brief decision 10).
- Animation beyond the existing HUD motion, v2's `OMRecDot` pulse and v2's 0.12 s button press (`OatmealPrimitives.swift:147`).
- A tasks mode, action items, the per-meeting chat column (`OatmealRootView.swift:1414`), citation pills, folders, and the grid view. Source links and cross-meeting chat are deferred by the brief.
- Iconography redesign. SF Symbols stay as v2 uses them.
- The v2 "under five minutes" stop warning (`SessionControllerScenes.swift:517`).

## Decisions for reconciliation

- `DesignSystem` is a library target in the core package, with the fonts as `.copy` resources. That puts the font test inside `scripts/test.sh`, which runs only `swift test` on the package ([architecture doc, decision 14](../design/oatmeal-architecture.md#2-decisions)).
- The two raster marks move to an app asset catalog. SwiftPM asset catalogs need Xcode's `actool`, so `swift test` may not compile them (unverified).
- Windows stay AppKit-owned (`App/Sources/TranscribeApp.swift:22-25`). v2's SwiftUI `Window` scenes are not ported. The prompt and the floating session controller become non-activating `NSPanel`s so they never take focus from the meeting app.
- The existing History pane becomes a destination in the main window sidebar ("Dictations"), not a separate window. Dictionary stays in Settings.

## Design system inventory

| File | Contents | Port |
|---|---|---|
| `OatmealColors.swift` (119 lines) | 18 semantic tokens with light and dark variants, exposed as `Color.om` | as-is |
| `OatmealTypography.swift` (89) | 3 families, 12 roles, `Font.om` | adapted: weight set through the `wght` axis with the existing `GTFont.variable` helper (`DesignTokens.swift:149-160`), not `.weight()`. Adds `symbol(_:weight:)` for SF Symbol sizes |
| `OatmealDesignTokens.swift` (30) | `OMSpacing`, `OMRadius`, `OMHairlineWidth` | as-is |
| `OatmealPrimitives.swift` (279) | `OMEyebrow`, `OMKbd`, `OMHairline`, `OMCard`, `OMButton` (primary, secondary, destructive), `OMRecDot`, `OMWaveform` | adapted: `OMWaveform` dropped for the existing `WaveformView` |
| `OatmealMainWindowPrimitives.swift` (458) | `CitationPill`, `ActionItemRow`, `MeetingRow`, `MeetingCard`, private `LivePill` | adapted: `MeetingRow` and `LivePill` kept, the rest dropped |
| `OatmealSpeakerColors.swift` (31) | name hash into 5 slots | adapted: fixed Me and Them colors |
| `OatLeafMark.swift` (104) | vector leaf `Shape` and view | as-is |
| `OatmealBowlMark.swift` (31) | raster bowl from the asset catalog | adapted: main bundle, not `.module` |
| Existing `FontLoader.swift` | runtime `CTFontManagerRegisterFontsForURL` | adapted: three families from the package bundle |
| Existing `MotionTokens.swift` | motion springs | adapted: renamed `OMMotion`, values unchanged |
| Existing `DesignTokens.swift` | GM3 tokens | dropped after mapping (table below). `aiShimmer` is unused today |

Colors (`oatmeal_v2:Sources/OatmealApp/DesignSystem/OatmealColors.swift:65-88`):

| Token | Light | Dark | Role |
|---|---|---|---|
| paper, paper2, paper3, card | #F5EFE4, #EFE7D6, #E8DFC9, #FBF7EE | #1C1712, #231C15, #2A2218, #241D15 | surfaces |
| ink, ink2, ink3, ink4 | #2A1F14, #4A3B2A, #7A6A55, #9B8B72 | #F2E8D3, #D7C9AB, #9C8E74, #6E634F | text and icons |
| line, line2 | #483620 at 12%, 22% | #F0DCB4 at 10%, 18% | hairlines |
| oat, oat2, ring | #C89A5C, #B07F3E, #8B5E2F | #D4A764, #E8C898, #D4A764 | brand accents |
| honey, sage, sage2, ember | #E0A845, #7A8C5C, #5F7045, #C2410C | #E8B75A, #A8B07A, #7A8C5C, #E08555 | accents, ember is destructive |
| recDot | #D94A38 | same | recording dot |

The dark values are kept, as-is. `AppDelegate` sets `NSApp.appearance` to `.aqua`, so they never resolve, except in the meeting prompt window (below).

Type roles (`OatmealTypography.swift:35-68`): display serif 56, title serif 42, sectionTitle serif 22, rowTitle serif 20, pullQuote serif italic 22, body sans 13, bodyParagraph sans 15, button sans 12 medium, caption sans 12, eyebrow mono 10 uppercase with 1.8 tracking, meta mono 11, kbd mono 10.
Spacing: s1 to s9 = 4, 8, 12, 16, 20, 24, 32, 48, 64. Radius: sm 6, md 10, lg 14, xl 18, pill 999. Hairline 1 and 1.5 (`OatmealDesignTokens.swift`).

Speaker colors: Me is `ring` (#8B5E2F) and Them is `sage2` (#5F7045). v2's hash puts "me" on `oat2` and "them" on `sage2` (`OatmealSpeakerColors.swift:13-29`; djb2 mod 5 gives 2 and 1). `oat2` fails contrast as text (see Accessibility), so Me moves to slot 0.

Fonts. All three are SIL OFL 1.1 [V, `github.com/google/fonts` `ofl/<family>/METADATA.pb`]. Each ships unmodified with its `OFL.txt` and an entry in `THIRD_PARTY_NOTICES.md`.

| Family | Files from `github.com/google/fonts/tree/main/ofl/` | PostScript name |
|---|---|---|
| Instrument Serif | `instrumentserif/InstrumentSerif-Regular.ttf`, `InstrumentSerif-Italic.ttf` | `InstrumentSerif-Regular`, `InstrumentSerif-Italic` |
| Inter Tight | `intertight/InterTight[wght].ttf` | `InterTight-Regular` |
| JetBrains Mono | `jetbrainsmono/JetBrainsMono[wght].ttf` | `JetBrainsMono-Regular` |

Registration uses `CTFontManagerRegisterFontsForURL` with `.process` scope, as the app already does. No Info.plist key is needed. The macOS key is `ATSApplicationFontsPath`, a path relative to the main bundle's Resources folder [V, developer.apple.com/documentation/bundleresources/information-property-list/atsapplicationfontspath]. `UIAppFonts` does not list macOS [V, same docs]. The key cannot point into a SwiftPM resource bundle, so runtime registration is the only route here.

Token map, used by the restyle:

| Before | Oatmeal |
|---|---|
| `primary`, `onPrimary` | `ink`, `paper` (v2 primary button) |
| `surface`, `windowBackground`, `surfaceContainer` | `card`, `paper`, `paper2` |
| `onSurface`, `onSurfaceVariant` | `ink`, `ink2` |
| `outline`, `outlineVariant` | `line2`, `line` |
| `error`, `errorContainer`, `success` | `ember`, `ember` at 8%, `sage2` |
| `gBlue`, `brandQuad` | `ring`; [`ring`, `oat`, `honey`, `sage2`] |
| `TypeScale.display`, `headline`, `title` | `title`, `sectionTitle`, `rowTitle` |
| `body`, `bodyLarge`, `label`, `labelSmall`, `numeric`, `code` | `body`, `bodyParagraph`, `button`, `meta`, `meta` with `.monospacedDigit()`, `meta` |

## Screens

```mermaid
flowchart LR
  AD[AppDelegate] --> MB[Menu bar item and menu]
  AD --> HUD[Dictation pill HUD panel]
  AD --> PR[Meeting prompt window panel]
  AD --> SC[Floating session controller panel]
  AD --> MW[Main window]
  AD --> ST[Settings window]
  AD --> OB[Onboarding window]
  MB -- Open Oatmeal --> MW
  MB -- Start Meeting --> SC
  MB -- Settings --> ST
  PR -- Start Oatmeal --> SC
  SC -- Open note --> MW
  MW -- sidebar --> LIB[Meeting list] -- open --> WS[Note workspace]
  MW -- sidebar --> DIC[Dictations]
  OB -- Try it --> HUD
  OB -- Done --> MB
```

### Menu bar item and menu
- **Restyles** the existing `App/Sources/StatusItem/StatusItemController.swift`. The `NSMenu` stays. v2's `MenuBarExtra` popover (`SessionControllerScenes.swift:11-317`) is not ported because the floating session controller shows the same live state.
- **Icon:** v2's `Oatmeal_menubar` template PNG (24, 48 and 72 px at 1x, 2x, 3x), drawn at 18x18 pt. It replaces the existing drawn bar glyph (`StatusItemController.swift:106-131`). A meeting adds a filled template dot at the lower right. Attention keeps the existing 40% alpha. Dictation does not animate the icon, because the pill shows it.
- **Menu:** status line (disabled); Start Meeting or Stop Meeting; Start Hands-Free Dictation; Paste Last Transcript; Pause Detection for 1 Hour ([PRD 04](04-meeting-detection.md) rule 10); separator; Open Oatmeal; Microphone submenu; separator; Settings… ⌘,; About Oatmeal; Quit Oatmeal ⌘Q. The existing Transcription submenu moves to Settings.
- **Status line copy:** "Ready. Hold Right Option to dictate." / "Recording “<title>” · 12:04" / "Writing notes…" / "Microphone access needed".
- **Quit while recording:** alert "Quit Oatmeal?" with "The meeting stops and is saved." Buttons: "Stop and Quit", "Cancel".
- **Pass:** start a meeting, and the dot appears. Stop it, and the dot clears. With the system in Dark mode, the icon still tints white.

### Dictation pill HUD
- **Restyles** `App/Sources/HUD/PillView.swift`, `PillHUDController.swift` and `WaveformView.swift`. Only colors, fonts, copy and accessibility labels change.
- **Timing and geometry stay** as coded and specified in `docs/design/experience.md` §1. Panel 600x96, bottom-center of the focused window's screen, 16 pt up. Pill height 48. Widths: listening 200, locked 268, processing 132, slow 220. Slow state after `TimeoutPolicy.slowStateUI` = 3 s. Appears on key-down within one frame. Error shake 250 ms. Success dwell about 700 ms. Esc always cancels.
- **Waveform:** keep the existing `WaveformView`. It is driven by `PillModel.level` with fast-attack, slow-release smoothing and a Reduce Motion fallback. `OMWaveform` is a sine loop with no audio input, so it is dropped. Live bars use `ring`. The processing sweep uses [`ring`, `oat`, `honey`, `sage2`].
- **Surface:** Liquid Glass stays. The pre-macOS 26 fallback branches in `gtGlassCapsule` are deleted, because the minimum is macOS 26. Text uses `ink` and `ink2`. The stop button is an `ink` circle with a `paper` square. The success check is `sage2`. The error chip is glass tinted `ember` at 16%, with an `ember` icon and `ink` text.
- **Copy:** idle hover "Dictate". Slow state "Still working…". [PRD 01](01-dictation.md) R2 adds a partial-text state, set in `body` and `ink`.
- **Pass:** checklist rows H1 to H6 in R9. The restyle PR passes the R4 diff check.

### Meeting prompt window
- **Modelled on** `SessionControllerScenes.swift:1033-1281` and its copy in `MeetingDetectionState.swift:172-235`. Detection logic is [PRD 04](04-meeting-detection.md).
- **Layout:** a non-activating panel at the top-right of the active screen. Content is 360 pt wide (v2 scene default 340x184 at `OatmealApp.swift:34-43`, view frame 360 at `SessionControllerScenes.swift:1067`). Rows: leaf mark, "Oatmeal" and an age label ("now", "12s", "3m"); headline in `sectionTitle`; context line with the title in `body` medium and " · <source>"; hairline; action row. There is no event chooser ([PRD 04](04-meeting-detection.md) Non-goals).
- **Surface:** v2 hard-codes a dark surface and cream text (`SessionControllerScenes.swift:1050-1054`). The port sets the panel's appearance to `.darkAqua`, so the same `Color.om` tokens resolve to the kept dark values. This is the only use of dark values.
- **Headlines:** "Huddle detected" for Slack. "Call detected" for FaceTime and WhatsApp. "Meeting detected" for anything else. "Meeting starting" for a calendar prompt, with the event title in the context line. The first three follow Granola's documented labels [V, brief].
- **Buttons:** "Start Oatmeal" and "Not now", with the EN | PT meeting language switch on the left of the row ([PRD 02](02-meeting-capture.md) R18). Start begins the meeting in the switch's language; Not now drops the choice.
- **Removed:** the countdown bar and the "Auto-starts" label (brief decision 9).
- **States:** shown and dismissed. A call that ends closes the prompt and stops a linked recording ([PRD 04](04-meeting-detection.md) rule 4), so there is no end prompt. An error starting capture is shown in the floating session controller, not here.
- **Pass:** type in TextEdit while the prompt appears. Keystrokes keep landing in TextEdit. No timer appears, and nothing records until the click.

### Floating session controller
- **Modelled on** `FloatingSessionControllerView` (`SessionControllerScenes.swift:416-1031`), at v2's 376x248 default (`OatmealApp.swift:24-32`). The Scratchpad tab, mic picker and stop warning are dropped. Typed notes live in the main window.
- **Layout:** a floating non-activating panel with `card` fill, `lg` radius and a `line` border. Header: eyebrow "Recording" or "Wrapping up", the title in `sectionTitle`, and an elapsed chip (`meta`, monospaced digits). Collapse and close buttons sit on the right. Two level rows follow: "Me" in `ring` and "Them" in `sage2`. Each row has a `WaveformView` fed by that channel's real level, from `AudioEngine` for Me and `SystemAudioCapture` for Them. The action row has "Stop" (destructive) and "Open note" (secondary), and while recording the EN | PT meeting language switch on its left ([PRD 02](02-meeting-capture.md) R18). Collapsed, it shows only the dot, timer and Stop.
- **States:** recording; finalizing ("Oatmeal is finishing this note locally."); failed (the error text and "Retry"); and the Them warning banner from [PRD 02](02-meeting-capture.md) R7, with its exact copy and buttons.
- **Pass:** play a known clip and speak. Both rows move independently. Mute the clip, and only Me moves.

### Main window
- **Modelled on** `OatmealRootView.swift`: split view at 88-99, sidebar at 131-212, list at 288-330, page head at 376-415, toolbar at 433-493, empty state at 501-511, and `MeetingDetailView` at 709-1411. Default size 1280x800, minimum 1120x720 (`OatmealApp.swift:13-21`).
- **Structure:** v2 is two columns plus push navigation, not three side-by-side columns. The sidebar (220 to 280 pt, `paper2`) sits beside the detail column. The detail column shows the meeting list, and opening a meeting pushes the note workspace in its place. Three columns would need about 1320 pt (sidebar 240 + list 320 + workspace 760 [ME]), more than the 1120 minimum. The port keeps push navigation.
- **Sidebar:** leaf and "Oatmeal" lockup. Library rows: "All meetings", "Today", "Unreviewed" (no enhanced note, or decisions and action items awaiting review). Then a "Coming up" eyebrow with today's remaining calendar events of 2+ attendees, hidden without Calendar access. Clicking one starts a meeting linked to that event. Then "Dictations" (the existing `HistoryPane`). Footer: lock glyph and "N meetings · on this Mac".
- **Meeting list:** toolbar with the primary "New meeting" button. M6 adds the search field at v2's position, left of the button, max 420 pt, with placeholder "Search transcripts, people, notes…" and `OMKbd("⌘K")`. M5 renders no search field. Page head: "Library" eyebrow, the filter name in serif 48, and the meta line "N meetings · Xh Ym recorded". Rows use `MeetingRow` grouped under day eyebrows, with `LivePill` on a recording meeting. Empty state: "No meetings yet" / "Start a new meeting, or Oatmeal will offer when your next call starts."
- **Note workspace:** sub-toolbar on `paper2` with back chevron, recording chip, title, attendees, "Enhance notes", "Copy note", and a "…" menu holding "Delete meeting". Below are two columns: transcript at 360 pt, then notes filling the rest (`OatmealRootView.swift:738-747`).
- **Transcript column:** eyebrow "Transcript". Rows show a mono timestamp (44 pt), the speaker label "Me" in `ring` or "Them" in `sage2`, and text in `body`. Volatile text is `ink3` italic, and final text is `ink` ([PRD 02](02-meeting-capture.md) R10). While live, "transcribing locally…" follows the lines. With no lines, live or not, the empty copy wins: "No transcript yet." / "Once audio is captured, Oatmeal transcribes locally and lines appear here." ([owner decision 43](README.md#decisions-needed-from-the-owner)).
- **Notes column:** eyebrow "Notes". The editor takes typed notes in `bodyParagraph` `ink`. In the enhanced note, user text is `ink` and AI text is `ink3`; editing an AI line turns it `ink` ([PRD 03](03-meeting-notes.md) R15). Processing: "Writing notes…". Failed: "Couldn't write notes: <reason>. Your notes and transcript are saved." with "Retry". No provider: "Enhanced notes need an AI provider." with "Open Settings". Decisions and action items awaiting review show a "Review N items" button under the status line, which scrolls to the first one.
- **Pass:** the R9 checklist rows M1 to M6, and the keyboard walk in Accessibility.

### Settings
- **Restyles** the existing sidebar window (`App/Sources/Windows/SettingsWindow.swift:35-107`, 880x580, 210 pt sidebar). Pane icon tints come from tokens, not `NSColor.system*` (lines 101-106).
- **General:** launch at login, dictation hotkey (Right Option default, F5 selectable), optional second key for the other language ([PRD 01](01-dictation.md) R7, R14), double-tap lock, idle pill (Always or While dictating), diagnostics log.
- **Dictation:** language (en-US, pt-BR, from the engine's supported locales), engine, microphone, sounds. The cloud engine is labelled as sending audio and is off by default.
- **Dictionary:** The existing `DictionaryView`, restyled.
- **Meetings:** "Offer to start when another app uses the microphone"; "Offer to start before calendar events with 2+ attendees"; per-app toggles and prompt lead time ([PRD 04](04-meeting-detection.md) R10); Calendar access status; "Keep meeting audio" (default off, [PRD 02](02-meeting-capture.md) R13).
- **AI providers:** provider (None, OpenAI, Anthropic, Gemini, Ollama), key field in `meta` stored in Keychain, model, Ollama URL, and a "Test" button. Copy: "Text leaves this Mac only when a provider is selected."
- **Privacy & Storage:** The existing retention controls and "What leaves your Mac".
- **About:** app icon, "Oatmeal", version, and "Open source under the Apache License 2.0." A "Third-party notices" button opens the bundled `THIRD_PARTY_NOTICES.md`. Upstream ships no `NOTICE` file, and the Google disclaimer is dropped ([architecture doc section 11](../design/oatmeal-architecture.md#11-migration-m0)).
- **Pass:** each pane renders with Oatmeal fonts. The About pane opens the notices file.

### Onboarding
- **Layout:** v2's two panes (`oatmeal_v2:Sources/OatmealApp/Onboarding/OnboardingRootView.swift:17-74`). The brand pane on `paper2` holds the leaf, a 220 pt bowl, and a two-line headline in `title` with an italic second line. The content pane has a footer with step dashes, "Skip for now" and a primary continue button (lines 246-282). The window grows from the existing 640x560 (`OnboardingWindow.swift:33`) to 880x600 [ME]. The existing Back button and ⌘[ stay.
- **Steps:** The existing `apiKey` step is removed (`OnboardingWindow.swift:80`).
  1. Welcome: "Welcome / to Oatmeal." Body: "Hold a key to dictate anywhere. When a call starts, Oatmeal offers to take notes. Speech is transcribed on this Mac." Button: "Get started".
  2. Microphone: The existing S3 with a live level meter. Button "Allow microphone". Required to continue.
  3. Accessibility: The existing S4 with 1 s polling and the relaunch hint.
  4. System audio: there is no pre-check API, so this runs `SystemAudioProbe` ([architecture doc section 5.7](../design/oatmeal-architecture.md#57-system-audio-permission)). "Allow system audio" starts a 2 s capture [ME] to raise the TCC prompt, while Oatmeal plays a short sound. Non-zero Them samples show "Heard system audio". All-zero samples show "Nothing heard. Allow Oatmeal under System Settings > Privacy & Security > Screen & System Audio Recording." with "Open System Settings" and "Try again". Skippable.
  5. Calendar (optional): "See which meeting you're in." Button "Allow calendar", plus "Skip".
  6. Dictation key: The existing `globeKey` (shown only for fn) and `howTo`.
  7. Try it: The existing `tryIt` with the real pill.
  8. Done: "All set. / Serve warm." A visible "Start Oatmeal at login" checkbox, and "Start dictating".
- **Pass:** on a fresh user account, the four permission prompts appear in order. Skipping steps 4 and 5 still reaches Done.

### Dictations (History)
- **Restyles** `HistoryPane` (`App/Sources/Windows/HistoryWindow.swift:23`), hosted in the main window sidebar. The stats header, search, day groups, "Needs attention" banner, Cleaned/Raw toggle, Retry and Delete stay.
- **Copy:** search placeholder "Search your dictations". Empty state "Nothing here yet" / "Hold <key> and say hello."
- **States:** normal; failed row with "Retry Transcription"; "Audio removed by retention policy".
- **Pass:** a failed dictation shows in the banner, and Retry succeeds.

## Requirements

- **R1. Token port (M2).** `DesignSystem` holds the files marked as-is or adapted in the inventory. The earlier token enums and the Google Sans files are gone. `GTFont.variable` moves into `DesignSystem` under an Oatmeal name. Pass: `grep -rnE 'GTFont|GoogleSans|gBlue|brandQuad' App OatmealCore/Sources` prints nothing.
- **R2. Fonts load.** The four font files and three `OFL.txt` files ship in the package bundle. Pass: `DesignSystemTests.testBundledFontsRegister` registers them and asserts `NSFont(name:size:)` is non-nil for each PostScript name. At launch, `FontLoader` logs each name that fails to `Log.ui.error`.
- **R3. Token lint.** `scripts/lint-design-tokens.sh` runs first in `scripts/test.sh`. Pass: it exits 0 on the M5 tree. Adding `Color(red: 1, green: 0, blue: 0)` to any app file makes it exit 1 and print the file and line. The tree had 20 hits on 2026-10-22.

  ```sh
  #!/bin/sh
  # Screens style through DesignSystem tokens; raw colors and fonts live only there.
  set -eu
  cd "$(dirname "$0")/.."
  raw='(^|[^A-Za-z0-9_])Color\(|\.foregroundColor\(\.|Font\.system\(|\.font\(\.system\(|Font\.custom\(|\.custom\("|Color\.(black|white|red|green|blue|gray|orange|yellow|pink|purple)\b'
  lowContrastText='foregroundStyle\(Color\.om\.(ink4|oat|honey|recDot)\b'
  emptyAction='OMButton\([^)]*\) *\{ *\}'
  # ponytail: grep misses shorthand like .black in shadow(color:); side-by-side review catches those.
  if grep -rnE --include='*.swift' --exclude-dir=DesignSystem "$raw|$lowContrastText|$emptyAction" App/Sources; then
    echo "lint-design-tokens: raw style, low-contrast text or empty button action outside DesignSystem" >&2
    exit 1
  fi
  ```
- **R4. HUD behavior unchanged.** The restyle PR changes no timing or geometry. Pass: `git diff main...HEAD -- App/Sources/DictationController.swift OatmealCore/Sources/Transcription/TimeoutPolicy.swift` is empty on that PR. Its `PillView.swift` diff changes no `width:`, `height:`, spring or duration literal. Checked by reading the diff.
- **R5. Light only.** `NSApp.appearance` is `.aqua`. Only the prompt panel sets `.darkAqua`. Pass: with the system in Dark mode, every window shows `paper` surfaces.
- **R6. Panels do not steal focus.** The pill, prompt and session controller are non-activating `NSPanel`s. Pass: the prompt check under Screens.
- **R7. No fake UI.** No countdown, no empty button action, no decorative waveform, no search field before M6. Pass: R3 lint plus checklist row X1.
- **R8. Notices.** About shows the Apache line and opens the notices. `THIRD_PARTY_NOTICES.md` lists the three fonts with copyright and license path. Pass: `grep -c 'SIL Open Font License' THIRD_PARTY_NOTICES.md` prints 3.
- **R9. Side-by-side review.** The owner runs v2 and Oatmeal at the same window size and fills a checklist in the M5 PR description. Rows: H1 pill idle, H2 listening, H3 locked, H4 processing, H5 success, H6 error. P1 prompt, C1 controller. M1 sidebar, M2 list, M3 empty state, M4 workspace while recording, M5 transcript, M6 notes. S1 settings, O1 onboarding, X1 no fake UI. Each row checks palette, type role, spacing, radius and copy. Pass: every row is ticked or has a linked issue.

## Accessibility

macOS has no Dynamic Type, so contrast is fixed by the tokens. WCAG AA requires 4.5:1 for body text and 3:1 for large text (18 pt, or 14 pt bold). Ratios below are computed from the hex values with the WCAG relative-luminance formula [ME].

| Text on surface | paper | paper2 | card | Body text AA |
|---|---|---|---|---|
| ink | 14.07 | 13.09 | 15.06 | pass |
| ink2 | 9.41 | 8.75 | 10.07 | pass |
| ink3 | 4.56 | 4.25 | 4.89 | pass on paper and card, fail on paper2 |
| ink4 | 2.90 | 2.70 | 3.10 | fail |
| oat | 2.23 | 2.07 | 2.39 | fail |
| oat2 | 3.08 | 2.87 | 3.30 | fail |
| ring (Me) | 4.91 | 4.56 | 5.25 | pass |
| sage2 (Them) | 4.72 | 4.39 | 5.05 | pass |
| ember | 4.52 | 4.21 | 4.84 | pass on paper and card |
| recDot | 3.68 | 3.42 | 3.94 | fail |

- Ink on paper passes at 14.07. Oat on paper fails at 2.23, so `oat` is fill-only.
- `ink4`, `oat`, `oat2`, `honey` and `recDot` are never text colors (R3 lint). The recording chip text moves from `recDot` to `ember`.
- On `paper2` surfaces (sidebar, sub-toolbars), muted text uses `ink2`, not `ink3`.
- Dark prompt: dark `ink` on dark `paper` is 14.62, and dark `ink3` is 5.53. Both pass.
- **Keyboard:** the meeting list is a SwiftUI `List(selection:)`, so ↑ and ↓ move and Return opens. v2's `LazyVStack` of buttons has no arrow navigation. Tab moves sidebar, then list or workspace. ⌘[ and Esc go back. ⌘N starts a meeting. Pass: a keyboard-only walk from launch to reading a transcript.
- **VoiceOver for the pill:** "Oatmeal dictation, ready", "Listening", "Listening, hands-free locked", "Processing", "Inserted N words", "Error, <message>". State changes post an announcement. Stop keeps "Stop dictation and insert text".
- **VoiceOver for the prompt:** on appear, it announces the headline and context line. The buttons use their visible titles. The same action is in the menu (Start Meeting), because a non-activating panel is hard to reach with VoiceOver.
- Reduce Motion keeps the existing fallbacks and `OMRecDot`'s static dot.

## Risks and open questions

Recommended defaults are in bold.

1. **Earcons.** The existing earcons are original works generated by `scripts/generate-earcons.py` under Apache 2.0 (`THIRD_PARTY_NOTICES.md`, Sounds). **Keep them.**
2. **App icon.** The bowl carries a baked-in "TM" glyph (`oatmeal_v2:Oatmeal_image2.png`), and its detail may not read at 16 px. **Use the bowl, re-exported without "TM", and check it at 16 and 32 px in Finder. The leaf stays for the menu bar and in-app lockups.**
3. **Two different leaves.** The menu bar PNG is a multi-leaf sprig. `OatLeafShape` is a single veined teardrop. v2's PRD claimed they match to the pixel (`oatmeal_v2:docs/prd-oatmeal-design-system.md:106`). **Keep both, and decide at the R9 review.**
4. **13-inch displays.** A 13.3-inch Air defaults to 1440x900 pt and a 13.6-inch Air to 1470x956 pt (unverified). **Keep v2's 1120x720 minimum.** The main window then fits after the menu bar and Dock (ME). Settings stays 880x580, and onboarding is 880x600.
5. **Dark prompt under a light-only rule.** **Keep v2's dark prompt through `.darkAqua`.** The alternative is a `card` prompt that matches everything else.
6. **Red recording dot in the menu bar.** v2's PRD wanted a pulsing red dot. A colored image breaks template tinting, and macOS already shows its own mic indicator. **Use a template dot.**
7. **Variable-font weights.** Whether `.weight()` on a `Font.custom` variable font picks the right instance is unverified. **Set `wght` through `GTFont.variable`**, and let R2 catch a font that fails to load.
8. **v2 may not build** on Xcode 26.1.1 for the side-by-side review (unverified). **Try it first. If it fails, review against v2's SwiftUI previews of the `DesignSystem` files.**
9. **Glass legibility.** Pill text over Liquid Glass has no fixed background, so its contrast cannot be computed. **Keep the existing Reduce Transparency fallback to a solid `card` surface.**
