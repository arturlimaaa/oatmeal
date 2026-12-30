# PRD 06: Search (M6)

> Written on 2026-10-22, before this work. The problem section describes the code on that date, not the app today. File paths and line numbers have moved since.

Module: `Search`. Reads tables owned by `HistoryStore` (dictations), `MeetingSession` (segments) and `Notes` (notes, enhanced notes).

## Problem

No attempt shipped real search.

- **Search is LIKE, not FTS5.** The code runs `LIKE '%q%'` over dictations only (`OatmealCore/Sources/HistoryStore/HistoryStore.swift:252-264`). It has no ranking, no snippets and no accent folding.
- **v1 promised FTS5 and built nothing.** `oatmeal_v1:OATMEAL_PRD_V2.md:185` says "Full-text search via SQLite FTS5". No search code exists in v1.
- **v2 searched in memory.** It ran lowercase substring matching over loaded notes and sorted hits by title, not relevance (`oatmeal_v2:Sources/OatmealCore/OatmealServices.swift:104-136`, `:261`). "reuniao" does not find "Reunião".

## Goals

1. One search field finds meetings and dictations by any word in segments, typed notes, enhanced notes or dictation text.
2. Accents are ignored. "orcamento" finds "orçamento".
3. Results are ranked, show highlighted snippets, and jump to the exact segment.
4. The index cannot drift from the data, whichever module writes.

## Non-goals

- Semantic search in v1. See the adoption criteria below.
- Chat over notes (deferred in the brief).
- Audio search.
- Filters by date, channel or app. Add them when the owner asks.
- Stemming. The built-in `porter` tokenizer is English-only (U for pt-BR), so v1 does not stem.

## Requirements

`SearchTests` sits in `OatmealCore/Tests/OatmealCoreTests/Search/`, inside `OatmealCoreTests`.

**R1. One external-content FTS5 table per source, synchronized by triggers.**

| FTS table | Content table | Indexed columns |
|---|---|---|
| `segment_ft` | `segment` | `text` |
| `note_ft` | `note` | `body` |
| `enhanced_note_ft` | `enhanced_note` | `plainText` |
| `dictation_ft` | `dictation` | `rawTranscript`, `cleanedTranscript`, `targetAppName` |

