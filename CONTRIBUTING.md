<!-- Modified by Artur Lima for Oatmeal, 2026. -->
# How to Contribute

Bug reports, fixes and features are welcome as GitHub issues and pull requests.

There is no contributor license agreement. As section 5 of the
[Apache License 2.0](LICENSE) says, a contribution you submit is licensed under
that license unless you state otherwise.

## Ground rules

1. **Cleanroom policy.** GPL-licensed projects in this space may be *studied for
   behavior* — never copied. Do not port, translate, or paraphrase their code into
   this repository. Only submit code you have the right to contribute.
2. **No secrets, ever.** No API keys, tokens, or signing material in code, fixtures,
   tests, or CI files. The app takes the user's own API keys at runtime and stores
   them in the Keychain.
3. **Design tokens only.** UI changes must use `OatmealDesignTokens.swift` /
   `OMMotion.swift`. If a value isn't in the tokens file, add it there first —
   no magic numbers in views. The design contract is
   `docs/prd/05-design-system-and-screens.md`.
4. **Prompt changes need evidence in the PR.** `PromptV1.swift` steers the
   optional flash-lite cleanup pass (Settings › Dictation → Tone). There is no
   automated eval set yet, so verification is by hand and the results belong in
   the PR description: dictate a self-correction, question-shaped speech ("what
   if we shipped it on Friday"), spoken punctuation, and an all-filler take —
   then confirm the ValidationGate did not trip on any of them. Building a real
   eval set is open work and a good first contribution.
5. **Never-lose-words is an invariant, not a feature.** Any change touching audio,
   networking, or insertion must keep these true: audio is on disk before network I/O
   begins; every failure writes a terminal status; errors are never modal; nothing is
   silently discarded.
6. **No telemetry.** PRs adding analytics, tracking, or phone-home behavior of any
   kind will be declined.

## Getting started

Run `./scripts/test.sh` before you open a pull request. It is headless and needs
no signing, microphone or API key. The README's
[Building](README.md#building) section covers the app build.

The failure-mode matrix (`docs/design/product-reliability.md`) and the architecture
contract (`docs/design/oatmeal-architecture.md`) are the best places to understand how the
pieces fit.
