# Goal: spacy-llm in the spaCy sidecar

Reframe the spaCy sidecar as a FastAPI + Pydantic container service that runs spacy-llm tasks (raw prompt, NER, text classification, relationship extraction) against an OpenAI-compatible REST backend, replacing the NDJSON stdio pipe with HTTP — with transport failures keeping restart-and-replay-once and LLM/task failures failing the run with `SidecarError`.

## Shared understanding

See [facts.md](facts.md) — 10 accepted facts covering the HTTP interface, readiness endpoint, four tasks, backend configuration, strict LLM failure, Boot env wiring, pinned dependencies, the new Port + LLM engine refactor, rake green with mirrored specs, and the cucumber feature file.

## Execution plan

See [plan.md](plan.md) — 8 ordered steps: pin deps → FastAPI service → spacy-llm wiring → Ruby HTTP client (restart-and-replay retained for transport) → Boot env → Port + engine refactor → feature file → final gate.

## Done when

- All 10 facts in `facts.md` hold, each with its automated verification passing where selected.
- `bundle exec rake` (RSpec + RuboCop + Zeitwerk) is green with mirrored specs for every changed `lib/` file.
- `features/spacy_llm_sidecar.feature` exists and describes the LLM-annotated flow.
