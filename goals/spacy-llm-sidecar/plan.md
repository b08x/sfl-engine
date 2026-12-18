# Plan: spacy-llm in the spaCy sidecar

## Solution approach

Reframe the sidecar as a **container service**: replace the NDJSON stdio pipe with a **FastAPI + Pydantic** HTTP service (`sidecar/` app, run by uvicorn) where Pydantic request/response models give strict input validation for free, add pinned `spacy-llm` for four tasks (raw, NER, textcat, rel) behind an OpenAI-compatible REST backend, and turn `SpacySidecarParser` into an HTTP client. Failure semantics are split by layer: **transport failures keep the existing restart-and-replay-once** behavior (process death, connection refused/reset), while **LLM/task failures fail the run with `SidecarError`** (fact 5) — no silent degradation to deterministic-only output. `SFL::Boot` resolves model + credentials through the existing `TaskModelResolver` chain and hands them to the subprocess via the existing `pass1_env` merge. A new `Core::Ports` interface exposes the sidecar annotation surface, and `SFL::LLM` config is refactored so engine and sidecar share task/model resolution.

## Ordered steps

### 1. Pin dependencies (facts: 7)
- **Files:** `bin/setup-python`, `sidecar/Dockerfile`
- Add pinned requirements next to `SPACY_REQUIREMENT` (`bin/setup-python:31`) and in the Dockerfile's `pip install` line (currently `spacy~=3.8`): `spacy-llm`, plus the service stack `fastapi`, `uvicorn`, `pydantic`.
- Env override seam already exists (`SFL_SPACY_REQUIREMENT`); document any new `SFL_*` var in `.env.example` (AGENTS rule).
- **Verify:** `bin/setup-python` re-run; `docker build -f sidecar/Dockerfile sidecar/`; `grep` confirms pins in both files.

