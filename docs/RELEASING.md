<!-- Modified by Artur Lima for Oatmeal, 2026. -->
# Releasing Oatmeal

Oatmeal has never cut a release. Releases are cut by hand with
`scripts/release.sh`. Its default builds an app for your own Mac and needs no
Developer ID. Only the opt-in notarize path, which builds a DMG for other
people, needs a Developer ID certificate and a notarization profile, and neither
is set up yet. `.github/workflows/release.yml` is manual-dispatch only and has
never run; read "CI releases" below before trusting it.

## Gates before anyone else gets a build

1. **Model availability** — the cloud engine ships on `gemini-3.5-transcribe`. This is the
   product's model, not a default to tune: there is no automatic substitution
   anywhere in the pipeline. Before a release, dictate once and confirm a
   transcript lands. Preview model names get retired without warning (the
   `-preview` suffixed name died mid-session on 2026-08-18), so if this one ever
   404s, pick its successor deliberately and update `GeminiConfig`.


## The DMG needs a LOCAL Developer ID certificate

No Developer ID certificate exists for Oatmeal yet. When one is created, make it
from a local CSR. A **cloud-managed** Developer ID, the kind Xcode's automatic
signing creates, signs the .app during `xcodebuild -exportArchive`, but its
private key stays with Apple, so `codesign` cannot use it
(`security find-identity` does not list it). That leaves the DMG unsigned, and
Gatekeeper assesses the DMG *before* anything mounts: an unsigned DMG reports
`rejected: no usable signature` and warns the person opening it.

To get a certificate with a local private key (once, ~2 minutes):

1. **Keychain Access → Certificate Assistant → Request a Certificate From a
   Certificate Authority…** — enter your Apple ID email, choose *Saved to disk*,
   and save the `.certSigningRequest`. This creates the private key locally.
2. **[developer.apple.com/account/resources/certificates](https://developer.apple.com/account/resources/certificates)
   → + → Developer ID Application**, upload the CSR, download the `.cer`.
3. **Double-click the `.cer`** to install it.
4. Confirm: `security find-identity -v -p codesigning` now lists
   *Developer ID Application: <your name> (S9X82W384G)*.

`OATMEAL_NOTARIZE=1 scripts/release.sh` finds it automatically and signs the
DMG; without it the script still builds and notarizes, but warns that the
container is unsigned.

## One-time setup (personal Apple Developer Program account)

Apple refuses to issue certificates until the latest Program License Agreement
is accepted. Step 0 is: sign in at [developer.apple.com/account](https://developer.apple.com/account)
and accept the agreement.


1. In [developer.apple.com](https://developer.apple.com/account) → Certificates:
   create a **Developer ID Application** certificate. Export from Keychain Access
   as `.p12` with a password.
2. In [App Store Connect](https://appstoreconnect.apple.com) → Users and Access →
   Integrations: create an **API key** (Developer role). Note key ID + issuer ID,
   download the `.p8` once.
3. Local notarization profile (enables `OATMEAL_NOTARIZE=1 scripts/release.sh`):
   ```bash
   xcrun notarytool store-credentials oatmeal-notary \
     --key AuthKey_XXXX.p8 --key-id KEYID --issuer ISSUER-UUID
   ```
4. Already done in `project.yml`: `DEVELOPMENT_TEAM` is `S9X82W384G` and
   `PRODUCT_BUNDLE_IDENTIFIER` is `com.arturlimaaa.oatmeal`. ⚠️ Do not change either after
   shipping — TCC keys permissions to team + bundle id, so a change silently
   revokes accessibility and microphone access for every existing user, who then
   has to re-grant both.

## Local release build

To install on your own Mac:

```bash
./scripts/release.sh
```

Produces `build/release/Oatmeal.app`, signed with the Apple Development identity
in `project.yml` like Debug (or your own: `./scripts/release.sh DEVELOPMENT_TEAM=X`), with Debug's entitlements and no hardened runtime.
It needs no Developer ID and no notarization profile. Gatekeeper blocks it on
other Macs, so never share it. The README's Install section covers installing it.

To hand a build to anyone else:

```bash
OATMEAL_NOTARIZE=1 ./scripts/release.sh
```

Archives with hardened runtime, exports with Developer ID, notarizes and staples,
then produces `build/release/Oatmeal-<version>.dmg`. It stops before archiving
when the `oatmeal-notary` profile is missing. Verify with `spctl -a -t exec -vv`
on the app.

No identity variable: this path archives and exports, and Xcode picks the
Developer ID certificate through the Apple account it is signed into. Override
the team with `OATMEAL_TEAM_ID` if you need to.

## CI releases (GitHub)

**This has never worked, and it is disabled on purpose** — the workflow is
`workflow_dispatch` only, so tagging no longer fires a job that is guaranteed to
fail. Two things block it:

1. **The repository has none of the secrets below, and Oatmeal has no
   Developer ID certificate.** The certificate must come from a local CSR
   (steps above): a cloud-managed one keeps its private key with Apple, so
   there is no `.p12` to base64 into `SIGNING_CERT_P12`.
2. **Without the notary secrets, `release.sh` stops before archiving**, because
   the `oatmeal-notary` profile is missing. With them, `xcodebuild archive`
   still needs an Apple account on the runner for automatic signing. An earlier
   copy of this workflow failed there with
   `No Accounts: Add a new account in Accounts settings.`

Once a local-CSR certificate exists, add these secrets and run the workflow
manually:

| Secret | Contents |
|---|---|
| `SIGNING_CERT_P12` | base64 of the Developer ID .p12 (`base64 -i cert.p12`) |
| `SIGNING_CERT_PASSWORD` | its password |
| `NOTARY_API_KEY` | contents of the .p8 |
| `NOTARY_API_KEY_ID` | key ID |
| `NOTARY_API_ISSUER` | issuer UUID |

Missing secrets do **not** degrade gracefully. The import steps skip cleanly,
but `release.sh` then refuses to emit an unsigned or unnotarized artifact — by
design, since a DMG that looks shippable and hits a Gatekeeper wall is worse than
no DMG. Expect a hard failure, not a fork build.

## Not done yet

- **Sparkle auto-updates**: generate EdDSA keys (`generate_keys`), add
  `SUFeedURL` + `SUPublicEDKey` to project.yml info, host `appcast.xml` on GitHub
  Releases, add `generate_appcast` to release.yml. Bump `CURRENT_PROJECT_VERSION` every release (Sparkle compares build
  numbers, not versions).
- Onboarding key screen: revisit copy for whichever public model ships.
- Build the prompt eval set (it does not exist yet — see CONTRIBUTING §4) and
  pin its results for the shipped prompt version in the release notes.

## Every release

1. `./scripts/test.sh` green; magic checklist pass (docs/design/product-reliability.md §8).
2. Bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in project.yml.
3. Run `OATMEAL_NOTARIZE=1 scripts/release.sh` locally.
4. Smoke the DMG on a clean account: onboarding → key → permissions → first dictation.
