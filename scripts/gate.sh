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

# Serialises builds and tests across parallel agents: one Swift build at a time on an 8-core, 16 GB Mac.
# Usage: scripts/gate.sh <command...>   (run it from the worktree you are building)
set -uo pipefail
LOCK_DIR=/private/tmp/claude-$(id -u)
LOCK=$LOCK_DIR/oatmeal-gate.lock
mkdir -p "$LOCK_DIR"
start=$(date +%s)
while ! mkdir "$LOCK" 2>/dev/null; do
  holder=$(cat "$LOCK/pid" 2>/dev/null || true)
  if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then rm -rf "$LOCK"; continue; fi
  sleep 5
done
echo $$ > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT
echo "[gate] acquired after $(( $(date +%s) - start ))s in $(pwd)"
"$@"
