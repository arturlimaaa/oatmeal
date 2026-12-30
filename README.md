<!-- Modified by Artur Lima for Oatmeal, 2026. -->
# Oatmeal

<img src="docs/images/icon.png" width="128" alt="Oatmeal's app icon, a bowl of oatmeal">

Oatmeal is a macOS menu bar app for system-wide dictation and meeting notes. Hold a
key, speak, and the text lands at your cursor in whatever app you are using.
Dictation transcribes on this Mac by default, with Apple's SpeechAnalyzer. Gemini's
cloud transcription is an opt-in engine: it sends your audio to Google and needs
your own API key.

Meetings record your microphone and the call's audio, and transcribe both live on
this Mac. When a call starts, Oatmeal offers to take notes; only your click starts
recording. After a meeting, an AI provider you pick (none by default) turns the
transcript and your typed notes into a summary, decisions and action items.
Dictations and meetings are searchable from the main window.

There is no download yet: [build it from source](#building).

The specs and milestones are in [docs/prd/](docs/prd/README.md), and the
architecture is in [docs/design/oatmeal-architecture.md](docs/design/oatmeal-architecture.md).

## Using it

| Gesture | What happens |
| --- | --- |
| Hold `right ⌥` | Records while held. Release and the text lands at your cursor. |
| `right ⌥` + tap `Space` | Hands-free: keeps recording after you let go. Tap `right ⌥` to finish. |
| `Esc` | Cancels. Anything over 10 seconds is still kept in History. |

The key is rebindable in Settings. Audio is written to disk from the first
millisecond, so a crash or a failed transcription is retryable from History.
See [docs/PRIVACY.md](docs/PRIVACY.md) for what leaves the machine.

Use headphones on calls. On speakers, your microphone also hears the other side, so
their words appear twice, once as Me and once as Them.

## Building

Requires macOS 26 on Apple Silicon, Xcode 26 and
[xcodegen](https://github.com/yonaskolb/XcodeGen). The `.xcodeproj` is generated
from `project.yml` and is not checked in.

```bash
brew install xcodegen
./scripts/test.sh           # swift test on OatmealCore
./scripts/build.sh          # xcodegen generate, then a Debug build; see signing below
open Oatmeal.xcodeproj      # or work in Xcode
```

Debug builds sign with the Apple Development identity of the team in
`project.yml`, so macOS keeps the Microphone and Accessibility grants across
rebuilds. That team is the maintainer's, so pass your own:

```bash
./scripts/build.sh DEVELOPMENT_TEAM=XXXXXXXXXX
```

Without an Apple developer team, sign ad hoc. An ad hoc signature changes with
the code, so macOS can ask for the grants again after a rebuild:

```bash
./scripts/build.sh CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

```
App/            menu bar item, HUD pill, windows, design tokens, icon and sounds
OatmealCore/    engine logic as a headless Swift package, with its tests
scripts/        build, test, gate, icon, DMG, release
docs/           PRDs, design docs, privacy, releasing
```

Useful while developing:

```bash
open "oatmeal://settings/about"     # or /general /dictation /privacy /advanced
open "oatmeal://history"  "oatmeal://dictionary"  "oatmeal://onboarding/5"
log show --last 5m --info --predicate 'subsystem == "com.arturlimaaa.oatmeal"'
```

Transcript text is logged as `private` and never appears in those logs.

## Install

```bash
./scripts/release.sh        # signed Release build at build/release/Oatmeal.app
```

Drag `build/release/Oatmeal.app` into `/Applications` and open it from there. To
update, quit Oatmeal, run the script again and replace the copy. This build takes
the same signing overrides as `build.sh`; the notarize path ignores them.

The installed app and the Debug build share the bundle id
`com.arturlimaaa.oatmeal`, so run one at a time: a second copy quits on launch.
Both sign with the Apple Development identity in `project.yml` unless you override
it. macOS ties the
Microphone, Accessibility, system audio and Calendar grants to the bundle id and
that identity, so with a team's identity the grants carry over between the two
copies and across rebuilds. This build is
for your own Mac; a build for anyone else needs Developer ID signing and
notarization, covered in [docs/RELEASING.md](docs/RELEASING.md).

## License

Apache License 2.0. See [LICENSE](LICENSE), and
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the code and fonts Oatmeal includes.