FTS5 indexes these SQLite rows, never the meeting-folder files. The rows are rebuilt from the folders after a quarantine ([architecture doc section 7.2](../design/oatmeal-architecture.md#72-meeting-folders)). Triggers keep each index in sync, not the write path. Writes come from five places: `MeetingSession`, `Notes`, `HistoryStore.upsert`, `HistoryStore.reindex` after quarantine (`HistoryStore.swift:99-112`, `:207-231`), and the meeting-folder reindex in crash recovery ([architecture doc section 7.5](../design/oatmeal-architecture.md#75-crash-recovery)). Triggers cover every writer by construction. GRDB generates them with `t.synchronize(withTable:)`, which implements the external-content trigger pattern in SQLite FTS5 §4.4.3 (GRDB 7.11.1, `GRDB/FTS/FTS5.swift:472`). The migration runs the FTS5 `rebuild` command once so existing rows are indexed (§6.12). Only final segments are stored ([architecture doc section 7.3](../design/oatmeal-architecture.md#73-migration-sketch)), so the segment trigger needs no guard. External content keys on rowid. `segment`, `note` and `enhanced_note` have an INTEGER PRIMARY KEY, so their rowids are stable. `dictation` keeps its TEXT key, and VACUUM may renumber its rowids. Rule: never VACUUM without then running `INSERT INTO dictation_ft(dictation_ft) VALUES('rebuild')`.
- Pass: `SearchTests.testInsertUpdateDeleteKeepIndexInSync` writes through each owning module's API, then queries.
- Pass: `SearchTests.testMigrationIndexesExistingRows` seeds `dictation` rows before the migration runs.
- Pass: `SearchTests.testVacuumThenRebuildKeepsDictationHits` runs VACUUM, then `rebuild`, then the dictation rows of R6.

**R2. Accent-insensitive tokenizer.** Every FTS table uses `tokenize='unicode61 remove_diacritics 2'`. Per SQLite FTS5 §4.3.1, "1" or "2" removes diacritics from Latin script characters. "1" misses code points carrying more than one diacritic. "2 ... correctly removes diacritics from all Latin characters." The default is "1" (https://www.sqlite.org/fts5.html#unicode61_tokenizer). In GRDB this is `.unicode61(diacritics: .remove)`. GRDB's default is `.removeLegacy`, which is value 1 (`GRDB/FTS/FTS5TokenizerDescriptor.swift:173`), so the option must be set explicitly. Checked on 2026-10-22 with Apple's `sqlite3` 3.51.0: `MATCH 'reuniao'` returns "Reunião sobre orçamento". The app links the system library through GRDB. The fixture test (R6) is the check for that build.
- Pass: the accent rows in R6.

**R3. Query parsing.** User input becomes `FTS5Pattern(matchingAllPrefixesIn:)` (GRDB, `GRDB/FTS/FTS5Pattern.swift:78`). Every token must match, and each one matches as a prefix: `foo bar` becomes `foo* bar*`. Input that yields no pattern returns no results. Raw input never reaches `MATCH`, so FTS5 query syntax in the input cannot cause an SQL error.
- Pass: R6 rows for `"`, `-`, `AND (`, and the empty string return an empty list without throwing.

**R4. Ranking.** Each table's hits are ordered by `bm25()`. A numerically smaller value is a better match (§5.1.1). The four tables are queried with `UNION ALL` and ordered by score. bm25 uses per-table statistics, so scores are not strictly comparable across tables. Mark the query `ponytail: cross-table bm25 is approximate; move to one contentless table with a kind column if fixture ordering proves wrong`.
- Pass: R6 checks the expected top hit for each query.

**R5. Results UI.** The search field sits in the meeting list toolbar, where [PRD 05](05-design-system-and-screens.md) places it, and `⌘K` focuses it. Results refresh 150 ms after the last keystroke (proposal, ME), capped at 50 hits (proposal, ME). They are grouped by meeting or dictation, ordered by best hit. Each hit shows its source label ("Transcript", "Your notes", "Enhanced note", "Dictation"). It shows a snippet from `snippet(table, -1, open, close, '…', 12)` (§5.1.3 allows a token count up to 64; 12 is a proposal, ME), with matches on an `oat` fill, because `oat` fails contrast as text ([PRD 05](05-design-system-and-screens.md) Accessibility). A segment hit also shows its `startSeconds` and `channel`. Clicking a segment hit opens the meeting's transcript, scrolled to that segment and highlighted. A note hit opens the note. A dictation hit opens History at that row. Dictation hits obey the existing visibility rule (`HistoryStore.swift:245-250`).
- Pass: `SearchTests.testSegmentHitCarriesMeetingIdAndStartSeconds`.
- Pass: `SearchTests.testHiddenDictationsNeverReturned` covers `silent` status and short cancels.
- Pass (manual, M6 checklist): search "orcamento", click the segment hit, and the transcript scrolls to it.

**R6. Search fixture.** `SearchTests.testFixtureQueries` builds an in-memory database through the real migrations and seeds it from `OatmealCore/Tests/Fixtures/search/seed.json`. The seed holds one en meeting, one pt-BR meeting and three dictations. A table of queries asserts expected hits, compared as whole `[SearchHit]` arrays. Rows include at least:

| Query | Expected top hit |
|---|---|
| `budget` | en segment "We need to cut the budget by ten percent" |
| `orcamento` | pt-BR segment "Precisamos revisar o orçamento" |
| `orçamento` | same segment as `orcamento` |
| `orçam` | same segment (prefix) |
| `reuniao` | pt-BR typed note "Reunião com o time de vendas" |
| `decisao lancamento` | pt-BR enhanced-note decision "Decisão: lançamento em março" |
| `cafe` | dictation "Vamos tomar um café amanhã" |
| `slack` | dictation whose `targetAppName` is Slack |
| `xyzzy` | none |
| `"`, `-`, `AND (`, empty | none, no throw |

A second case deletes the pt-BR meeting through `HistoryStore`, reruns the table, and expects its rows to return nothing.
- Pass: both cases green in `scripts/test.sh`.

**R7. One search path.** `HistoryStore.records(matching:)` drops its LIKE branch. The History window (`App/Sources/Windows/HistoryWindow.swift:383`) queries `Search` with dictation scope.
- Pass: `grep -n "LIKE" OatmealCore/Sources/HistoryStore/HistoryStore.swift` returns nothing, and History search passes the dictation rows of R6.

## Oracle

M6 is done when R6 passes in `scripts/test.sh` and the manual click-through in R5 passes. Query latency is a measurement, not a gate. `Bench` records p95 over R6's queries against a seed of 200 meetings with 500 segments each. A proposed ceiling is 50 ms (ME, unverified).

## EmbeddingGemma 2 adoption criteria

EmbeddingGemma 2 is not in v1.

**Facts (brief, research of 2026-10-13; labels as given there).**
- It is an embedding model with no speech-recognition head. It cannot transcribe.
- It has 740M parameters in total: 270M text, 170M vision, 300M audio. Output is 768 dimensions, with Matryoshka truncation to 512, 256 or 128.
- Audio input is mono 16 kHz at 25 tokens per second, with a window of about 327 s. A 30-minute meeting needs at least 6 windows (arithmetic).
- Audio is confirmed only in sentence-transformers (Python). GGUF and Ollama builds are text-only. MLX audio support is unverified. No Core ML or Swift route was found.
- The license is Apache 2.0 per the model card. The card's license link is inconsistent, so check the LICENSE file before shipping.

**Signal that justifies adoption.** The owner keeps a list of missed queries in one GitHub issue. A query counts as a miss when all of these hold:
- the wanted content exists in the database;
- the R3 prefix query does not return it in the top 10;
- respelling or adding a prefix does not fix it.

Adopt when the list holds 10 distinct misses over at least 4 weeks of use, and at least half are paraphrase or synonym misses (proposal, ME). Example: "pricing" should find "how much we charge". Plural misses ("decisões" against "decisão") count toward a stemming fix first, not toward embeddings.

**Integration path if adopted.**
1. Text only, using the 270M text configuration.
2. Embed chunks: each final segment merged up to about 30 s, each enhanced-note block, each dictation. Store a 256-dimension float32 vector as a BLOB in an `embedding` table: `kind`, `ownerID`, `model`, `dim`, `vector`.
3. Search: compute brute-force cosine similarity in Swift with Accelerate (`vDSP`) over all rows. Show the top results as a "Related" group below keyword hits. 10k chunks × 256 × 4 bytes is about 10 MB (arithmetic), which is enough for one person's notes. Mark it `ponytail: brute-force cosine; add a SQLite vector extension past about 100k chunks`.
4. Runtime: the unverified step is converting the text model to Core ML or MLX and running it in-process. The fallback is Ollama's text-only GGUF build through the existing local endpoint. That requires Ollama to be running.
5. Oracle: extend R6 with the logged miss queries. Each must return its target in "Related" within the top 5.

**Audio embeddings come second.** Embedding meeting audio needs the about-327-second windowing, a verified audio route outside Python, and kept audio. Today the brief keeps audio only for retry. Consider it only after text embeddings have closed real misses.

## Open questions (recommended defaults)

1. **Stemming for pt-BR?** Recommend no in v1. Count plural misses in the miss list. If they dominate, evaluate a custom tokenizer before embeddings.
2. **Index typed notes while the meeting is live?** Recommend yes. Triggers do it at no cost.
3. **Search titles and attendee names?** Recommend titles yes, through a fifth FTS table over `meeting.title`. Attendee names live in `meeting.calendarAttendees` ([architecture doc section 7.3](../design/oatmeal-architecture.md#73-migration-sketch)) and are indexed only if the miss list asks for them.
4. **Do enhanced-note hits outrank segment hits?** Recommend letting bm25 decide, and revisit if R6 ordering argues otherwise.
