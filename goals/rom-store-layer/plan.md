# Plan: ROM schemas, relations, and repositories for the store layer

## Solution approach

Add `rom` + `rom-sql` while keeping `sequel` (verified: `ROM::SQL::Gateway#connect` **reuses an existing `Sequel::Database` instance**, so ROM shares the single connection/pool — including the `fiber_concurrency` extension and UTC timezone settings — with no second pool). Build one ROM container from the existing db, define explicit dry-types schemas per table, then migrate the 16 `lib/sfl/store/` files incrementally — one repository at a time, `bundle exec rake` green after each — with repositories materializing **plain Hashes** so call sites and specs stay unchanged.

**Design point satisfying facts 4 + 6 together:** repositories keep their current `initialize(db)` signatures (call sites like `api/context.rb:62`, `cli.rb:546`, `tui/app.rb:46` stay byte-identical), and a memoized `Store::Setup.for(db)` returns the shared ROM container for that db instance; `Boot::Result#rom` exposes the same container (built through the same path) for callers/tests that want it. No call-site edits, one container per db.

**Fact-4 caveat to resolve in step 2:** ROM relations map to plain hashes by default, but repositories default to `ROM::Struct` — the repo layer must materialize via relations (or configure hash mapping) or every existing spec breaks. Confirm the exact API (`repo.as(:hash)` vs relation-based reads) against `/hanakai-rb/rom` + `/websites/hanakai_learn_rom` docs during step 2 before migrating anything.

## Ordered steps

### 1. Add gems (fact: 7)
- **Files:** `Gemfile`, `Gemfile.lock`
- Add `gem "rom"` and `gem "rom-sql"` (pin versions; check `bundle exec bundler-audit check` first/after).
- **Verify:** `bundle install`; `bundle exec ruby -e 'require "rom/sql"'`; `bundle exec rake` green; `bundle exec bundler-audit check`.

### 2. ROM setup shared with the Sequel db (facts: 4, 6)
- **Files:** new `lib/sfl/store/setup.rb` (`Store::Setup.call(db)` → `ROM::Container`, memoized per db instance), `spec/store/setup_spec.rb`
- `ROM::Configuration.new(:sql, db)` — gateway reuses the instance (gateway.rb verified). Preserve `db.extension :pg_json`, `timezone = :utc`, `pool_class: :timed_queue` (they live on the shared db, untouched).
- Resolve the hash-vs-struct repository mapping question here, with a spike spec proving `find`/`list` return the exact Hash shapes current specs expect (same key sets, `nil` on miss, `Time` values UTC).
- **Verify:** `bundle exec rspec spec/store/setup_spec.rb`; `bundle exec rake`.

### 3. Boot::Result gains `rom` (fact: 6)
- **Files:** `lib/sfl/boot.rb` (around lines 110/494), `lib/sfl/boot/result.rb` (+ mirrored specs)
- Build/expose the container alongside `db` only when `require_db:`; document the field in the Result doc comment (existing convention).
- **Verify:** `bundle exec rspec spec/boot/`; `bundle exec rake` (the ENV/consolidation spec guards `SFL_*` names).

### 4. Explicit schemas + migration conformance spec (fact: 5)
- **Files:** new `lib/sfl/store/schemas/*.rb` (one per table: collections, documents, sections, clauses, embeddings, annotation_reviews, review_queue, ingest_review_entries, runs, models, task_models, ideational/interpersonal payloads), `spec/store/schemas_spec.rb`
- Explicit `schema` blocks with dry-types attributes derived from the 20 migrations (no inference).
- Conformance spec: compare each schema's attributes against `db.schema(:table)` (names + coarse types) so drift fails CI.
- **Verify:** `bundle exec rspec spec/store/schemas_spec.rb`; `bundle exec rake`.

### 5. Incremental repository migration (facts: 1, 3, 4, 8, 9)
One commit per file, existing mirrored spec must pass **unchanged** after each swap (that spec is the Hash-contract guard, fact 4):

