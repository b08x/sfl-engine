# SFL Engine

[![Ruby](https://img.shields.io/badge/Ruby-4.0.4-CC342D?logo=ruby&logoColor=white)](https://www.ruby-lang.org/)
[![Python](https://img.shields.io/badge/Python-3.12-3776AB?logo=python&logoColor=white)](https://www.python.org/)
[![spaCy](https://img.shields.io/badge/spaCy-~3.8-09A3D5)](https://spacy.io/)

SFL Engine annotates text with Systemic Functional Linguistics (SFL) metadata—separating **what** a clause says from **how** it says it—and stores both as queryable columns in Postgres so retrieval can filter on stance before text reaches an LLM context window.

## Why this engine exists

Vector similarity alone pools a clause's topic and its stance into one embedding. A hedging claim and an asserting paraphrase can land close together, even though the difference between them is often the exact thing you need to query.

[Systemic Functional Linguistics](https://en.wikipedia.org/wiki/Systemic_functional_linguistics) treats each clause as doing distinct kinds of work at once, called *metafunctions*:
- **Ideational** payload: what happened (processes, participants, circumstances).
- **Interpersonal** payload: how it is presented (mood, modality, tenor, attitude).

The theory also includes a *textual* metafunction; this engine's storage split leads with the two that its retrieval hypothesis depends on:

- **Payload separation.** Ideational and interpersonal fields live in separate tables (`ideational_payloads` and `interpersonal_payloads`, migrations `002` and `003`). Retrieval can filter clauses by interpersonal values before assembling model context.
- **Clause-level units.** Storage and retrieval operate on clauses, not fixed-token chunks. One clause carries one process, its participants, its circumstances, and one stance.

A prompt instruction can only ask a model to prefer assertions over hedges. A scalar filter in `Store::PgHybridRetriever` (`lib/sfl/store/pg_hybrid_retriever.rb`) and `Retrieval::ContextSynthesizer#synthesize` (`lib/sfl/retrieval/context_synthesizer.rb`) enforces exclusion in SQL before the context window is built. That guarantee covers **exclusion**, not **annotation truth**: if Pass 2 records the wrong label, the filter excludes or admits the clause based on that mislabel.

The engine's founding bet is that structural filtering beats prompt-only steering. Its promotion condition is explicit: `rake eval:run_unseen` (`rakelib/eval.rake`) will settle the bet once it scores stance-filtered retrieval against prompt-only retrieval on the held-out set. Today it annotates held-out conversations 11–14.

### Why flattened summaries fail — and where clause-level annotation helps

Reducing speech to a flat summary has always been easy to misuse:

- **Before AI:** In the 1952 **Derek Bentley** case (pardoned 1998), a single flattened phrase (*"Let him have it, Chris"*) helped carry a murder conviction once intonation and context disappeared—and forensic linguist Malcolm Coulthard later showed the written confession didn't match Bentley's own speech patterns. In the US, Roger Shuy's *Language Crimes* documented the same pattern in interrogation transcripts: dropped hedges, merged turns, and obscured speaker attribution.
- **With AI automation:** The same failure mode now runs at software speed. In ***Williams v. State*** (Indiana Court of Appeals, July 2026), an appellate panel flagged an official trial transcript with likely AI-assisted attribution errors—the State's motion and closing argument attributed to the judge, and a defendant's objection attributed to the bailiff. In ***ATG Capital Opportunities Fund LP v. Lane*** (Delaware Court of Chancery, Aug 2026), sanitized board minutes framed a rights plan as protecting stockholders while an automated transcript captured the board calling it necessary to stay in place.

The same structural split works constructively when it preserves provenance. In counselor training, **MITI 4.2.1** (Motivational Interviewing Treatment Integrity) separates relational stance (*Empathy*, *Partnership*) from utterance-level behavior counts (*Questions*, *Reflections*, *Advising without permission*). Open annotated corpora like **AnnoMI** tag simulated therapy conversations utterance by utterance so trainees can see *how* they spoke—asking vs. directing, reflecting vs. confronting—not just what topic was covered.

In this repo, an earlier bug accidentally reproduced the flattening failure mode on a 48-turn chat export: `message_preview` fragments were sent to three generations of Claude in Langfuse while 22 `task_callback` prompts were dropped by reading flat `content` instead of `contentChunks`. All three models produced confident, grammatically consistent role stories from an export that had erased half the questions.

Three engineering rules in the current engine came directly out of that:
1. **Separate unmeasured side channels from measured clauses.** `Core::Loaders::MistralExportSource` keeps reasoning chunks and canceled/non-text callbacks out of clause metrics (`unmeasured: true`).
2. **Stop flattening sub-turns into one averaged row.** Averaging multiple callbacks and replies into a single `tenor` score describes no moment that actually happened.
3. **Preserve per-clause mood counts.** One `dominant_mood` label hides embedded interrogatives and imperatives.

## Concrete example

Take two clauses that differ only in stance (illustrative values, not captured CLI output):

| Clause | Interpersonal payload (illustrative) |
| --- | --- |
| "The migration might be safe." | modality `0.2` — hedging |
| "The migration is safe." | modality `0.9` — asserting |

A retrieval filter admitting only modality `>= 0.8` drops the hedging clause in SQL before text reaches the LLM (`Store::PgHybridRetriever`, `Retrieval::ContextSynthesizer#synthesize`). Modality values are constrained to `0.0–1.0` by `Core::Types::ModalityWeight` (`lib/sfl/core/types/modality_weight.rb`).

```mermaid
flowchart LR
  subgraph C["Two clauses"]
    A["&quot;might be safe&quot; (modality 0.2)"]
    B["&quot;is safe&quot; (modality 0.9)"]
  end
  F["SQL filter: modality >= 0.8"]
  L["LLM context window"]
  A --> F
  B --> F
  F -->|excluded| X["Dropped before assembly"]
  F -->|admitted| L
```

## How the engine works

```mermaid
flowchart LR
  In["Input file / chat export"] --> P1["Pass 1: spaCy sidecar<br/>(deterministic)"]
  P1 -->|clauses| P2["Pass 2: LLM::Engine<br/>(provenance-recorded)"]
  P1 -->|failure| Stop["Failure(:pass_one_failed)"]
  P2 --> DB[("Postgres + pgvector<br/>ideational / interpersonal<br/>+ unmeasured events")]
  DB --> Ret["PgHybridRetriever<br/>+ ContextSynthesizer"]
  Ret --> Out["Cited answer"]
```

The pipeline separates deterministic parsing from model output with an explicit boundary between Pass 1 and Pass 2 (`Core::Pipeline` in `lib/sfl/core/pipeline.rb` chains them with a `dry-monads` `.bind` ladder; a Pass 1 failure returns `Failure([:pass_one_failed, message])` and stops downstream work for that unit):

- **Pass 1 (deterministic):** A Python spaCy sidecar over NDJSON finds clauses, process types, participants, and circumstances behind a typed port so tests can swap in fakes.
- **Pass 2 (model output):** `LLM::Engine` (`lib/sfl/llm/engine.rb`) annotates mood, modality, tenor, and attitude using per-task models resolved from `SFL_TASK_*` env vars, the `task_models` table, or defaults. Batches cap at `DEFAULT_BATCH_SIZE = 40`. Provider-side failures retry with backoff via `LLM::Engine#with_retries`. Requests support parameter pinning in `LLM::StructuredClient` (`spec/llm/structured_client_spec.rb`), though re-runs are not promised to be identical; each `runs` row records the effective model per task.
- **Store:** Postgres with pgvector holds clauses, separated ideational/interpersonal payloads, embeddings, and review queues. `Store::PgClauseStore#replace_section` (`lib/sfl/store/pg_clause_store.rb`) replaces a section's clauses atomically in one transaction.
- **Retrieval:** `Store::PgHybridRetriever` runs reciprocal-rank fusion over vector and lexical search with scalar SQL filters applied before ordering, limiting, and merge. `Retrieval::ContextSynthesizer#partition_citable` excludes fallback/stub and untrusted clauses before context assembly, and `#map_citations` maps citation numbers back to real clause IDs while dropping out-of-range numbers.
- **Analysis:** `lib/sfl/analysis/` scores quality, readability, cohesion, speaker profiles, tenor shifts, topics, and disfluency over conversations, documentation, and knowledge bases.
- **Eval:** Langfuse datasets and `rakelib/eval.rake` run Pass 2 on held-out conversations 11–14.

## Design principles

1. **Defense is structural, not behavioral.** Scalar filters exclude clauses before context assembly (`Store::PgHybridRetriever`, `Retrieval::ContextSynthesizer#synthesize`).
2. **LLM output is untrusted data, never code.** Unrecognized file shapes trigger `Ingest::LoaderDrafter` (`lib/sfl/ingest/loader_drafter.rb`), which validates candidate loaders through three gates—`CLASS_NAME_PATTERN`, `RubyVM::AbstractSyntaxTree.parse` (parse, never `eval`), and `DeclaredClasses.of` under `SFL::Core::Loaders`—and writes accepted drafts to the quarantine directory `docs/ingest-review/candidates/`, which runtime never loads. Promotion into `lib/` is a manual copy. (Incident `4a53727`—one bad draft placed in `lib/` broke the suite—is why this stays permanent.)
3. **One bad input never halts the run.** `Ingest::Orchestrator#process` catches per-file errors (`Analysis::Error`, `Core::Loaders::Error`, `Core::Ports::SectionRegistry::ConflictError`, `Store::Error`, `SystemCallError`), records a `draft_failed` review entry, and continues (`spec/ingest/orchestrator_spec.rb`).
4. **Degradation is truthful.** Out-of-range values are rejected by contract (`Core::Types::ModalityWeight`) and degraded with `annotation_source: "fallback"` (`LLM::Degradation#default_interpersonal`, `lib/sfl/llm/degradation.rb`). Fallback and untrusted clauses are excluded from what retrieval cites.
5. **Determinism where rules work; models where semantics need them.** Pass 1 is deterministic parsing; Pass 2 is provenance-recorded LLM annotation.
6. **Citations are checked, not trusted.** `Retrieval::ContextSynthesizer#map_citations` maps model citation numbers to real clause IDs and drops out-of-range numbers.
7. **Configuration flows one way.** `SFL::Boot` is the only code that reads `ENV`. Other classes receive configuration as injected arguments, and `spec/tui/consolidation_spec.rb` fails on any other `ENV` read under `lib/`, `exe/`, or `rakelib/`.
8. **Review is human and named.** `TUI::Browse::Commands` (`lib/sfl/tui/browse/commands.rb`) refuses review decisions when `SFL_REVIEWER_NAME` is unset. Annotation review is read-only in the Browse tab.
9. **Naming is vocabulary.** *Collection*, *document*, *section*, and *clause* keep fixed meanings across code, specs, CLI output, and docs (enforced by convention and review, not by an automated gate).
10. **Docs are audit, not brochure.** `docs/gem-inventory.md` records what each dependency does—including ones with no active callers—with cited call sites.

## Setup

> [!NOTE]
> Portability is not finished yet. Today you run the stack locally with Ruby, Bundler, and Docker Compose. The planned packaging direction is shipping SFL Engine as a single self-contained container (using [`basecamp/once`](https://github.com/basecamp/once) or an equivalent runner).

Prerequisites: Ruby `4.0.4` (pinned in `.ruby-version`), Bundler, Docker with the compose plugin, and an LLM provider configured in `.env` (Pass 2 and `context` require one; models resolve through `SFL_TASK_*` variables).

1. Install gems:
   ```sh
   bundle install
   ```
2. Start Postgres (`pgvector/pgvector:0.8.6-pg16`, port `5433`) and Redis (`redis/redis-stack:latest`, port `6380`; RedisInsight on `8001`):
   ```sh
   docker compose up -d
   ```
   Postgres holds the entire store. Redis is provisioned by `docker-compose.yml`, and no application code in `lib/` consumes it yet.
3. Copy `.env.example` to `.env` and set the values you need.
4. Apply database migrations:
   ```sh
   bundle exec rake db:migrate
   ```
   If this step is skipped, `sfl-tui`, `sfl-analyze ingest`, and `--store` runs exit after reporting the current and latest schema versions.

`SFL::Boot` loads `.env`. Setting `SFL_AUTO_START_DOCKER=1` in the shell environment lets `exe/` scripts start the Docker services if they are stopped.

For container-based development, `docker/.devcontainer/devcontainer.json` defines a devcontainer using `mcr.microsoft.com/devcontainers/ruby:2-3.4-trixie` with a RubyMine backend. Because IDEs auto-discover devcontainer configs under `.devcontainer/` (or `.devcontainer.json` at repo root), open this path explicitly if you use it.

## Test

```sh
bundle exec rake
```

The default task runs RSpec, RuboCop, and the Zeitwerk autoload check.

Everything below this line is operational reference.

---

## Glossary

- **Collection:** a named group of documents.
- **Document:** one whole item (a paper, a transcript, or one chat conversation).
- **Section:** a segment of a document (a heading block or one speaker turn), identified by `section_id` (e.g., `notes-3f9a1c2e#turn-3`).
- **Clause:** what annotation produces from a section. Each clause row carries the `section_id` of its section.

## Collections, documents, sections, and runs

Storage nests four records—`collections` → `documents` → `sections` → `clauses`—with a `runs` row tracking every stored write.

- `sfl-analyze ingest <path> --collection NAME` creates `NAME` if missing and stores clauses, documents, and sections under it. Without `--collection`, the name defaults to the basename of `<path>`. `conversation --store` and `documentation --store` accept the same flag.
- **Section ID stability.** `Core::Loaders::FileId` builds the prefix before `#` from the basename plus the first 8 hex digits of the SHA-256 of the file path (`DIGEST_LENGTH = 8`). Two files with the same basename get distinct IDs; re-ingesting a file keeps its IDs.
- **Conflicts by ingest path.** A `section_id` already stored under another document raises `Core::Ports::SectionRegistry::ConflictError`.
  - In `Ingest::Orchestrator` and `SFL::CLI`, `ConflictError` stops that file and records a `draft_failed` review entry; units stored before the conflict remain stored.
  - In `Analysis::KnowledgeBaseSource#compile_artifacts`, a broad `rescue => e` catches any `StandardError`, appends the failure to `skipped`, prints a warning, and continues with the file's remaining units.
- **Path normalization.** `ingest` expands `<path>` to an absolute path, so `notes`, `./notes`, and `/abs/notes` produce the same `document_key` and `section_id` values.
- **Unrecognized file shapes.** `Ingest::LoaderDrafter` runs three gates before writing a candidate `.rb` file to `docs/ingest-review/candidates/` and a review doc to `docs/ingest-review/`: G1 checks `CLASS_NAME_PATTERN` (raises directly without writing `-invalid.md`), G2 runs `RubyVM::AbstractSyntaxTree.parse`, and G3 checks `DeclaredClasses.of(ast)` under `SFL::Core::Loaders` (G2 and G3 write `<stem>-invalid.md` on failure). Nothing registers automatically.
- **Collection names.** Trimmed, case-preserving, unique ignoring case. Empty names are rejected.
- **Unmeasured side-channel events (migration `023`).** `reasoning_events` and `interaction_events` store chunks with no SFL grammar to measure, forced to `unmeasured: true` and linked to `documents` via `document_id` (`on_delete: :cascade`).
  - Persist them with `--store`. Without `--store`, `event_repo` and `document_repo` stay unset and no rows are written.
  - Re-running a document with `--store` replaces both channels atomically per document (`Store::PgEventRepository#replace_for_document`).
  - `Analysis::Engine#persist_side_channel_events` skips the write if `units` is empty, if the source does not respond to `reasoning_events` or `interaction_events`, or if no `documents` row exists for the first unit's `document_key`.
  - `reasoning_events_for`, `interaction_events_for`, and `canceled_callbacks_for` return rows ordered by `(parent_turn_number, chunk_index, id)`.
- **Nesting.** Markdown sections nest by heading level (`Core::Loaders::HeadingTree.nest`). Canvas sections are always level 1 headings with no parent (`Core::Loaders::CanvasSource`). Turn sections have no parent; their label is the speaker.
- **Moving documents.** Ingesting a `document_key` that exists in another collection moves it with its sections and logs a `document moved` warning naming both collections. Re-ingesting into the same collection replaces its sections and clauses.
- **Legacy backfill.** Migration `016` places pre-collection clauses into a collection named `legacy` (one document per `section_id` prefix before `#`).
- **Purging.** `bundle exec rake db:purge_collection[NAME]` (`rakelib/db.rake`) deletes a collection with its documents, sections, clauses, and cascaded side-channel events.
- **Model catalog.** `bundle exec rake models:refresh` (`rakelib/models.rake`) updates `models` from `ruby_llm`, Ollama, and OpenRouter. Missing models are marked unavailable and kept; if a provider listing fails, that provider's rows stay unchanged and the task exits non-zero.
- **Run heartbeats.** Stored runs write a `runs` row keyed by `SFL_RUN_ID`. `CLI::PgRunProgressSink` writes heartbeats every `5` seconds (`HEARTBEAT_SECONDS = 5`). `Core::RunState` marks a running row `stalled` after `30` seconds without a heartbeat (`STALL_AFTER_SECONDS = 30`), and `dead` when its PID no longer exists.

## Chat exports and disfluency

`Core::Loaders::MistralExportSource` (`lib/sfl/core/loaders/mistral_export_source.rb`) walks `contentChunks` in order, falling back to flat `content` when `contentChunks` is absent or empty:

- **Sub-turns.** On each `task_callback`, an assistant sub-turn is emitted whenever the buffered text plus question is non-empty (regardless of status). A user sub-turn is emitted only when `status == "submitted"` and the reply is non-empty. Canceled callbacks and `tool_call`, `inline_tag`, or `compaction` chunks go to `interaction_events`.
- **Reasoning side channel.** Chunks with `_context.type == "reasoning"` are excluded from measured turn text and stored in `reasoning_events`.
- **Provenance and ordering.** Sub-turns retain integer `turn_id` values and attach `display_turn_id` (e.g., `18.1`, `18.2`), `parent_msg_id`, `chunk_index`, `turn_origin`, and `timestamp_inherited` in unit metadata. Order sub-turns by chunk order, not timestamp.
- **Per-clause mood counts.** `Analysis::Engine` computes `mood_counts` per turn (and `clause_mood_distribution` on speaker profiles) alongside `dominant_mood`, preserving embedded interrogatives and imperatives.
- **Cause-neutral disfluency flag.** `Analysis::DisfluencyScorer` (`lib/sfl/analysis/disfluency_scorer.rb`) counts filled pauses (`/\b(?:uh|um|er|erm)\b/i`) and word cutoffs (`/\b[a-z]+-\s/i` — note the trailing `\s`, so a cutoff at end-of-string is not matched). When `markers >= 2` and `rate >= 0.03`, it sets `flag: "high"` and `metrics_confidence: "low"`. It does not mutate tenor or modality scores and does not infer dictation or intent; a zero count does not prove typed input, because upstream processors can strip fillers.

In Pass 1 (`lib/sfl/core/pass_one/`), `MarkdownStripper` strips escaped punctuation, HTML comments, code fences, table separators, horizontal rules, heading/blockquote/list prefixes, backticks, and inline formatting. `PassOne::Engine` splits text on `/\n{2,}/`; when `paragraphs.size > 1`, it parses each paragraph separately and reindexes `sentence_index` sequentially from `0` so unpunctuated turns do not merge into one clause.

## Entry points

| Command | Purpose |
| --- | --- |
| `bundle exec exe/sfl-analyze` | CLI with `conversation`, `documentation`, `knowledge-base`, `ingest`, `context`, and `narrate` subcommands (`lib/sfl/cli.rb`). |
| `bundle exec exe/sfl-api` | HTTP API server (`lib/sfl/api/server.rb`), flat 9-route dispatch table, default `0.0.0.0:3001`. |
| `bundle exec exe/sfl-tui` | Terminal UI (`ratatui_ruby`) for browse, review, select, export, search, runs, and models. |

Run `exe/sfl-analyze --help` for full flags.

`narrate` generates `narrative_report.md` from a saved `conversation_analysis.json` without Postgres (requires an LLM provider; pass `--disable-tracing` to skip Langfuse):

```sh
bundle exec exe/sfl-analyze narrate <report.json> [--output-dir DIR] [--disable-tracing]
```

If `--output-dir` is omitted, `narrative_report.md` is written next to `<report.json>`. `Analysis::NarrativeGenerator::Digest.from_json` includes `reasoning_events` and `interaction_events` when present in the JSON. The command exits `1` on failure.

## Terminal UI

`exe/sfl-tui` has four tabs (`1`–`4`): **Browse**, **Search**, **Runs**, and **Models**.

- **Runs** lists the 50 newest `runs` rows, re-read every 2 seconds, marking stalled and dead runs.
- **Models** shows each task's effective provider, model, and resolution source (`env`, `db`, or `default`):
  1. `SFL_TASK_<TASK>_MODEL` (locked row showing the variable name)
  2. `task_models` table row
  3. default
  Press `Enter` on a task to pick a capable model (embedding for `embedding`, chat for others); `Enter` saves to `task_models`; `Esc` returns. Press `r` to refresh `models`. Unavailable assigned models show `! unavailable`.
- **Browse** displays collections, documents, and nested sections on the left, clauses in the middle, and details on the right.
  - `↑`/`↓` move, `Tab` toggles tree vs. clause list, `Enter` expands/collapses.
  - `f` cycles status filter: all, pending review, accepted, rejected.
  - Content-review items show `[R]`. `A` approves, `R` rejects, `E` edits in `$VISUAL`/`$EDITOR` and recompiles the section (logged as a `recompile` run), `o` opens an image item (`kitten icat` inside kitty, `xdg-open` outside). Decisions fail if `SFL_REVIEWER_NAME` is unset.
  - Annotation-review items show `[A]` and are read-only in Browse.
  - `Space` selects the focused row and descendants (`[~]` for partial parent selection), `a` selects the current level, `Esc` clears.
  - `e` exports selected clauses (`j` JSONL, `m` Markdown) once each to `<collection>-<timestamp>.jsonl|md` under `SFL_EXPORT_DIR` (default `./output/exports`), recorded as an `export` run.
- **Search** (`/` to type, `Enter` to run) queries stored clauses and displays collection, document, and section per hit.
- **Ingest launcher** (`i` from any tab): Path, Collection (blank defaults to path basename), and Flags (`--output-dir DIR`, `--disable-tracing`; unknown flags are refused). Inside kitty (`KITTY_WINDOW_ID` set and `KITTY_LISTEN_ON` reachable), ingest opens in a new kitty tab; otherwise it spawns as a detached child logging to `SFL_INGEST_LOG_DIR/ingest-<run id>.log` (default `./output/logs`) and switches to Runs.

Press `q` or Ctrl-C to quit. The bottom line lists keys for the active tab.

## Logging

All configuration comes from environment variables documented in `.env.example` and read only in `SFL::Boot` (`lib/sfl/boot.rb`):

- `SFL_LOG_TARGET`: comma-separated list of `stderr`, `journald` (default: `stderr`). Unknown names raise `Boot::Error`. Listing `journald` without `/run/systemd/journal/socket` raises `Boot::Error` with no fallback to stderr.
- `SFL_LOG_LEVEL`: `debug`, `info`, `warn`, `error`, or `fatal`.
- `SFL_RUN_ID`: attached to every log line (`run_id=...` on stderr, `SFL_RUN_ID` in journald) and passed to `LLM::Tracing.configure` as `session_id` (`langfuse.session.id`). Generated per process when unset. `rake eval:run_unseen` sets one per item.
- In a terminal, foreground ingest or annotation runs render a full-screen dashboard (`SFL::Dashboard`). Ctrl-C sets the stop flag; a second Ctrl-C exits immediately.
- Outside a terminal, the CLI writes `progress turn=N total=M` to stderr after each finished turn regardless of `SFL_LOG_TARGET`.

```sh
SFL_LOG_TARGET=stderr,journald bundle exec exe/sfl-analyze conversation input.jsonl
journalctl SFL_RUN_ID=<id>
```

## Eval tasks

- `rake eval:build_narrative_dataset`: loads narrative digests into Langfuse.
- `rake eval:setup_langfuse`: creates score configs and annotation queues.
- `rake eval:run_unseen`: runs Pass 2 on held-out conversations 11–14 and writes `output/eval/nd-<n>/`.

## Directory layout

```text
exe/                executables
lib/sfl/boot.rb     configuration and wiring (only code that reads ENV)
lib/sfl/boot/       boot helpers and task model resolution
lib/sfl/chat/       chat session support
lib/sfl/cli.rb      sfl-analyze CLI entry module
lib/sfl/cli/        CLI helpers (progress bars, stop flag, run sink)
lib/sfl/core/       types, ports, Pass 1, pipeline, loaders
lib/sfl/dashboard/  full-screen terminal dashboard
lib/sfl/docker_services.rb  Docker Compose auto-start helper
lib/sfl/llm/        LLM engines, signatures, structured client
lib/sfl/store/      Sequel repositories for Postgres and pgvector
lib/sfl/retrieval/  context synthesis
lib/sfl/analysis/   analysis engines, scorers, narrative generator
lib/sfl/ingest/     ingest orchestration, rules, loader drafter
lib/sfl/formatters/ output formatters
lib/sfl/eval/       Langfuse client and eval runner
lib/sfl/api/        HTTP API
lib/sfl/tui/        terminal UI (ratatui_ruby)
lib/sfl/export/     JSONL and Markdown export of selected clauses
rakelib/            rake tasks
spec/               RSpec specs
docker/             Dockerfile, devcontainer, and DB init script
```

## Where to go from here

- `goals/` — feature goals, fact lists, and per-goal `decisions.md` files.
- `features/qa-procedure.md` — manual QA procedure covering the Gherkin scenarios in `features/`.
- `docs/ingest-review/` — loader-draft provenance, gate outcomes, and supersession trail.
- `docs/gem-inventory.md` — dependency audit.
