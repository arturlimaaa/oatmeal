# PRD 04: Meeting detection (M4)

> Written on 2026-10-22, before this work. The problem section describes the code on that date, not the app today. File paths and line numbers have moved since.

Owner: Artur. Date: 2026-10-22. Milestone: M4. Modules: `MeetingDetection`, `Calendar`, `MeetingSession` (consumer). Depends on [PRD 02](02-meeting-capture.md) (M2) for capture.

## Problem

Users forget to press Start, and the opening minutes of a meeting are lost.

v2 detected meetings but had three faults:

- **It treated focus as a call.** Bringing Zoom, Teams, or Slack to the front raised a prompt (`oatmeal_v2:Sources/OatmealApp/NativeMeetingDetectionService.swift:134-174`).
- **It read screen content.** It read browser tab URLs through AppleScript and window titles through Accessibility (`oatmeal_v2:Sources/OatmealApp/BrowserMeetingDetectionService.swift:345-422`).
- **It could start recording without a click.** A high-confidence detection auto-started capture (`oatmeal_v2:Sources/OatmealApp/AppViewModel.swift:385,1513-1528`). The prompt showed an "Auto-starts" countdown that its own comment calls decorative (`oatmeal_v2:Sources/OatmealApp/SessionControllerScenes.swift:1139-1160`).

Decision 9 of the brief forbids auto-recording. The no-placeholder rule forbids decorative state.

## Goals

- When another app takes the mic for a call, a prompt offers to start a meeting within the latency target.
- A call that starts near a calendar event takes that event's name and link.
- A dismissed prompt does not come back for the same call.
- When the call ends, the prompt closes. A recording linked to that call stops.
- The decision logic is a pure function. Recorded signal traces test it.

## Non-goals

- Auto-record. Only a click on Start starts a meeting.
- Reading screen content: window titles, Accessibility trees, or OCR.
- A browser extension.
- Choosing between several matching calendar events in the prompt. v2 had a chooser (`oatmeal_v2:Sources/OatmealApp/MeetingCandidateResolver.swift:52-65`). M4 picks one event by rule (R5).
- Restoring prompt state after relaunch. v2 persisted it (`oatmeal_v2:Tests/OatmealUITests/MeetingDetectionLifecycleTests.swift:41,65`). M4 re-derives everything from live signals.

## Signals

| Signal | API | Permission | Known failure |
|---|---|---|---|
| Mic held by another process | Process list from `kAudioHardwarePropertyProcessObjectList`. For each process: `kAudioProcessPropertyPID`, `kAudioProcessPropertyBundleID`, `kAudioProcessPropertyIsRunningInput`, with property listeners and no polling. Fallback: `kAudioDevicePropertyDeviceIsRunningSomewhere` on the default input, ported from `BrowserMeetingDetectionService.swift:248-298`. | None known (unverified) | Bluetooth mics may not report [S]. A mid-stream mic switch returns the output device id [S]. Browsers and FaceTime may hold the mic from a helper or daemon process (unverified, see Risks). Oatmeal's own PID must be removed, because dictation and meeting capture both hold the mic. |
| Running and frontmost apps | `NSWorkspace.shared.runningApplications`, plus launch, terminate, and activate notifications | None | Running is not the same as in a call. This signal only names the mic holder and gates per-app settings. It never triggers a prompt alone. |
| Calendar events | EventKit `requestFullAccessToEvents`, `predicateForEvents`, `EKEventStoreChanged` (port `oatmeal_v2:Sources/OatmealApp/CalendarAccessService.swift:36-70`) | Calendar (full access) | EventKit sees only accounts added to macOS Calendar. Some sources omit attendees. Declined, all-day, and focus blocks must be filtered (port `CalendarAccessService.swift:108-136,169-202`). |
| Browser tab URL (optional, later) | AppleScript to the browser (`BrowserMeetingDetectionService.swift:373-422`) | Automation, per browser. Denial is error -1743 (`:408`). | Each browser asks separately. Firefox is not scriptable (`:42-47`). Not in M4. |

Known meeting apps and the prompt headline each one gets. Ids marked V were read from installed apps' Info.plist on 2026-10-22. Ids marked U still need checking with `defaults read <app>/Contents/Info CFBundleIdentifier`.

