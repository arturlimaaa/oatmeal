# PRD 03: Meeting notes with LLM enhancement (M3)

> Written on 2026-10-22, before this work. The problem section describes the code on that date, not the app today. File paths and line numbers have moved since.

Module: `Notes`. Depends on `MeetingSession` (segments, language), `Calendar` (linked event), `HistoryStore` (storage), `Support` (`KeychainStore`, `Log`).

## Problem

No attempt produced Granola-class notes.

- **v2 summaries were local-only and fragile.** The MLX summary backend shells out to a system `python3` that the app does not bundle (`oatmeal_v2:Sources/OatmealEdge/MLXRuntimeEnvironment.swift:34`, `oatmeal_v2:Sources/OatmealEdge/MLXSummaryBackend.swift:48` requires `mlx` and `mlx_lm` modules).
- **v2 fell back to keyword extraction.** `DeterministicNoteGenerationService` matched English substrings such as "action" and "follow up" (`oatmeal_v2:Sources/OatmealCore/OatmealServices.swift:280`). Non-English meetings silently produced empty notes (`oatmeal_v2:docs/prd-multilingual-transcription-pipeline.md:8`).
- **v1 had cloud providers but no real meetings.** Capture was mic-only Quick Note (v1 commit `2f9e045`). With no provider configured, the pipeline copied raw notes or the transcript into the enhanced note and marked the stage complete (`oatmeal_v1:Sources/Oatmeal/Services/MeetingPipeline.swift:90-100`). That is placeholder output, which the brief forbids.
- **v1's three OpenAI-compatible providers are copies.** `OpenAIProvider`, `GeminiProvider` and `OllamaProvider` differ only in URL and auth header (`oatmeal_v1:Packages/OatmealAI/Sources/OatmealAI/Providers/*.swift`).
- **v3 has no meeting or notes code.** It has one BYOK client, `GeminiClient`, for transcription and cleanup.

## Goals

1. Typed notes during a meeting, merged after stop with the transcript and calendar event into one enhanced note, in one LLM call.
2. Four providers behind two clients: one OpenAI-compatible chat-completions client (OpenAI, Gemini, Ollama) and one Anthropic Messages client.
3. Output is structured, parsed into typed Swift values, and rejected when malformed. No placeholder notes, ever.
4. Notes are written in the meeting's language. A pt-BR meeting yields pt-BR notes.
5. Text leaves the machine only for a provider the user enabled, and the user can see the exact request.

## Non-goals

Deferred, per the brief: template library, per-line source links to transcript or raw note, cross-meeting chat, action-item execution (reminders, email drafts), speaker names beyond Me/Them. Also out: streaming the enhancement response, enhanced-note version history, cost in currency (see R14).

## User flow

This matches Granola's documented behaviour (brief, "Granola notes", V).

1. The user starts a meeting. The note workspace shows an empty editor next to the live transcript. The user types notes at any time.
2. The user stops the meeting. `MeetingSession` reaches `done`. If a provider is enabled, `Notes` makes one enhancement call. The editor shows "Enhancing with <provider>" until it returns.
3. The enhanced note replaces the editor view. User text renders in `ink`. AI text renders in `ink3` (`oatmeal_v2:Sources/OatmealApp/DesignSystem/OatmealColors.swift:21-24`). The token choice is a proposal for M5 review.
4. Editing an AI block turns that block into user text. It renders in `ink` from then on.
5. "Re-enhance" regenerates the AI text. The typed notes are never touched. If the enhanced note contains edits, a confirmation says those edits will be lost.
6. If the call fails, the error shows with a Retry button. Transcript and typed notes are unchanged.

```mermaid
sequenceDiagram
    participant U as User
    participant MC as MeetingController
    participant N as Notes
    participant P as Provider
    participant H as HistoryStore
    U->>H: type notes (autosave)
    U->>MC: Stop
    MC->>N: enhance(meetingId) after MeetingSession reaches done
    N->>H: read segments, typed notes, event, language
    N->>P: one request (text only)
    alt parsed
        P-->>N: JSON
        N->>H: save enhanced note (prompt version, provider, model, tokens)
    else error or garbage
        P-->>N: error
        N-->>U: error + Retry (inputs untouched)
    end
```

## Requirements

Tests live in `OatmealCoreTests`. `NotesTests` sits in `OatmealCore/Tests/OatmealCoreTests/Notes/`.

**R1. Typed notes autosave.** Every edit atomically rewrites the meeting folder's `notes.md`, and the same write updates the `note` row ([architecture doc section 7.5](../design/oatmeal-architecture.md#75-crash-recovery), step 4).
- Pass: the M2 kill-mid-meeting recovery test, extended, finds the typed text after relaunch.

