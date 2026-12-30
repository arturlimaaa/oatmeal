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

# PRD 04 R8: only a click starts a meeting. This counts every use of a meeting start per file, through any
# receiver, called or passed as a method reference. Each listed site is a click handler: the menu's Start Meeting
# item, MeetingController's two starts, the detection prompt's Start button, the main window's
# New meeting button and Coming-up rows, and startMeeting's own call into start. A new site fails here until checked.
# ponytail: a no-argument start() shares engine.start()'s shape and is not matched; start is internal to OatmealCore.
# A wrapper hides its own callers, so a listed wrapper must itself be called only from clicks.
# Usage: scripts/check-no-auto-start.sh [root]
set -eu
cd "${1:-$(dirname "$0")/..}"
expected="App/Sources/AppDelegate.swift:1
App/Sources/DetectionPromptController.swift:1
App/Sources/MeetingController.swift:2
App/Sources/StatusItem/StatusItemController.swift:1
App/Sources/Windows/Library/LibraryModel.swift:2
App/Sources/Windows/Library/LibraryView.swift:1
OatmealCore/Sources/MeetingSession/MeetingCoordinator.swift:1"
calls='\b(startMeeting|toggleMeeting)\b|\bstart\((title|origin|event):'
# Only the declaration token goes, so a call on the same line as a declaration still counts.
actual=$(grep -rnE --include='*.swift' "$calls" App/Sources OatmealCore/Sources \
  | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' | sed -E 's/func (startMeeting|toggleMeeting|start)\(//g' | grep -E "$calls" \
  | cut -d: -f1 | sort | uniq -c | awk '{print $2 ":" $1}')
if [ "$actual" != "$expected" ]; then
  printf 'expected:\n%s\nfound:\n%s\n' "$expected" "$actual" >&2
  echo "check-no-auto-start: meeting start call sites changed" >&2
  exit 1
fi
echo "check-no-auto-start: ok"