| App | Bundle id | Headline |
|---|---|---|
| Zoom | `us.zoom.xos` (V) | Meeting detected |
| Microsoft Teams | `com.microsoft.teams2`, `com.microsoft.teams` (U, from v2 `NativeMeetingDetectionService.swift:76-77`) | Meeting detected |
| Slack | `com.tinyspeck.slackmacgap` (V) | Huddle detected |
| FaceTime | `com.apple.FaceTime` (V) | Call detected |
| WhatsApp | `net.whatsapp.WhatsApp` (V) | Call detected |
| Webex | `Cisco-Systems.Spark` (U) | Meeting detected |
| Discord | `com.hnc.Discord` (U) | Call detected |
| Browsers | `com.apple.Safari` (V), `com.google.Chrome` (V), `com.google.Chrome.canary`, `company.thebrowser.Browser`, `org.mozilla.firefox`, `com.microsoft.edgemac`, `com.brave.Browser`, `com.operasoftware.Opera` (U, from v2 `BrowserMeetingDetectionService.swift:17-66`) | Meeting detected |

The headlines follow Granola's wording [V, brief]: "Huddle detected" for Slack, "Call detected" for FaceTime and WhatsApp, "Meeting detected" for everything else. A calendar-only prompt uses "Meeting starting", which is Oatmeal's own wording.

## Decision function

`MeetingDetection.decide(state, snapshot) -> (state, decision)` is pure. The live service and the trace test both fold it over a stream of snapshots, so the same code runs in both.

`decision` is one of:

- `none`
- `prompt(kind, title, linkedEvent)`, where `kind` is `meeting`, `huddle`, `call`, or `upcoming`
- `stop`

`stop` means "the call ended". It closes an open prompt. If a recording is linked to that call, it also tells `MeetingSession` to stop. Auto-stop is allowed. Only auto-start is forbidden.

Rules, in order. Every threshold is a proposal (ME), tuned against traces:

1. **Filter holders.** Remove Oatmeal's PID and apps disabled in Settings.
2. **Call start.** A holder that has held the mic for at least 3 s starts a call. This hold time ignores mic probes at app launch and device checks.
3. **Call end.** A call ends when its holder has released the mic for at least N = 10 s. A shorter release, such as an AirPods A2DP to HFP switch, continues the same call. Two calls separated by less than N merge into one. That is the accepted cost of handling the back-to-back trap.
4. **Recording in progress.** No prompt is raised. If the linked call ends, emit `stop`. A recording that has no linked call links to the first call that is active or starts afterwards. No decision is emitted for that.
5. **Calendar link.** A call links to an event when all of these hold:
   - the event has 2 or more participants, counting the organizer as v2 does (`CalendarAccessService.swift:108-136`);
   - the user has not declined it;
   - it is not all-day;
   - the call starts within `[event.start - leadTime, event.start + 15 min]` [V, Granola 15 min].

   If several events match, take the one whose start is closest to the call start. Break ties with the earlier event. The call takes the event's title.
6. **Known app or browser holds the mic.** Emit `prompt(kind by app, event title or "Untitled meeting", event)`.
7. **Unknown app holds the mic.** With a calendar link, emit `prompt(meeting, event title, event)`. Without one, emit `none`. This keeps Voice Memos, QuickTime, Siri, and other dictation apps from prompting.
8. **Calendar only.** At `event.start - leadTime`, an eligible event emits `prompt(upcoming, event title, event)`, but only when no call is active and nothing is recording. The default lead time is 1 min [V, Granola]. If no call has started by `event.start + 15 min`, emit `stop` to close the prompt. A later call that links to the same event reuses the open prompt.
9. **Dismiss is a cooldown.** Dismissing suppresses prompts for that call key until the call ends. The key is the holder bundle id plus the call start, or the event id for linked or calendar prompts. Dismissing an event's prompt also suppresses a call that later links to that event.
10. **Snooze.** "Pause detection for 1 hour" in the menu bar suppresses every prompt until it expires. `stop` decisions still flow.
11. **Detection off.** Nothing is emitted when detection is off in Settings. Calendar off or a missing Calendar grant disables only rules 5 and 8.

## Prompt window

- It is an `NSPanel` with `.nonactivatingPanel`, at floating level, top-right under the menu bar. It never becomes key, so focus stays in the call app. v2 used a SwiftUI `Window` (`oatmeal_v2:Sources/OatmealApp/OatmealApp.swift:34-43`). Whether opening that window activates the app is unverified, so it is not reused.
- It shows the headline, the title, the source app name, and two buttons: "Start Oatmeal" (start) and "Not now" (dismiss). Copy and styling are in [PRD 05](05-design-system-and-screens.md). There is no countdown and no auto-start.
- Start calls `MeetingSession.start(title:, linkedEvent:)`, links the call, and closes the panel.
- A `stop` decision closes the panel.
- One prompt shows at a time. A new prompt replaces an open one only after the open one's call has ended.
- M4 renders it plain at v2's 340x184 size (`OatmealApp.swift:42`). M5 restyles it.

