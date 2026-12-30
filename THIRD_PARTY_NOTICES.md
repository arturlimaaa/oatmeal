<!-- Modified by Artur Lima for Oatmeal, 2026. -->
# Third-party notices

## Jot

Oatmeal is a modified fork of Jot
(https://github.com/google-gemini/jot-gemini-transcribe-macOS), Copyright 2026
Google LLC, licensed under the Apache License 2.0 (`LICENSE`). Files inherited
from Jot keep their Google LLC headers. Each one Oatmeal changed carries a line
under that header saying so.

## AudioCap

The system audio tap lifecycle in
`OatmealCore/Sources/SystemAudioCapture/ProcessTap.swift` follows AudioCap
(https://github.com/insidegui/AudioCap, `AudioCap/ProcessTap/ProcessTap.swift`
at commit `6f609e8`): the aggregate device description, the tap format read,
the IO block on a dispatch queue, and the teardown order. AudioCap is licensed
as follows.

```
Copyright (c) 2024 Guilherme Rambo

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

- Redistributions of source code must retain the above copyright notice, this
  list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright notice,
  this list of conditions and the following disclaimer in the documentation
  and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Fonts

Each font ships unmodified from `github.com/google/fonts` at commit
`45e3d5269e4a17d823f6d84470bc084dc5ae46f6`, with its license file beside it in
`OatmealCore/Sources/DesignSystem/Fonts/`.

### Instrument Serif
- Files: `InstrumentSerif/InstrumentSerif-Regular.ttf`, `InstrumentSerif/InstrumentSerif-Italic.ttf`
- Copyright 2022 The Instrument Serif Project Authors (https://github.com/Instrument/instrument-serif)
- License: SIL Open Font License 1.1, see `InstrumentSerif/OFL.txt`

### Inter Tight
- File: `InterTight/InterTight[wght].ttf` (variable font)
- Copyright 2022 The Inter Project Authors (https://github.com/rsms/inter-tight)
- License: SIL Open Font License 1.1, see `InterTight/OFL.txt`

### JetBrains Mono
- File: `JetBrainsMono/JetBrainsMono[wght].ttf` (variable font)
- Copyright 2020 The JetBrains Mono Project Authors (https://github.com/JetBrains/JetBrainsMono)
- License: SIL Open Font License 1.1, see `JetBrainsMono/OFL.txt`

## Sounds

None — no third-party audio ships in this app. The earcons are original works,
synthesized from scratch by `scripts/generate-earcons.py` (sine fundamentals plus
soft harmonics; no samples, no recorded material) and covered by this
repository's Apache 2.0 license. See `App/Resources/Sounds/ATTRIBUTION.md`.

## Swift packages

| Package | License |
|---|---|
| [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) (sindresorhus) | MIT |
| [Sauce](https://github.com/Clipy/Sauce) (Clipy) | MIT |
| [GRDB.swift](https://github.com/groue/GRDB.swift) (Gwendal Roué) | MIT |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) (FluidInference), 0.17.7 | Apache 2.0; its vendored code's licenses are in its `ThirdPartyLicenses/` |

## Models

The app ships no speech model. When the Parakeet engine is prepared, FluidAudio downloads
`FluidInference/parakeet-tdt-0.6b-v3-coreml` from Hugging Face (about 470 MB),
NVIDIA's Parakeet TDT 0.6B v3 converted to Core ML, licensed CC BY 4.0.

## Trademarks

"Google", the Google logo, the Gemini spark, and related marks are trademarks of
Google LLC. This repository ships no Google logo assets; the app icon and menu bar
glyph are original works.
