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

# Runs the OatmealCore test suite.
# The GIT_CONFIG override is needed on machines whose corporate-managed git config
# sets safe.bareRepository=explicit, which breaks SPM's bare clone cache.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/lint-design-tokens.sh
scripts/check-no-auto-start.sh
scripts/check-local-pasteboard.sh
# Apple's license does not allow redistributing its system voices, so each Mac renders these two clips once.
say_dir=OatmealCore/Tests/Fixtures/say
render() {
  [ -f "$say_dir/$1.wav" ] && return
  # say exits 0 for a missing voice and uses another one, so check first.
  voices=$(say -v '?')
  grep -q "^$2 .*$3 " <<<"$voices" || { echo "Install the $2 voice in System Settings > Accessibility > Spoken Content." >&2; exit 1; }
  say -v "$2" -o "$say_dir/$1.partial.wav" --file-format=WAVE --data-format=LEI16@16000 --channels=1 -f "$say_dir/$1.txt"
  mv "$say_dir/$1.partial.wav" "$say_dir/$1.wav"
}
render en-US Samantha en_US
render pt-BR Luciana pt_BR
exec env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.bareRepository GIT_CONFIG_VALUE_0=all \
  swift test --package-path OatmealCore "$@"
