<!-- Copyright 2026 Artur Lima. SPDX-License-Identifier: Apache-2.0 -->
# `say` fixtures

Synthetic speech for `AppleSpeechEngineTests`. Each `.txt` holds the text spoken into the `.wav` beside it, and the tests score the engine's final text against it. The voices are synthetic, so the error rates are a regression check, not a benchmark.

`scripts/test.sh` renders the `.wav` files with macOS `say` when they are missing. They are not checked in, because the macOS license does not allow redistributing system voices. Delete one to render it again.