## Requirements

- **R1. Pure decision function.** `MeetingDetection.decide` has no clock, I/O, or globals. Time comes from snapshots. Pass: it compiles in `OatmealCore` with no imports beyond Foundation, and `MeetingDetectionTraceTests` runs without permissions.
- **R2. Trace format.** A trace is JSON Lines, one object per line, in time order. Each snapshot line looks like this:

  ```
  {"t":"2026-10-22T14:00:03.120Z","type":"snapshot","ownPID":501,
   "micHolders":[{"pid":812,"bundleID":"us.zoom.xos"}],
   "inputRunningSomewhere":true,"inputTransport":"built-in",
   "running":["us.zoom.xos"],"frontmost":"us.zoom.xos",
   "events":[{"id":"e1","title":"<event-1>","start":"…","end":"…","participants":3,"declined":false,"allDay":false}],
   "session":{"state":"idle","linkedCall":null},
   "settings":{"enabled":true,"calendar":true,"leadTimeSec":60,"disabledApps":[]}}
  ```

  User actions are lines of their own: `{"t":"…","type":"action","action":"start"|"dismiss"|"snooze"}`. Each trace `<name>.jsonl` has a sibling `<name>.expected.jsonl` listing every non-`none` decision as `{"t":…,"decision":{…}}`. Pass: `MeetingDetectionTraceTests` folds `decide` over each trace and compares the whole decision array with the expected file, so a failure shows the full diff.
- **R3. Recorded traces.** These live in `OatmealCore/Tests/Fixtures/detection-traces/` and are recorded on real hardware. In the six recorded files, unrelated apps are removed from `running`, and an unrelated `frontmost` app reads `com.apple.finder`:

  | Trace | Expected |
  |---|---|
  | `zoom-call` | one `prompt(meeting)`; `stop` after leaving |
  | `meet-chrome` | one `prompt(meeting)` from the browser holder; `stop` after leaving |
  | `slack-huddle` | `prompt(huddle)`; `stop` |
  | `facetime` | `prompt(call)`; `stop` |
  | `zoom-back-to-back` | gap under N: one prompt, one `stop`; gap of N or more: two prompts |
  | `bluetooth-headset-call` | as `zoom-call`, or `none` if the BT mic does not report. The recording decides which, and the result is written into this PRD. |
  | `own-dictation` | `none` throughout |
  | `voice-memos` | `none` throughout |

  Pass: all eight traces are committed and green.
- **R4. Trace recorder.** A debug menu item, "Record detection trace", writes live snapshots to `~/Library/Application Support/Oatmeal/traces/`. Before a trace is committed, every event title becomes `<event-N>`, because titles are personal. Pass: recording `zoom-call` with this tool yields a file that R2's parser accepts.
- **R5. Calendar rules.** These are unit cases in `MeetingDetectionDecisionTests`:
  - link inside the window;
  - no link at `start + 15 min + 1 s`;
  - no link for 1 participant, a declined event, or an all-day event;
  - the closest of two candidates wins;
  - a calendar-only prompt at the lead time.

  Pass: all cases green.
- **R6. Cooldown and snooze.** These are also unit cases:
  - a dismissed call never re-prompts while the mic is held, including across a release shorter than N;
  - dismissing an event suppresses its linked call;
  - snooze suppresses prompts but not `stop`.

  Pass: all cases green. This ports the intent of `oatmeal_v2:Tests/OatmealUITests/MeetingDetectionLifecycleTests.swift:9`.
- **R7. Own process excluded.** Oatmeal's dictation and meeting capture never produce a prompt. Pass: the `own-dictation` trace, plus a unit case with Oatmeal recording and no other holder.
- **R8. Never auto-starts.** No code path outside the Start button handler calls `MeetingSession.start`. Pass: a grep check run in the test script, plus a unit case asserting that `decide` never emits a start.
- **R9. Prompt does not steal focus.** Pass: manual step D-2. Type in a Zoom chat box while a prompt appears; keystrokes keep landing in Zoom.
- **R10. Settings.** The detection settings are:
  - a master on/off;
  - one toggle per row of the known-app table, with Browsers as one toggle;
  - Calendar on/off;
  - prompt lead time of 0, 1, 2, or 5 min, default 1.

  Pass: `DetectionSettingsTests` checks that each disabled app yields `none`, and that Calendar off disables rules 5 and 8. This ports `oatmeal_v2:Tests/OatmealUITests/DetectionSettingsTests.swift:9,30`.
