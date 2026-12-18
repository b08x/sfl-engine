# Goal: ROM schemas, relations, and repositories for the store layer

Replace all 16 hand-rolled Sequel files in `lib/sfl/store/` with ROM schemas, relations, and repositories (`rom` + `rom-sql` sharing the existing Sequel connection) — one file at a time, `bundle exec rake` green after each — while repositories keep returning plain Hashes so no call site or existing spec changes.

## Shared understanding

See [facts.md](facts.md) — 10 accepted facts covering the 9 `Pg*Repository` classes, the remaining stores/sources/support files, no hand-rolled SQL, the plain-Hash contract, explicit dry-types schemas with a migration-conformance spec, `Boot::Result` constructing the container over the single shared connection, Sequel retained, incremental rollout, mirrored specs/Zeitwerk naming, and rake green at completion.

## Execution plan

See [plan.md](plan.md) — 8 ordered steps: add gems → shared `Store::Setup` (hash-vs-struct spike first) → `Boot::Result#rom` → explicit schemas + conformance spec → incremental migration (collection repo first, `PgClauseStore` last) → `Store::Database` rework → no-raw-SQL guard spec → final gate.

## Done when

- All 10 facts in `facts.md` hold, each with its automated verification passing where selected (including the permanent no-hand-rolled-SQL guard spec).
- `bundle exec rake` (RSpec + RuboCop + Zeitwerk) is green with mirrored specs for every new/changed `lib/` file.
- The 9 repository files and the rest of `lib/sfl/store/` contain no hand-rolled Sequel dataset queries.
