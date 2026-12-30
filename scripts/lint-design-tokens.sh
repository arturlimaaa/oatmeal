#!/bin/sh
# Copyright 2026 Artur Lima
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

# Screens style through DesignSystem tokens; raw colors and fonts live only there.
set -eu
cd "$(dirname "$0")/.."
raw='(^|[^A-Za-z0-9_])Color\(|\.foregroundColor\(\.|Font\.system\(|\.font\(\.system\(|Font\.custom\(|\.custom\("|Color\.(black|white|red|green|blue|gray|orange|yellow|pink|purple)\b'
lowContrastText='foregroundStyle\(Color\.om\.(ink4|oat|honey|recDot)\b'
emptyAction='OMButton\([^)]*\) *\{ *\}'
# ponytail: grep misses shorthand like .black in shadow(color:); side-by-side review catches those.
baseline=0
hits=$(grep -rnE --include='*.swift' --exclude-dir=DesignSystem "$raw|$lowContrastText|$emptyAction" App/Sources || true)
count=$(printf '%s' "$hits" | grep -c . || true)
if [ "$count" -gt "$baseline" ]; then
  printf '%s\n' "$hits" >&2
  echo "lint-design-tokens: $count hits, baseline $baseline: raw style, low-contrast text or empty button action outside DesignSystem" >&2
  exit 1
fi
echo "lint-design-tokens: $count hits, baseline $baseline"