### 2. FastAPI container service in the sidecar (facts: 1, 2, 5)
- **Files:** `sidecar/spacy_sidecar.py` (app + `uvicorn.run` entrypoint, or split `sidecar/app.py`)
- **Pydantic models** define the wire contract: `ParseRequest {id, text, section_id}`, `LlmRequest {id, text, task, labels?}`, `Clause/Token` response models — invalid input is a 422 from Pydantic, never a crash (keeps the "malformed request must not crash the server" guarantee, now enforced by validation).
- `GET /healthz` → `200 {"type":"ready","model":...}` only after the spaCy model has loaded (replaces the startup `ready` line; Ruby polls it within 30s).
- `POST /parse` → existing `parse_text`/`build_clause` logic, identical clause JSON contract (so `Types::SyntacticClause` and its specs don't change).
- `POST /llm` → spacy-llm tasks; response `{"id", "type": "llm_annotations", "task", "results": [...]}`.
- `--host 127.0.0.1 --port <N>` args (uvicorn flags or app config); **LLM/task errors** → HTTP 500 `{"error": "..."}` (no silent degradation, fact 5).
- Serialize spaCy access (FastAPI runs handlers on an event loop / threadpool): a lock around `nlp(...)` mirrors the Ruby-side `@mutex`; do not expose concurrent spaCy calls until proven safe.
- **Verify:** `python3 -m py_compile sidecar/spacy_sidecar.py`; manual run (`uvicorn`/script) + `curl /healthz`, `curl -X POST /parse` with sample text, `curl` a malformed body expecting 422.

### 3. spacy-llm task/model wiring (facts: 3, 4)
- **Files:** `sidecar/spacy_sidecar.py` (or new `sidecar/spacy_llm_config.py` — Python, no Zeitwerk constraint)
- Build the `llm` component via spacy-llm's registries for the four accepted tasks; backend = OpenAI-compatible REST (base URL + key + model from env set by Boot).
- **Known risk:** spacy-llm's built-in REST model factories may not accept an arbitrary `base_url`; fallback is a small custom `@registry.llm_models` factory (~30 lines) — declare it explicitly as custom logic, not a library feature.
- **Verify:** run with a fake key → expect strict 500; run with a live key → structured JSON for each task (manual).

### 4. Ruby HTTP client (facts: 1, 2, 5)
- **Files:** `lib/sfl/core/pass_one/spacy_sidecar_parser.rb`, `spec/core/pass_one/spacy_sidecar_parser_spec.rb`
- Keep `Open3` spawn with `pgroup: true` (Ctrl-C isolation for `CLI.install_interrupt_trap`); reserve a free port (`TCPServer.new(0)`), pass `--host/--port`.
- Readiness: poll `GET /healthz` with `Timeout` at 30s (`STARTUP_TIMEOUT_SECONDS`), raise `SidecarError` on timeout/exit (fact-2).
- `parse` → `POST /parse` via `Net::HTTP`. **Keep the existing restart-and-replay-once** (`fail_or_retry`): transport failures — connection refused/reset, `EPIPE`, process death, malformed/empty response — restart the subprocess and replay the request exactly once, then raise `SidecarError`. **LLM/task errors** (500 error body from `/llm`, LLM timeouts) raise `SidecarError` immediately without a restart (fact-5: the run fails, no silent degradation — a restart can't fix a bad key or a rejected prompt).
- `close` → terminate the process group (stdin-close shutdown no longer applies).
- **Verify:** `bundle exec rspec spec/core/pass_one/spacy_sidecar_parser_spec.rb` against a fake in-process HTTP sidecar; `bundle exec rake`.

### 5. Boot env wiring (fact: 6)
- **Files:** `lib/sfl/boot.rb`, `lib/sfl/boot/result.rb`, `.env.example`
- Resolve backend base URL / API key / model name (env → `task_models` row → default, via existing `Boot::TaskModelResolver`); extend `pass1_env` with the sidecar-facing names and `pass1_command` with `--port`.
- Only `SFL::Boot` reads ENV (enforced by `spec/tui/consolidation_spec.rb`).
- **Verify:** `bundle exec rspec spec/boot/`; `bundle exec rake` (consolidation spec fails on any stray `ENV` read or undocumented `SFL_*`).

### 6. New Port + LLM engine refactor (fact: 8)
- **Files:** new `lib/sfl/core/ports/sidecar_annotator.rb`, `lib/sfl/llm/config.rb`, `lib/sfl/llm/task_config.rb`, `lib/sfl/llm/engine.rb` (+ mirrored specs)
- Port defines the sidecar annotation surface (e.g. `annotate(text, tasks:) -> Hash`), implemented by the HTTP client alongside the unchanged `Ports::SyntacticParser` clause contract.
- Refactor `SFL::LLM` config so task/model resolution objects are shared between `LLM::Engine` and the sidecar env builder (one source of truth, no duplicate model-name logic).
- **Verify:** new mirrored specs; `bundle exec rake` (Zeitwerk check catches naming mistakes).

### 7. Feature file (fact: 10)
- **Files:** `features/spacy_llm_sidecar.feature`
- Gherkin scenario for the LLM-annotated sidecar flow; repo convention ships no step definitions (external gates run cucumber).
- **Verify:** file exists and passes review against `features/qa-procedure.md` style.

### 8. Final gate (fact: 9)
- **Verify:** `bundle exec rake` (RSpec + RuboCop + Zeitwerk), `bundle exec bundler-audit check`, every changed `lib/` file has a mirrored spec.

## Risks / open questions

- **spacy-llm health:** verify maintenance status and a version compatible with `spacy~=3.8` *before* step 1; if incompatible, stop and re-plan (this is the load-bearing assumption of the whole goal).
- **OpenAI-compatible base URL:** may require the custom registry factory (step 3) — a documented limitation, not a bug.
- **Docker path:** Dockerfile header and parser comment document `docker run -i --rm sfl-spacy-sidecar` stdio usage; no code builds that command today (comments/examples only), but both must move to `-p 127.0.0.1:PORT:PORT` publishing.
- **Failure-semantics split must stay legible:** restart-and-replay guards *transport* failures (kept per review feedback); strict `SidecarError` guards *LLM/task* failures (fact 5). The boundary (an HTTP 500 with an error body is an LLM failure, a connection refused is transport) needs explicit tests in the parser spec so the two don't blur.
- **Service-stack pins:** `fastapi`/`uvicorn`/`pydantic` are new runtime deps — pin compatible versions alongside `spacy~=3.8` and re-check on upgrades (Python side; `bundler-audit` covers only the Ruby bundle).
- **Port TOCTOU:** Ruby reserves a free port, sidecar binds it — small race on localhost; mitigate by retrying launch once, else raise `SidecarError`.