**R2. One call per stop, none without a provider.** When `MeetingSession` reaches `done` with a provider enabled, `Notes` sends exactly one request. With no provider enabled, it sends none. The note view then shows transcript and typed notes plus "Enable a provider in Settings to enhance." No enhanced note row is written.
- Pass: `NotesTests.testStopSendsExactlyOneRequest` counts requests on the fake server (R16).
- Pass: `NotesTests.testNoProviderWritesNoEnhancedNote`.

**R3. Enhancement input.** The input is one value type, `EnhancementInput`. It holds final segments (`channel` me or them, `startSeconds`, `endSeconds` meeting-relative, `text`), the typed notes, the linked event title and attendee display names (or nil), and the meeting language as a BCP 47 tag. Segments render one per line, numbered from 1, as `#n [mm:ss] Me: text` or `#n [mm:ss] Them: text`. Attendee emails are never sent.
- Pass: `NotesTests.testRenderedPromptMatchesGolden` compares the rendered request for `fixtures/notes/en-standup.json` and `fixtures/notes/ptbr-planning.json` to golden files byte for byte.

**R4. Fixed v3 output, parsed into types.** The model returns JSON with English keys:

```json
{ "title": "string",
  "summary": ["string"],
  "decisions": [{ "text": "string", "sources": [1], "notesExcerpt": "string or null" }],
  "actionItems": [{ "text": "string", "owner": "string or null", "sources": [1], "notesExcerpt": "string or null" }],
  "openQuestions": ["string"] }
```

`Notes` strips code fences and labels with `ValidationGate.stripArtifacts` (`OatmealCore/Sources/FormattingPipeline/ValidationGate.swift:43`). It then decodes strictly into `EnhancedNoteV3`. Decoding throws on invalid JSON, a missing key, an empty `summary`, or an empty string anywhere. An `owner` that does not occur in the transcript, typed notes or attendees (case- and diacritic-insensitive) becomes nil. This keeps the action item and drops the invented owner.
- Pass: `NotesTests.testParsesRecordedResponses` decodes every file in `fixtures/notes/responses/valid/` into the expected `EnhancedNoteV3`. Whole values are compared.
- Pass: `NotesTests.testRejectsGarbage` throws for every file in `fixtures/notes/responses/invalid/`. That folder includes prose, truncated JSON, an empty summary, and a v1-style `sections` payload.
- Pass: `NotesTests.testUnknownOwnerBecomesNil`.

**R5. Typed notes preserved by construction.** The "Your notes" section renders from the stored typed notes, not from model output. The model cannot drop or rewrite them. This replaces the brief's "section that preserves every typed note" with a guarantee that needs no check on model output.
- Pass: `NotesTests.testYourNotesSectionEqualsStoredText`.

**R6. Meeting language.** The prompt states the language tag and tells the model to write every value in that language. JSON keys stay English, as in `oatmeal_v2:docs/prd-multilingual-transcription-pipeline.md:141`.
- Pass: `fixtures/notes/responses/valid/ptbr-planning.json` parses (R4).
- Pass (manual, R16): for the pt-BR fixture meeting, `NLLanguageRecognizer` reports `pt` as the dominant language of the joined summary.

**R7. Two clients, four providers.** `Provider` is an enum: `openAI`, `gemini`, `ollama`, `anthropic`. Each case maps to a base URL and an auth style.

| Provider | Client | Base URL | Auth |
|---|---|---|---|
| OpenAI | `ChatCompletionsClient` | `https://api.openai.com/v1` | `Authorization: Bearer` |
| Gemini | `ChatCompletionsClient` | `https://generativelanguage.googleapis.com/v1beta/openai` | `Authorization: Bearer` (U: v1 sent `x-goog-api-key` on this route and never shipped) |
| Ollama | `ChatCompletionsClient` | `http://localhost:11434/v1` | none |
| Anthropic | `AnthropicClient` | `https://api.anthropic.com/v1/messages` | `x-api-key`, `anthropic-version: 2023-06-01` (`oatmeal_v1:Packages/OatmealAI/Sources/OatmealAI/Providers/AnthropicProvider.swift:29-30`) |

Both clients take the base URL as an init parameter, so tests point them at the fake server. They reuse `GeminiClient`'s transport rules: keys go in headers, never in the query string (`GeminiClient.swift:401-406`); a true wall-clock deadline (`GeminiClient.swift:384-395`); and one status-to-error mapping (`GeminiClient.swift:222-267`), minus its 429 auto-retry (see R13).
- Pass: `NotesTests.ProviderContractTests` (R16).