- **R11. Latency and cost (proposals, ME).** The prompt appears within 4 s of the mic being taken (3 s hold plus 1 s). Idle detection uses at most 0.5% of one core averaged over 10 min, because it runs on listeners and does not poll. v2 polled every 1.5 s (`BrowserMeetingDetectionService.swift:197`). Pass: manual steps D-1 and D-6.

## Manual matrix

| Step | Action | Pass |
|---|---|---|
| D-1 | Join a Zoom call with a calendar event (3 attendees) | "Meeting detected" with the event title within 4 s; Start records; leaving stops it |
| D-2 | Type in Zoom chat while the prompt appears | focus stays in Zoom |
| D-3 | Google Meet in Chrome, no calendar event | "Meeting detected", "Untitled meeting"; "Not now"; no re-prompt during the call |
| D-4 | Slack huddle | "Huddle detected" |
| D-5 | FaceTime call | "Call detected", or record the attribution failure under Risks |
| D-6 | Same Zoom call with a Bluetooth headset (AirPods) | prompt appears, or record that the BT mic does not report |
| D-7 | Hold-to-dictate into TextEdit, then record a Voice Memo | no prompt |
| D-8 | Two Zoom calls with a 5 s gap, then with a 30 s gap | one meeting, then two prompts |

## What v2 does and what to port

| v2 code | Port? |
|---|---|
| Bundle id tables (`NativeMeetingDetectionService.swift:74-79`, `BrowserMeetingDetectionService.swift:17-66`) | Port as the known-app table, extended |
| Device-level `IsRunningSomewhere` (`BrowserMeetingDetectionService.swift:248-298`) | Port as the fallback signal |
| EventKit mapping, participants, kinds, attendance (`CalendarAccessService.swift:87-202`) | Port into `Calendar` |
| Prompt and dismissal flag (`AppViewModel.swift:371,402,410`) | Replace with rule 9 in the pure function |
| Calendar scoring with 20 min lead and 10 min lag (`MeetingCandidateResolver.swift:19-21,78-106`) | Drop for the 15 min rule (R5) |
| Activation-as-call (`NativeMeetingDetectionService.swift:134-174`), passive suggestion on system audio (`BrowserMeetingDetectionService.swift:633-641`) | Drop |
| AppleScript tab URL and AX window title (`BrowserMeetingDetectionService.swift:345-422`) | Drop. The URL may return later as the optional signal. |
| Auto-start (`AppViewModel.swift:1513-1528`) and countdown (`SessionControllerScenes.swift:1139-1160`) | Delete. They violate decision 9. |
| Test intents: active recording suppresses detection (`NativeMeetingDetectionTests.swift:132`, `BrowserMeetingDetectionTests.swift:284`) | Port as unit cases for rule 4 |

## Risks

- **Process attribution is unverified.** Chrome may hold the mic from a helper process, Safari from a WebKit process, and FaceTime from a system daemon. The bundle id reported may then not match the table. The recorded traces show the real ids. The table maps observed ids to apps, and nothing is guessed.
- **Zoom may keep the mic between calls** [V, Granola's back-to-back trap]. When it does, the call never ends, so no `stop` and no second prompt. [PRD 02](02-meeting-capture.md)'s manual stop and 15-minute silence stop bound the damage.
- **Bluetooth mics may not report running** [S]. Then only the calendar prompt fires. The `bluetooth-headset-call` trace decides whether this needs more work.
- **Calendar-only prompts may fire when the user skips a meeting.** Rule 8 closes them 15 min after the event starts.
- **The Calendar permission can be revoked at any time.** Rules 5 and 8 are disabled silently, and Settings shows the missing grant.

## Open questions (recommended default in bold)

1. Prompt for an unknown app holding the mic with no calendar match? **No** (rule 7). Revisit if the traces show missed calls.
2. Should N be 10 s? **Yes**, until `zoom-back-to-back` and `bluetooth-headset-call` say otherwise.
3. Auto-stop a manually started recording when its linked call ends? **Yes**, matching Granola [V].
4. Should dismissing a calendar prompt suppress the call that links to it? **Yes** (rule 9).
5. Add the browser URL signal for Meet? **Not in M4.** Add it only if `meet-chrome` fails on attribution.
6. Persist dismissals across relaunch? **No.** A relaunch during a call may re-prompt once.
