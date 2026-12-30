<!-- Modified by Artur Lima for Oatmeal, 2026. -->
# Privacy

## The promise

Dictation and meetings are transcribed on your Mac by default. Nothing leaves it
unless you turn on one of the opt-ins below, and then it goes only to the service
you picked, with your own key. There is no middleman server, no account, no
analytics, no telemetry. The code is open, so verify all of this.

## What leaves your machine (the complete list)

1. **Dictation audio, only with the cloud engine.** Settings → Dictation → Engine
   is "Apple, on this Mac" by default. If you pick "Cloud (Gemini)", the audio of
   each dictation (FLAC) goes to Google's Gemini API at
   `generativelanguage.googleapis.com`, or to the endpoint set in Settings →
   Advanced. Your dictionary terms ride along to bias what the model hears: only
   the correct spellings, never the misspellings you record. Oatmeal never switches
   engines for you, but a recording is transcribed by whichever engine is selected
   when it runs. Queued and failed-to-send recordings retry without a click: at
   launch, when the network returns, and when a speech model finishes installing.
   The last recording interrupted by a crash is transcribed at launch. A dictation
   waiting for its on-device speech model is queued, not failed. So a recording
   queued on-device goes to Gemini if you switch to Cloud before it runs, and so
   does one you Retry from History while Cloud is selected.
2. **Dictation text, only with the cloud engine and "Match tone to the app you're
   in"** (Settings → Dictation, off by default, unavailable on-device). A second
   request sends the transcript, the formatting rules, a tone hint for the
   frontmost app's category (e.g. chat or email), your dictionary terms and up to
   ten of your misspelling rules. Never window contents, never screenshots, never
   surrounding text.
3. **Meeting text, only with a meeting-notes provider** (Settings → AI Providers,
   None by default). When a meeting ends (including one finished at launch after a
   crash), and when you click Enhance notes or Retry, one request sends the final transcript text with Me or Them and times, your
   typed notes, the calendar event title and attendee display names, and the
   meeting language. It never sends audio or attendee email addresses. OpenAI,
   Gemini and Anthropic receive it with your key for that provider. Ollama runs on
   this Mac (`localhost:11434`), so the text stays here. "Show request" shows the
   exact body, key redacted: in Settings → AI Providers for an example meeting,
   and in each meeting's notes for that meeting.
4. **Your API keys**, in a request header, each only with that provider's requests
   above. Saving a Gemini key also sends it once to the same endpoint to check it.
   Keys are stored in the macOS Keychain, never in files or preferences.

While an on-device engine is selected, Oatmeal asks macOS to download Apple's
speech model for your dictation languages if it is not on this Mac yet: at launch,
when you change the language settings, and when a dictation finds it missing.

## What never leaves

- Meeting audio. Meetings always transcribe with Apple's on-device engine, whatever
  engine dictation uses.
- Your history database and stored recordings. Their contents leave only as part
  of the requests above, never in bulk and never anywhere else.
- Your calendar. Oatmeal reads it on this Mac to suggest and title meetings. Only
  a meeting's event title and attendee names go out, in item 3.
- Meeting detection. It watches which apps use the microphone, which apps are
  running and frontmost, and your calendar, all on this Mac. It sends nothing and
  never starts recording: it only offers a prompt.
- Keystrokes: the event tap acts on your dictation key, plus, only while a
  dictation is active, Esc (cancel), Space (the hands-free gesture) and the *fact
  that* another key was pressed (the accidental-chord guard). It compares key
  codes and never logs, stores or sends which key you typed. When you're not
  dictating, other keys pass through untouched.
- Screenshots: never taken. The app contains no screen-capture code.
- The clipboard: a transcript Oatmeal puts there by itself, to insert a dictation
  or as the clipboard fallback, is marked for this Mac only, so Universal Clipboard
  does not offer it to your other devices. After pasting a dictation, Oatmeal puts
  back what your clipboard held, also for this Mac only, because it can hold an
  earlier transcript. So a copy you made just before dictating is no longer
  offered to your other devices. When you copy yourself, with a Copy button in
  History or on a meeting's note, or with ⌘C, the text is copied like any other
  and Universal Clipboard can offer it.
- Diagnostics: the diagnostics log (Settings → General, off by default) is written
  only when you click Reveal Log, to `~/Library/Logs/Oatmeal/diagnostics.log`, for
  you to attach to a bug report yourself. Transcript text never lands in it.
  Nothing uploads it.
- Telemetry: there is none. No analytics SDK, no crash uploader, no update check,
  no phone-home.

## What's stored locally, and your controls

Besides your API keys in the Keychain, Oatmeal keeps its data here:

- `~/Library/Preferences/com.arturlimaaa.oatmeal.plist`: your settings and your
  dictionary.
- `~/Library/Logs/Oatmeal/diagnostics.log`: only after you click Reveal Log.
- `~/Library/Application Support/Oatmeal/`, for everything below.
- `history.sqlite`: the index that History, the meeting list and search read.
- One folder per dictation in `recordings/`: crash-safe audio (`audio.caf`) and
  `meta.json` with the transcript. This is what makes Retry and recovery work.
- One folder per meeting in `meetings/`: `meta.json`, the transcript in
  `segments.jsonl`, your typed notes in `notes.md`, the enhanced note in
  `enhanced.json`, and the audio in `me.caf` and `them.caf`. Meeting audio is
  deleted when the meeting is done, unless "Keep meeting audio" is on in Settings →
  Meetings. A failed meeting keeps it for Retry.
- Settings → Privacy & Storage: how long dictation audio is kept (never / 24 hours
  / 7 days, the default / 30 days / forever; "never" disables Retry). A recording
  with no transcript yet keeps its audio whatever the setting, so it can still be
  retried. Plus **Delete All History**, which removes every dictation. Delete a
  meeting from the menu on its note.
- Local files are protected by FileVault if enabled. They are not separately
  encrypted.

## Your provider's side of the wire

What you send under an opt-in is governed by your own terms with that provider:
the [Gemini API terms](https://ai.google.dev/gemini-api/terms), OpenAI's or
Anthropic's. That relationship is yours. This app doesn't broker it.

## Secure input

When a password field is focused (secure input), dictation refuses to start, and
a transcript in flight is held in History only: never inserted, never placed on
the clipboard.

## Verify it

- Build from source (`./scripts/build.sh`).
- Watch traffic with Little Snitch or `nettop`. With the defaults, Oatmeal makes no
  network requests. Each opt-in adds only its own host.
- Read the prompts. They are source files:
  [PromptV1.swift](../OatmealCore/Sources/FormattingPipeline/PromptV1.swift) for
  tone matching and
  [NoteEnhancementPromptV3.swift](../OatmealCore/Sources/Notes/NoteEnhancementPromptV3.swift)
  for meeting notes.
