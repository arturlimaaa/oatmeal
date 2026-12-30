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

# Enhances the two fixture meetings with one real provider and prints sections, tokens,
# latency and the summary's dominant language. Sends the fixture text to that provider.
# Usage: OATMEAL_NOTES_API_KEY=... scripts/notes-live-check.sh <openAI|gemini|anthropic|ollama> [model]
set -euo pipefail
cd "$(dirname "$0")/.."
provider=${1:?usage: scripts/notes-live-check.sh <openAI|gemini|anthropic|ollama> [model]}
export OATMEAL_NOTES_LIVE="$provider" OATMEAL_NOTES_MODEL="${2:-}"
exec scripts/gate.sh ./scripts/test.sh --filter NotesLiveCheckTests