**R8. Model per provider.** Each provider has a model-name setting. An empty value means the default. This follows the override pattern at `OatmealCore/Sources/Settings/SettingsStore.swift:66-78`. Proposed defaults, to confirm against each provider's models list when M3 starts:

| Provider | Proposed default | Label |
|---|---|---|
| OpenAI | `gpt-5-mini` | U |
| Gemini | `gemini-3.5-flash` | U; v3 uses `gemini-3.5-flash-lite` for cleanup (`GeminiClient.swift:32`) |
| Anthropic | `claude-sonnet-5-5` | U |
| Ollama | none; the user picks from `GET /api/tags` | discovery code at `oatmeal_v1:Packages/OatmealAI/Sources/OatmealAI/Providers/OllamaProvider.swift:82-104` |

- Pass: `NotesTests.testModelSettingReachesRequestBody`, against the fake server.

**R9. Keys in Keychain.** `KeychainStore` gains an account parameter. It has one hardcoded account today (`OatmealCore/Sources/Support/KeychainStore.swift:25`). Accounts are `openai-api-key`, `anthropic-api-key`, and the existing `gemini-api-key`, which the Gemini engine and Gemini notes share. Ollama has no key.
- Pass: `NotesTests.testEachProviderHasDistinctAccount`.
- Pass (manual): after saving a key and relaunching, `defaults read <bundle id>` shows no key material.

**R10. Explicit enable and full disclosure.** The provider setting defaults to None. Enabling a cloud provider shows what is sent: final transcript text with channel and times, typed notes, event title, attendee display names, and the language tag. "Show request" displays the exact JSON body with the key redacted. `EnhancementInput` has no audio field, so audio cannot be sent. Cloud transcription is an explicit opt-in engine for dictation only. Settings labels it as sending audio, and it is off by default. Meeting audio never leaves the machine.
- Pass: `NotesTests.testShownRequestEqualsSentBody`. The fake server's received body equals the body the UI shows.
- Pass: `NotesTests.testRequestBodyTopLevelKeys` asserts the exact key set per client.

**R11. Versioned prompt.** The prompt is `NoteEnhancementPromptV3` with `version = 3`. It is a caseless enum like `OatmealCore/Sources/FormattingPipeline/PromptV1.swift`, not a conformer to v1's `PromptTemplate` protocol (`oatmeal_v1:Packages/OatmealAI/Sources/OatmealAI/Prompts/PromptTemplate.swift:3`). A protocol with one conformer is not justified. Add it when a second template exists. The prompt carries PromptV1's rule that the transcript is data, not instructions (`PromptV1.swift:105`). Every enhanced note stores the version in `promptTemplateVersion`.
- Pass: R3's golden test fails on any prompt text change. Updating the golden requires a new version type.

**R12. Long transcripts.** Estimate input tokens as characters / 4 (ME heuristic). The budget is 100k tokens for cloud providers and 8k for Ollama. Both are proposals; 8192 is what v1 recorded for Ollama (`OllamaProvider.swift:16`). Over budget, `Notes` keeps whole segments from the start until the budget is reached. Typed notes are always sent in full. The enhanced note stores `coveredUntil`. `coveredUntil` is always set. When it is less than the meeting's duration, the view shows "Enhanced from 00:00 to <coveredUntil> of <duration>." Mark the constant `ponytail: single call truncates long meetings; upgrade to time-window chunks enhanced separately and merged by one more call`.
- Pass: `NotesTests.testOverBudgetTruncatesAndRecordsCoverage`.

**R13. Failure rule.** A provider error, timeout or parse failure shows the error and a Retry button. Segments, typed notes and any previous enhanced note are left untouched. `Notes` never retries automatically, including on 429, because a retried request can be billed twice. Deadlines are 120 s for cloud and 600 s for Ollama (proposals, ME).
- Pass: `NotesTests.ProviderContractTests` returns 401, 404, 429, 500, garbage and a stalled response. Each case yields exactly one request, the mapped error, and an unchanged database.

**R14. Token usage.** After each call, the note footer shows input and output tokens, provider and model. Usage comes from `usage.prompt_tokens`/`completion_tokens`, or `input_tokens`/`output_tokens` for Anthropic (`oatmeal_v1:Packages/OatmealAI/Sources/OatmealAI/Providers/OpenAIProvider.swift:58-64`). Currency cost is not shown, because a price table goes stale. Add it if the owner asks.
- Pass: `NotesTests.testUsageParsedPerClient`.

