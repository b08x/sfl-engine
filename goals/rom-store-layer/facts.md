# Facts

- Each of the 9 Pg*Repository classes (annotation_review, collection, document, ingest_review, model, review_queue, run, section, graph) is implemented as a ROM repository.
- The rest of lib/sfl/store/ (PgClauseStore, PgEmbeddingStore, PgHybridRetriever, PgBrowseSource, PgSectionRegistry, clause_filters, collection_purger, embedding_redriver) is reimplemented on ROM relations, leaving no hand-rolled Sequel dataset queries in those files.
- The 9 repository files contain no hand-rolled SQL after the migration.
- ROM repositories return plain Hashes, so existing call sites and specs work unchanged.
- Explicit ROM schema classes with dry-types are defined per table, and a spec checks them against the migrations.
- Boot::Result constructs the full ROM container from the existing Sequel database and exposes it alongside db; Store::Database reworked so ROM shares the single connection (no second pool).
- The sequel gem stays in the Gemfile (rom-sql depends on it) and rubocop-sequel still applies.
- Migration is incremental: one repository at a time, with bundle exec rake green after every step.
- Every new or changed file under lib/ has a mirrored spec, and Zeitwerk file names match constants.
- bundle exec rake (RSpec + RuboCop + Zeitwerk) passes when the migration is complete.
