#!/bin/bash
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

# Transcripts the app puts on the pasteboard by itself stay on this Mac: every write in the insertion
# engine starts with prepareForNewContents(with: .currentHostOnly), so Universal Clipboard never offers
# it to other devices. That includes putting back the user's clipboard, which can hold an earlier transcript.
# Copy buttons are the user's choice, like ⌘C, and are not checked.
# Usage: scripts/check-local-pasteboard.sh [root]
set -eu
cd "${1:-$(dirname "$0")/..}"
pattern='clearContents\(|declareTypes\(|prepareForNewContents'
# Comments are stripped first, so a "currentHostOnly" in a trailing comment does not count.
offenders=$(grep -rnE --include='*.swift' "$pattern" OatmealCore/Sources/InsertionEngine \
  | sed -E 's#//.*$##' | grep -E "$pattern" | grep -vE 'prepareForNewContents\(with: \.currentHostOnly\)' || true)
count=$(grep -rE --include='*.swift' 'prepareForNewContents\(with: \.currentHostOnly\)' OatmealCore/Sources/InsertionEngine | wc -l)
if [ -n "$offenders" ] || [ "$count" -lt 3 ]; then
  printf '%s\n' "$offenders" "current-host-only writes found: $count, expected at least 3" >&2
  echo "check-local-pasteboard: a pasteboard write is not current-host-only" >&2
  exit 1
fi
echo "check-local-pasteboard: ok"
