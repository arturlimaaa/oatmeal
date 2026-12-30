#!/bin/bash
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
# Modified by Artur Lima for Oatmeal, 2026.

# Builds a signed Release Oatmeal.app to install on this Mac.
#
#   scripts/release.sh                      # build/release/Oatmeal.app
#   scripts/release.sh DEVELOPMENT_TEAM=X   # the same, signed by your own team (this path only)
#
# It signs with the Apple Development identity in project.yml, with Debug's
# entitlements and no hardened runtime, so TCC grants carry over between the two.
# Do not share it: Gatekeeper blocks it on other Macs.
#
# Anything you hand to another person MUST be Developer ID-signed and notarized,
# or Gatekeeper refuses to open it (macOS 15+ removed the right-click-Open
# bypass). That path fails loudly rather than emitting a DMG that looks
# shippable and is not:
#
#   OATMEAL_NOTARIZE=1 scripts/release.sh   # build/release/Oatmeal-<version>.dmg
#
# Its signing is cloud-managed through the Apple account Xcode is signed into, so
# there is no identity to pass; OATMEAL_TEAM_ID overrides the team if needed.
# See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(grep -m1 'MARKETING_VERSION' project.yml | awk '{print $2}' | tr -d '"')
BUILD_DIR="build/release"
APP_NAME="Oatmeal"  # must match PRODUCT_NAME in project.yml
NOTARY_PROFILE="${OATMEAL_NOTARY_PROFILE:-oatmeal-notary}"

echo "▸ Generating project"
xcodegen generate

if [ "${OATMEAL_NOTARIZE:-0}" != "1" ]; then
  echo "▸ Building Release for this Mac"
  # arm64 only, like Debug: Release would otherwise also build an x86_64 slice.
  env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.bareRepository GIT_CONFIG_VALUE_0=all \
    xcodebuild build \
      -project Oatmeal.xcodeproj \
      -scheme Oatmeal \
      -configuration Release \
      -destination 'platform=macOS,arch=arm64' \
      -derivedDataPath build/DerivedData \
      ARCHS=arm64 \
      -quiet "$@"
  APP_PATH="$BUILD_DIR/$APP_NAME.app"
  rm -rf "$BUILD_DIR"
  ditto "build/DerivedData/Build/Products/Release/$APP_NAME.app" "$APP_PATH"
  codesign --verify --deep --strict --verbose=2 "$APP_PATH"
  codesign -dvv "$APP_PATH" 2>&1 | grep -E '^(Authority|Signature)='  # ad hoc has no Authority
  echo "✓ $APP_PATH ($(du -sh "$APP_PATH" | cut -f1))"
  exit 0
fi

if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  echo "error: no '$NOTARY_PROFILE' notarytool profile. Set one up (docs/RELEASING.md)." >&2
  exit 1
fi

echo "▸ Archiving Release"
# Developer ID signing here is CLOUD MANAGED: the private key lives with Apple,
# not in the login keychain, so `codesign` with a local identity cannot work on
# this machine. Archive + exportArchive is the path that does — Xcode signs
# through the account. -allowProvisioningUpdates lets it mint what it needs.
rm -rf "$BUILD_DIR"
env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.bareRepository GIT_CONFIG_VALUE_0=all \
  xcodebuild archive \
    -project Oatmeal.xcodeproj \
    -scheme Oatmeal \
    -configuration Release \
    -archivePath "$BUILD_DIR/Oatmeal.xcarchive" \
    -destination 'platform=macOS' \
    ENABLE_HARDENED_RUNTIME=YES \
    -allowProvisioningUpdates \
    -quiet

echo "▸ Exporting with Developer ID"
cat > "$BUILD_DIR/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>${OATMEAL_TEAM_ID:-S9X82W384G}</string>
  <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
PLIST
env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.bareRepository GIT_CONFIG_VALUE_0=all \
  xcodebuild -exportArchive \
    -archivePath "$BUILD_DIR/Oatmeal.xcarchive" \
    -exportPath "$BUILD_DIR/export" \
    -exportOptionsPlist "$BUILD_DIR/ExportOptions.plist" \
    -allowProvisioningUpdates

APP_PATH="$BUILD_DIR/export/$APP_NAME.app"
[ -d "$APP_PATH" ] || { echo "export produced no app"; exit 1; }

# --- Gate 1: it must really be Developer ID-signed, with no debug entitlement.
AUTHORITY=$(codesign -dvv "$APP_PATH" 2>&1 | grep '^Authority=' | head -1)
echo "▸ $AUTHORITY"
case "$AUTHORITY" in
  *"Developer ID Application"*) ;;
  *) echo "error: not Developer ID-signed — Gatekeeper would block this." >&2; exit 1 ;;
esac
if codesign -d --entitlements :- "$APP_PATH" 2>/dev/null | grep -q 'get-task-allow'; then
  echo "error: get-task-allow present — notarization will reject this build." >&2
  exit 1
fi

echo "▸ Notarizing (profile: $NOTARY_PROFILE)"
ditto -c -k --keepParent "$APP_PATH" "$BUILD_DIR/notarize.zip"
xcrun notarytool submit "$BUILD_DIR/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP_PATH"
echo "▸ Gatekeeper assessment"
spctl -a -t exec -vv "$APP_PATH"

echo "▸ Building DMG"
DMG="$BUILD_DIR/Oatmeal-$VERSION.dmg"
scripts/make-dmg.sh "$APP_PATH" "$DMG"

# The CONTAINER needs its own signature. A notarization ticket alone is not
# enough: Gatekeeper assesses the disk image before anything is mounted, and
# an unsigned DMG is "rejected: no usable signature" — the wall we are trying
# to spare people. Xcode's cloud-managed Developer ID key cannot sign here
# (codesign has no local private key), so this needs a Developer ID
# certificate created from a local CSR — see docs/RELEASING.md.
# `|| true`: with `set -e`, a command substitution whose pipeline fails (no
# matching identity) aborts the whole script — it silently skipped DMG
# notarization once.
DEVID=$(security find-identity -v -p codesigning 2>/dev/null \
        | grep "Developer ID Application" | head -1 \
        | sed -E 's/.*"(.*)"/\1/' || true)
if [ -n "$DEVID" ]; then
  echo "▸ Signing the disk image as: $DEVID"
  codesign --force --timestamp --sign "$DEVID" "$DMG"
else
  echo "warning: no local Developer ID identity — the DMG cannot be signed." >&2
  echo "         The app inside is notarized and will open fine once copied," >&2
  echo "         but opening the DMG itself may warn. See docs/RELEASING.md." >&2
fi

echo "▸ Notarizing the DMG"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
echo "▸ Final assessment"
spctl -a -t open --context context:primary-signature -vv "$DMG" || true

echo "✓ $DMG"