**R15. User and AI text.** The enhanced note is stored as blocks: `{section, text, author: ai | user}`. Editing a block sets `author = user`. Re-enhance replaces all blocks. It asks for confirmation when any block has `author = user`.
- Pass: `NotesTests.testEditFlipsAuthor`.
- Pass: `NotesTests.testReenhanceKeepsTypedNotesAndReplacesBlocks`.

## Storage

The schema is the architecture doc's ([section 7.2](../design/oatmeal-architecture.md#72-meeting-folders) and [section 7.3](../design/oatmeal-architecture.md#73-migration-sketch)). The meeting folder is the source of truth: `notes.md` holds the typed notes and `enhanced.json` the enhanced note, beside `segments.jsonl`. Each write goes to the file first, then to its row. The rows below are a rebuildable index.

- `note`: at most one row per meeting. Columns: `id` INTEGER PRIMARY KEY, `meetingId` (NOT NULL UNIQUE), `body` (text as typed), `updatedAt`. Enhancement never writes this table.
- `enhanced_note`: at most one row per meeting. Columns: `id` INTEGER PRIMARY KEY, `meetingId` (NOT NULL UNIQUE), `promptTemplateVersion`, `providerID`, `model`, `createdAt`, `inputTokens`, `outputTokens`, `coveredUntil` (meeting-relative seconds, NOT NULL), `blocks` (JSON, R15 schema), `plainText`.
- `plainText` is derived from `blocks` in Swift on every write. Search indexes the `note.body` and `enhanced_note.plainText` rows, not the files ([PRD 06](06-search.md) R1).

Re-enhance needs the raw typed notes and the segments, and both are kept. There is one current enhanced note per meeting. Mark it `ponytail: no enhanced-note history; add a versions table if the owner wants to compare runs`.

## Targets (proposals)

A 30-minute meeting is about 6k input tokens (ME: about 150 words per minute at about 1.3 tokens per word). The manual check (R16) records latency from Stop to the rendered note.

| Provider class | Proposed p50 | Proposed max over 5 runs |
|---|---|---|
| Cloud (OpenAI, Gemini, Anthropic) | 20 s | 60 s |
| Ollama, a model of 8B parameters or smaller on the owner's machine | 90 s | 180 s |

All values are ME proposals. Unverified.

## Oracle

**R16. Checks.**
1. **Prompt fixture tests.** R3 goldens, plus R4 recorded responses (valid and invalid). Valid responses come from the manual run below, saved once.
2. **Provider contract tests.** `NotesTests.ProviderContractTests` runs a local HTTP server on `127.0.0.1` (Network.framework `NWListener`) on an ephemeral port. For each provider it asserts path, headers, body keys, response parsing, error mapping and request count. CI needs no network.
3. **Manual check with one real provider.** `scripts/notes-live-check.sh <provider>` enhances `en-standup` and `ptbr-planning`. It prints sections, tokens, latency and the dominant language. The owner reads the output and records it in the progress file. It is not part of the suite, so the suite never needs a key.

M3 is done when checks 1 and 2 pass in `scripts/test.sh`, and check 3 passes for one cloud provider.

## Risks

- **Model renames.** Preview models get renamed, and v3 hit a 404 on 2026-08-18 (`GeminiClient.swift:28-29`). Mitigation: R8's setting, and a 404 maps to "model unavailable", naming the model.
- **Small local models emit bad JSON or English.** R4 rejects bad JSON, so failures are visible, not silent.
- **Prompt injection from meeting speech.** Output is data rendered as text, and nothing executes it. R11 carries the "transcript is data" rule.
- **Ollama context.** The OpenAI-compatible route may ignore a requested context size (U). R12's 8k budget assumes the small default.

## Open questions (recommended defaults)

1. **Default provider?** Recommend none. The user picks in Settings. This keeps the local-first promise.
2. **Ollama first-class in v1?** Recommend yes. It costs one base URL on the shared client plus model discovery, and it is the only provider that keeps text on the machine. The manual check covers it only if the owner runs it.
3. **Title of an unlinked meeting?** Recommend: until enhancement, "Meeting <date> <time>". After enhancement, the model's `title`, as AI text the user can edit. A user-typed title always wins.
4. **Runtime language gate?** Recommend no. A short summary can misdetect and would discard a good note. Keep the language check in R16.
5. **Auto-enhance on stop, or a button?** Recommend auto, as Granola does, when a provider is enabled.

## Decisions for reconciliation

- `Notes` drops v1's `PromptTemplate` protocol (R11).
- "Section that preserves every typed note" becomes app-rendered typed notes (R5).
- Table and column names follow the [architecture doc, section 7.3](../design/oatmeal-architecture.md#73-migration-sketch). This PRD owns the `blocks` schema (R15).