| # | File | Spec guard |
|---|------|-----------|
| 1 | `pg_collection_repository.rb` (40 lines, has case-insensitive `lower(name)` lookup + unique-violation retry) | `pg_collection_repository_spec.rb` |
| 2 | `pg_document_repository.rb` | `pg_document_repository_spec.rb` |
| 3 | `pg_section_repository.rb` | `pg_section_repository_spec.rb` |
| 4 | `pg_run_repository.rb` (write path used by `PgRunProgressSink`) | `pg_run_repository_spec.rb` |
| 5 | `pg_model_repository.rb` (jsonb columns) | `pg_model_repository_spec.rb` |
| 6 | `pg_annotation_review_repository.rb` | `pg_annotation_review_repository_spec.rb` |
| 7 | `pg_ingest_review_repository.rb` | `pg_ingest_review_repository_spec.rb` |
| 8 | `pg_review_queue_repository.rb` | `pg_review_queue_repository_spec.rb` |
| 9 | `pg_graph_repository.rb` | (graph repo spec) |

Then the non-repository stores/sources (fact 2), same one-at-a-time rule: `pg_section_registry.rb` → `pg_browse_source.rb` → `pg_embedding_store.rb` (pgvector) → `pg_hybrid_retriever.rb` (trgm/vector scoring) → `pg_clause_store.rb` (355 lines, jsonb + upserts — **last**, riskiest) → support files `clause_filters.rb`, `collection_purger.rb`, `embedding_redriver.rb`.
- **Verify per step:** `bundle exec rspec spec/store/<mirrored_spec>.rb` unchanged-green, then full `bundle exec rake`.

### 6. Rework `Store::Database` connection handling (fact: 6)
- **Files:** `lib/sfl/store/database.rb`, `spec/store/database_spec.rb`
- Keep `connect` as the single connection entry point; document/guard that ROM must be built from its return value (`Store::Setup.for(db)`), not a second `Sequel.connect`.
- **Verify:** `bundle exec rspec spec/store/database_spec.rb`; `bundle exec rake`.

### 7. No-hand-rolled-SQL enforcement (facts: 2, 3)
- **Files:** new spec (e.g. `spec/store/no_raw_sql_spec.rb`)
- Static check: the 9 repo files (then the rest of `lib/sfl/store/` except `database.rb`/`setup.rb`) contain no `@db[`, `Sequel.function`, `Sequel.dataset`, or raw `.where(` dataset chains — they must go through relations. Encodes facts 2–3 as a permanent guard instead of a one-time claim.
- **Verify:** `bundle exec rspec spec/store/no_raw_sql_spec.rb`; full `bundle exec rake`.

### 8. Final gate (facts: 9, 10)
- **Verify:** `bundle exec rake` green; every new/changed `lib/` file has a mirrored spec; Zeitwerk check passes (part of rake).

## Risks / open questions

- **Hash contract drift (highest risk):** ROM `insert` returns differ from Sequel's `insert` (id vs row), `first`/`all` key sets may differ (e.g. `Sequel::Postgres::JSONBHash` vs plain Hash), and `nil`-on-miss semantics must hold. Mitigation: unchanged existing specs per step + the step-2 spike; do not proceed past a red spec.
- **Abstraction leak on complex queries:** `PgClauseStore`/`PgHybridRetriever` use jsonb operators, `pgvector` distance, `pg_trgm` scoring and `ON CONFLICT` upserts — ROM's relation DSL may need Sequel expressions inside relation blocks (rubygemdb rates rom's abstraction-leak risk *high*). If a query fights the DSL, keep it as a custom relation method with a comment — declared custom logic, not a gem capability.
- **Unique-constraint retries:** `find_or_create` patterns rescue `Sequel::UniqueConstraintViolation`; that rescue must survive the ROM wrapping (it still raises from the shared connection).
- **Version pins:** `rom`/`rom-sql` versions must be checked against `bundler-audit` and Ruby version in use.
- **Scope size:** this is 16 files + schemas + wiring; the incremental order front-loads risk (collection repo first, clause store last) so a stop-anywhere point always leaves a green tree.
