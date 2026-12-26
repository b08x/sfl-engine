# frozen_string_literal: true

require "optparse"
require "json"
require "fileutils"
require "timeout"

module SFL
  # sfl-analyze command line interface. Owns argv parsing, terminal
  # output, and exit codes — and nothing else. All logic lives in
  # Boot/Core::Pipeline/Analysis::Engine/Analysis::KnowledgeBaseSource/
  # Analysis::NarrativeGenerator/Ingest::Orchestrator/
  # Retrieval::ContextSynthesizer; `.parse` is a pure function so it is
  # testable without touching a database or LLM.
  #
  # Implements six subcommands: `conversation`, `documentation`,
  # `knowledge-base`, `ingest`, `context`, and `narrate`. The terminal
  # UI lives separately at `exe/sfl-tui` (`lib/sfl/tui/`), and chat
  # session support lives under `lib/sfl/chat/`.
  # rubocop:disable Metrics/ModuleLength -- an entry point's job is argv parsing,
  # per-subcommand run_* drivers, the shared wiring factory, and small helpers
  # (progress printers, interrupt trap, report/narrative writers). StopFlag owns
  # its own file as a separable concern; this is what remains after that split.
  module CLI
    class UsageError < SFL::Error; end

    USAGE = <<~TEXT
      Usage: sfl-analyze <subcommand> <input> [options]

      Subcommands:
        conversation <input>         Analyze a JSONL conversation, or a subtitle
                                      file (.srt/.vtt/.ass) treated as a
                                      single-conversation transcript — or a folder
                                      of any of these (one report per file, in
                                      subdirectories of --output-dir named after
                                      each file)
        documentation <path>         Analyze a markdown/PDF file or directory
        knowledge-base <path>        Assess a KB directory for migration —
                                      classifies artifacts, scores quality,
                                      and produces a migration manifest
        ingest <path>                Walk a file or directory, classify each
                                      file, and dispatch it into the
                                      conversation/documentation/knowledge-base
                                      pipelines — or queue low-confidence/
                                      unrecognized files for review. Stores
                                      clauses, documents and sections.
        context "<query>"            Query stored clauses, synthesize an answer
        narrate <report.json>        Generate narrative_report.md from a saved
                                      conversation_analysis.json (no Postgres)

      Common options:
        --output-dir DIR             Where to write reports [./output/latest]
        --disable-tracing            Skip OpenTelemetry/Langfuse tracing setup

      conversation/documentation:
        --pass1-only                 Skip LLM annotation (placeholder values)
        --narrative                  Also generate narrative_report.md (LLM)
        --topics N                   Number of topics for LDA; 0 = HDP (auto-discover)
        --resume                     Reuse cached Pass 2 results from previous runs
        --store                      Persist clauses + embeddings for `context`
        --collection NAME            Collection for stored documents
                                      [basename of <input>]
        --allow-fallback             Exit 0 even when Pass 2 fell back to
                                      placeholder values for some clauses.
                                      OFF by default: a report whose tenor/
                                      modality scores are placeholders is a
                                      failed run, not a successful one, and
                                      must not be mistaken for one by a
                                      script reading the exit code.

      ingest:
        --collection NAME            Collection to add documents to; created
                                      if missing [basename of <path>]

      knowledge-base:
        --store                      Persist clauses + embeddings for `context`
        --images / --no-images       Analyze image files via vision LLM (default off)
        --vision-model MODEL         Vision LLM model id (currently informational
                                      only — see LLM::ChatFactory#for's known limitation
                                      noted in #build_kb_source below)
        --resume                     Reuse cached Pass 2 results from previous runs
        --annotated                  Also write annotated/*.md

      context:
        --mood MOOD                  declarative|interrogative|imperative|exclamative
        --min-tenor F  --max-tenor F
        --min-modality F  --max-modality F
        --limit N                    Max clauses to retrieve [10]
    TEXT

    DEFAULT_OUTPUT_DIR = "./output/latest"

    # Failures convert_files records against one conversation file instead of ending the batch.
    FILE_ERRORS = [
      Analysis::Error,
      Core::Loaders::Error,
      Core::Ports::SectionRegistry::ConflictError,
      Store::Error,
      Timeout::Error,
      LLM::Error,
    ].freeze

    # @param argv [Array<String>]
    # @return [Hash] {command:, input:, options:}
    module_function def parse(argv)
      argv = argv.dup
      command = argv.shift&.tr("-", "_")&.to_sym
      unless %i[conversation documentation knowledge_base ingest context narrate].include?(command)
        raise UsageError, "Unknown subcommand: #{command}\n\n#{USAGE}"
      end

      input = argv.shift
      raise UsageError, "#{command} requires an input argument\n\n#{USAGE}" if input.nil? || input.start_with?("--")

      options = __send__(:"parse_#{command}_options", argv)
      { command:, input:, options: resolve_collection(options, input) }
    end

    # `--collection` defaults to the basename of the input path and must not be
    # empty; subcommands without the option are returned unchanged.
    module_function def resolve_collection(options, input)
      return options unless options.key?(:collection)

      name = options[:collection] || Core::CollectionName.default_for(input)
      options.merge(collection: Core::CollectionName.normalize(name))
    rescue Core::CollectionName::Error => e
      raise UsageError, "--collection: #{e.message}"
    end

    # Shared across every parse_*_options method so `--disable-tracing`
    # behaves identically everywhere instead of being redefined 4×.
    module_function def add_tracing_option(opt, options)
      options[:disable_tracing] = false
      opt.on("--disable-tracing") { options[:disable_tracing] = true }
    end

    # OptionParser-block per flag, ported verbatim from legacy's own parse_conversation_options;
    # each `opt.on` line is already the smallest unit this can be split into.
    module_function def parse_conversation_options(argv)
      options = {
        output_dir: DEFAULT_OUTPUT_DIR,
        pass1_only: false,
        resume: false,
        store: false,
        narrative: false,
        topics: nil,
        allow_fallback: false,
        collection: nil,
      }
      OptionParser.new do |opt|
        opt.on("--output-dir DIR") { |v| options[:output_dir] = v }
        opt.on("--collection NAME") { |v| options[:collection] = v }
        opt.on("--pass1-only") { options[:pass1_only] = true }
        opt.on("--resume") { options[:resume] = true }
        opt.on("--store") { options[:store] = true }
        opt.on("--narrative") { options[:narrative] = true }
        opt.on("--allow-fallback") { options[:allow_fallback] = true }
        opt.on("--topics N", Integer) { |v| options[:topics] = v }
        add_tracing_option(opt, options)
      end.parse!(argv)
      options
    end
    module_function def parse_documentation_options(argv)
      parse_conversation_options(argv) # identical option surface for this slice
    end

    module_function def parse_knowledge_base_options(argv)
      options = {
        output_dir: DEFAULT_OUTPUT_DIR,
        store: false,
        images: false,
        vision_model: nil,
        resume: false,
        annotated: false,
      }
      OptionParser.new do |opt|
        opt.on("--output-dir DIR") { |v| options[:output_dir] = v }
        opt.on("--store") { options[:store] = true }
        opt.on("--images") { options[:images] = true }
        opt.on("--no-images") { options[:images] = false }
        opt.on("--vision-model MODEL") { |v| options[:vision_model] = v }
        opt.on("--resume") { options[:resume] = true }
        opt.on("--annotated") { options[:annotated] = true }
        add_tracing_option(opt, options)
      end.parse!(argv)
      options
    end
    # Minimal option surface (issue #52's own scope note): traversal/classification/dispatch
    # logic all lives in Ingest::Orchestrator and its collaborators, not here — this subcommand
    # is argv parsing + wiring only, so there's nothing beyond the two options every other
    # subcommand already exposes.
    module_function def parse_ingest_options(argv)
      options = { output_dir: DEFAULT_OUTPUT_DIR, collection: nil }
      OptionParser.new do |opt|
        opt.on("--output-dir DIR") { |v| options[:output_dir] = v }
        opt.on("--collection NAME") { |v| options[:collection] = v }
        add_tracing_option(opt, options)
      end.parse!(argv)
      options
    end

    module_function def parse_narrate_options(argv)
      options = { output_dir: nil }
      OptionParser.new do |opt|
        opt.on("--output-dir DIR") { |v| options[:output_dir] = v }
        add_tracing_option(opt, options)
      end.parse!(argv)
      options
    end

    module_function def run_narrate(input, options)
      raise UsageError, "narrate requires a path to a saved report JSON\n\n#{USAGE}" if input.nil? || input.strip.empty?
      raise UsageError, "Report file not found: #{input}" unless File.file?(input)

      parsed = JSON.parse(File.read(input))
      digest = Analysis::NarrativeGenerator::Digest.from_json(parsed)
      boot_result = Boot.call(require_llm: true, require_tracing: !options[:disable_tracing], require_db: false)
      output_dir = options[:output_dir] || File.dirname(input)
      generate_narrative(digest, output_dir, boot_result, options) ? 0 : 1
    rescue JSON::ParserError => e
      raise UsageError, "Invalid JSON in #{input}: #{e.message}"
    ensure
      LLM::Tracing.flush
      LLM::Tracing.shutdown
    end

    module_function def parse_context_options(argv)
      options = { output_dir: nil, limit: 10, filters: {} }
      OptionParser.new do |opt|
        opt.on("--output-dir DIR") { |v| options[:output_dir] = v }
        opt.on("--limit N", Integer) { |v| options[:limit] = v }
        opt.on("--mood MOOD") { |v| options[:filters][:mood] = v }
        opt.on("--min-tenor F", Float) { |v| options[:filters][:min_tenor] = v }
        opt.on("--max-tenor F", Float) { |v| options[:filters][:max_tenor] = v }
        opt.on("--min-modality F", Float) { |v| options[:filters][:min_modality] = v }
        opt.on("--max-modality F", Float) { |v| options[:filters][:max_modality] = v }
        add_tracing_option(opt, options)
      end.parse!(argv)
      options
    end
    # Entry point for exe/sfl-analyze. Returns the process exit code.
    # No un-rescued crash for expected operational failures (D9): bad
    # args, Boot-time misconfiguration (missing API key, DB connection
    # failure, cancelled tracing), a Pipeline#compile failure surfaced
    # through Analysis::Error, a storage-layer misconfiguration surfaced
    # through Store::Error (e.g. an embedding model/column-width mismatch —
    # see PgEmbeddingStore's own comment), or a provider-side LLM/HTTP
    # failure that escaped Pass 2's own degradation ladder (only Retrieval::
    # A run_* method that returns an Integer owns its own exit code — the path
    # run_conversation uses to report "artifacts written, but Pass 2 degraded"
    # (exit 1 with output on disk). Anything else still means 0.
    module_function def run(argv)
      parsed = parse(argv)
      status = __send__(:"run_#{parsed[:command]}", parsed[:input], parsed[:options])
      status.is_a?(Integer) ? status : 0
    rescue UsageError => e
      warn e.message
      1
    rescue Boot::Error, Analysis::Error, Core::Ports::SectionRegistry::ConflictError, Store::Error, Timeout::Error => e
      warn "[ERROR] #{e.message}"
      1
    rescue LLM::Error => e
      # Provider-side failures (rate limits, empty responses, auth) are
      # routine operational errors, not bugs — no backtrace.
      warn "[ERROR] LLM provider error: #{e.message}"
      1
    end
    module_function def with_interrupt_trap
      stop_flag = StopFlag.new
      install_interrupt_trap(stop_flag)
      yield stop_flag
    ensure
      Signal.trap("INT", "DEFAULT")
    end

    module_function def run_conversation(input, options, loaders: nil)
      with_interrupt_trap do |stop_flag|
        boot_result = Boot.call(require_llm: !options[:pass1_only], require_tracing: !options[:disable_tracing],
          require_schema: options[:store] == true)

        files = gather_conversation_files(input, options, boot_result)
        raise UsageError, "No valid files found in #{input}" if files.empty?

        loaders ||= default_loader_registry
        options = with_dashboard(boot_result, options, stop_flag, kind: "annotate", documents: files.size)
        sink = build_run_sink(boot_result, options, kind: "annotate")
        engine = build_conversation_engine(boot_result, options, stop_flag, sink:)

        show(options) { with_run(sink, stop_flag) { convert_files(files, options, engine, boot_result, stop_flag, loaders:) } }
      end
    end

    module_function def convert_files(files, options, engine, boot_result, stop_flag, loaders: nil)
      loaders ||= default_loader_registry
      failures = []
      files.each do |file|
        break if stop_flag.stopped?

        puts "=== #{file[:label]} ===" if files.size > 1
        failures.concat(Array(process_conversation_file(file, files, options, engine, boot_result, loaders:)))
      rescue *FILE_ERRORS => e
        warn "[ERROR] #{file[:label]}: #{e.message}"
        failures << file[:label]
      end
      warn "[WARN] #{failures.size}/#{files.size} conversations failed: #{failures.join(', ')}" if failures.any?
      exit_status_for(failures)
    end

    # A single file's failure (embedding-model/schema mismatch, a malformed
    # export, a provider timeout...) must not take the rest of a batch down
    # with it — same F11 partial-failure-isolation principle this codebase
    # already applies at the clause level (PgEmbeddingStore#replace_section:
    # one clause's failed embed doesn't abort the section). Before this,
    # `files.each` had no per-file rescue, so a 900-conversation export
    # that hit one bad conversation early produced 1-2 reports instead of
    # 900 (live-verified gap, 2026-08-02).
    #
    # Degradation is a failure, and it is recorded AFTER the artifacts are
    # written, not instead of them: a report whose interpersonal values are
    # Pass 2 placeholders is still useful for debugging Pass 1, but a caller
    # reading the exit code must never be told the run succeeded. The
    # threshold is deliberately ANY fallback clause — 100%-fallback was only
    # the most visible case of the same lie. --pass1-only is exempt because
    # placeholder values are exactly what it asks for; --allow-fallback is the
    # explicit opt-out for batch runs that accept partial degradation.
    # @return [String, nil] a label for the aggregated failure list when this
    #   file's report is degraded, nil when it is sound
    module_function def process_conversation_file(file, files, options, engine, boot_result, loaders: nil)
      source = build_conversation_source(file, loaders || default_loader_registry)
      result = engine.analyze(source, label: file[:label], store: options[:store],
        resume: options[:resume], topics: options[:topics], pass_one_only: options[:pass1_only])
      output_dir = if files.size > 1
        File.join(options[:output_dir], file[:label])
      else
        options[:output_dir]
      end
      defaulted = finish_report(result, output_dir)
      degraded = "#{file[:label]} (#{defaulted} fallback clauses)" if fail_on_fallback?(options, defaulted)
      write_narrative(result, output_dir, boot_result, options) if options[:narrative]
      print_interrupt_status(result, file[:path], :conversation) if result.metadata[:interrupted]
      degraded
    end

    module_function def default_loader_registry
      Core::Registry.new.tap { |r| Core::Loaders::Catalog.register_into(r) }
    end

    module_function def build_conversation_source(file, loaders)
      ref = Core::Refs::FileRefBuilder.call(file[:path])
      catalog_types = Ingest::Orchestrator::CATALOG_LOADER_SOURCE_TYPES
      return Analysis::ConversationSource.new(ref, source_type: file[:source_type]) unless catalog_types.key?(file[:source_type])

      loaders.resolve!(catalog_types.fetch(file[:source_type]), ref:)
    end

    module_function def fail_on_fallback?(options, defaulted)
      defaulted.positive? && !options[:pass1_only] && !options[:allow_fallback]
    end

    module_function def exit_status_for(failures)
      failures.empty? ? 0 : 1
    end
    # @return [Array<Hash>] {path:, source_type:, label:} — native .jsonl/.srt/.vtt/.ass files
    #   pass through as-is (source_type: "chat_native"); .json files are ChatGPT/Claude/Mistral
    #   exports, each expanded (Analysis::ChatExportExpander) into one native JSONL file per
    #   conversation
    #   under `<output_dir>/_expanded`, tagged with the right source_type for the loader that
    #   actually parsed them. A raw export .json file skipped format validation entirely as a
    #   single-file argument before this method existed (only directory-glob mode filtered by
    #   extension) — live-verified gap, 2026-08-02: see ChatExportExpander's own comment.
    module_function def gather_conversation_files(input, options, boot_result)
      all_paths = File.directory?(input) ? Dir.glob(File.join(input, "**", "*")).select { |p| File.file?(p) } : [input]

      native = all_paths.select { |p| %w[.jsonl .srt .vtt .ass].include?(File.extname(p).downcase) }
        .map { |p| { path: p, source_type: "chat_native", label: File.basename(p, ".*") } }

      export_paths = all_paths.select { |p| File.extname(p).casecmp(".json").zero? }
      expanded = export_paths.flat_map do |p|
        Analysis::ChatExportExpander.expand(p, dest_dir: File.join(options[:output_dir], "_expanded"))
      rescue Core::Loaders::Error => e
        warn "[ERROR] #{p}: #{e.message}"
        []
      end

      remaining_paths = all_paths - native.map { |f| f[:path] } - export_paths
      catalog = catalog_conversation_files(remaining_paths)
      remaining_paths -= catalog.map { |f| f[:path] }
      warn_unrecognized_csv_paths(remaining_paths)

      dynamic_paths = remaining_paths.select { |p| %w[.md .txt .rtf .tsv .log].include?(File.extname(p).downcase) }
      dynamic = expand_dynamic_paths(dynamic_paths, options, boot_result)

      native + expanded + catalog + dynamic
    end

    module_function def catalog_conversation_files(paths)
      catalog_types = Ingest::Orchestrator::CATALOG_LOADER_SOURCE_TYPES
      paths.filter_map do |p|
        rule = Ingest::DeterministicRules.classify(p)
        next unless rule && rule[:mode] == "conversation" && catalog_types.key?(rule[:source_type])

        { path: p, source_type: rule[:source_type], label: File.basename(p, ".*") }
      end
    end

    module_function def warn_unrecognized_csv_paths(paths)
      paths.each do |p|
        next unless File.extname(p).casecmp(".csv").zero?

        warn "[WARN] #{p}: unrecognized .csv header signature; skipping " \
          "(add an entry to CSV_HEADER_SIGNATURES or run sfl-analyze ingest)"
      end
    end

    module_function def expand_dynamic_paths(paths, options, boot_result)
      paths.flat_map do |p|
        unless boot_result.lm_factory
          warn "[WARN] #{p}: dynamic expansion requires an LLM (omit --pass1-only)"
          next []
        end
        client = boot_result.lm_factory.structured_client_for(:context_synthesis)
        Analysis::DynamicFormatExpander.expand(p, dest_dir: File.join(options[:output_dir], "_expanded"), client:,
          logger: Boot.logger)
      rescue => e
        warn "[ERROR] #{p}: dynamic expansion failed: #{e.message}"
        warn e.backtrace&.join("\n")
        []
      end
    end

    module_function def run_documentation(input, options)
      with_interrupt_trap do |stop_flag|
        boot_result = Boot.call(require_llm: !options[:pass1_only], require_tracing: !options[:disable_tracing],
          require_schema: options[:store] == true)
        options = with_dashboard(boot_result, options, stop_flag, kind: "annotate", documents: 1)
        sink = build_run_sink(boot_result, options, kind: "annotate")
        engine = build_conversation_engine(boot_result, options, stop_flag, sink:)

        source = Analysis::DocumentationSource.new(single_ref: Core::Refs::FileRefBuilder.call(input))
        result = show(options) do
          with_run(sink, stop_flag) do
            engine.analyze(source, label: File.basename(input.to_s, ".*"), store: options[:store],
              resume: options[:resume], topics: options[:topics], pass_one_only: options[:pass1_only])
          end
        end
        finish_report(result, options[:output_dir])
        write_narrative(result, options[:output_dir], boot_result, options) if options[:narrative]
        print_interrupt_status(result, input, :documentation) if result.metadata[:interrupted]
      end
    end

    module_function def run_knowledge_base(input, options)
      with_interrupt_trap do |stop_flag|
        # Always require_llm: true (unlike conversation/documentation) —
        # this subcommand has no --pass1-only option.
        boot_result = Boot.call(require_llm: true, require_tracing: !options[:disable_tracing],
          require_schema: options[:store] == true)
        options = with_dashboard(boot_result, options, stop_flag, kind: "annotate", documents: 1)
        sink = build_run_sink(boot_result, options, kind: "annotate")
        source = build_kb_source(boot_result, options, stop_flag, sink:)

        refs = corpus_refs(input, options)
        result = show(options) do
          with_run(sink, stop_flag) { source.analyze(refs, store: options[:store], resume: options[:resume]) }
        end

        paths = Formatters::KBReportWriter.write(result, options[:output_dir])
        puts "\nGenerated:"
        paths.each { |format, path| puts "  #{format.to_s.upcase}: #{path}" }

        if options[:annotated]
          annotated_paths = Formatters::KBAnnotatedDocWriter.write(result, options[:output_dir])
          puts "  ANNOTATED: #{annotated_paths.size} file(s) in #{File.join(options[:output_dir], 'annotated')}/"
        end

        puts "\nArtifacts: #{result.metadata[:artifact_count]} " \
          "| Stale: #{result.staleness_flags.size} " \
          "| Files: #{result.metadata[:file_count]}"
      end
    end

    # Always require_llm: true (classifier and loader_drafter are load-bearing).
    # Ingest::Orchestrator#process isolates per-file errors internally and routes
    # them to review_repo instead of raising.
    module_function def run_ingest(input, options)
      with_interrupt_trap do |stop_flag|
        boot_result = Boot.call(require_llm: true, require_tracing: !options[:disable_tracing], require_schema: true)
        options = options.merge(store: true)
        options = with_dashboard(boot_result, options, stop_flag, kind: "ingest",
          documents: ingest_document_count(input))
        sink = build_run_sink(boot_result, options, kind: "ingest")
        orchestrator = build_ingest_orchestrator(boot_result, options, stop_flag, sink:)

        counts = show(options) { with_run(sink, stop_flag) { orchestrator.run(input) } }

        puts "\nIngest complete:"
        puts "  Dispatched: #{counts[:dispatched]}"
        puts "  Queued for review: #{counts[:review_entries]}"
        puts "  Loader drafted: #{counts[:drafted]}"
      end
    end
    # write-file sequence, ported verbatim from legacy's own run_context.
    module_function def run_context(query, options)
      boot_result = Boot.call(require_llm: true, require_tracing: !options[:disable_tracing])
      logger, instrumenter, breaker = build_collaborators({}, otel_instrumenter: boot_result.instrumenter)

      synthesizer = Retrieval::ContextSynthesizer.new(
        retriever: Store::PgHybridRetriever.new(db: boot_result.db, embedder: boot_result.embedder),
        synthesizer: LLM::Synthesizers::ContextSynthesizer.new(
          client: boot_result.lm_factory.structured_client_for(:context_synthesis),
          instrumenter:
        ),
        breaker:, instrumenter:, logger:
      )

      result = synthesizer.synthesize(query, filters: options[:filters], limit: options[:limit])

      if result.retrieved_count.zero?
        puts "No stored clauses matched. Ingest documents first:"
        puts "  sfl-analyze documentation <path> --store"
        return
      end

      if result.answer.nil?
        puts "Synthesis failed — showing retrieved evidence only:"
      else
        puts "## Answer (confidence: #{result.confidence})\n\n#{result.answer}\n\n"
        puts "## Evidence (#{result.retrieved_count} retrieved, #{result.cited_clause_ids.size} cited)"
      end
      print_evidence(result)

      return unless options[:output_dir]

      FileUtils.mkdir_p(options[:output_dir])
      path = File.join(options[:output_dir], "context_synthesis.json")
      File.write(path, JSON.pretty_generate(result.to_h))
      puts "\nWritten: #{path}"
    end
    # The T4 fix: every run_* method above composes its Pipeline/Engine
    # through exactly this one factory instead of four independently
    # near-identical copies. Shared collaborator construction
    # (logger/instrumenter/breaker) lives in #build_collaborators below,
    # also shared by run_context (which needs the same three ports for
    # ContextSynthesizer but has no Pipeline of its own).
    #
    # --pass1-only wiring: Core::Pipeline#initialize requires both
    # pass_one:/pass_two: (see that class's constructor) even though
    # Pipeline#compile's own `pass_one_only:` kwarg (passed per-call by
    # Pipeline#annotate skips `pass_two` when pass_one_only is true, so injecting
    # Ports::Null::Annotator satisfies the required kwarg without building an LLM::Engine.
    module_function def build_pipeline(
      boot_result, options, breaker:, instrumenter:, logger:,
      section_registry: build_section_registry(boot_result, options, logger)
    )
      parser = Core::PassOne::SpacySidecarParser.new(model: boot_result.spacy_model,
        command: boot_result.pass1_command, env: boot_result.pass1_env || {}, logger:)
      pass_one = Core::PassOne::Engine.new(parser:, instrumenter:, logger:)

      pass_two = if options[:pass1_only]
        Core::Ports::Null::Annotator.new
      else
        LLM::EngineBuilder.call(config: boot_result.llm_config, lm_factory: boot_result.lm_factory,
          breaker:, instrumenter:, logger:)
      end

      clause_store = Store::PgClauseStore.new(boot_result.db)
      embeddings = options[:store] ? embedding_store(boot_result) : Core::Ports::Null::EmbeddingStore.new
      embedder = options[:store] ? boot_result.embedder : Core::Ports::Null::Embedder.new
      cache = options[:resume] ? Core::Ports::FileCache.new : Core::Ports::Null::Cache.new

      Core::Pipeline.new(pass_one:, pass_two:, clause_store:, embedding_store: embeddings, embedder:, cache:, logger:,
        instrumenter:, section_registry:)
    end

    # A stored run records its documents and sections in the run's collection.
    module_function def build_section_registry(boot_result, options, logger)
      return Core::Ports::Null::SectionRegistry.new unless options[:store] && options[:collection]

      Store::PgSectionRegistry.new(boot_result.db, collection: options[:collection], logger:)
    end

    # A stored run writes its progress to the `runs` table under SFL_RUN_ID;
    # any other run gets the same sink over a Null::RunLog.
    # With the dashboard drawn, the sink is also recorded on its Board.
    module_function def build_run_sink(boot_result, options, kind:)
      sink = build_pg_run_sink(boot_result, options, kind:)
      options[:dashboard] ? options[:dashboard].sink(sink) : sink
    end

    module_function def build_pg_run_sink(boot_result, options, kind:)
      run_id = Boot.run_id(load_dotenv: false)
      unless options[:store]
        return PgRunProgressSink.new(run_log: Core::Ports::Null::RunLog.new, run_id:, kind:, heartbeat_every: nil)
      end

      PgRunProgressSink.new(run_log: Store::PgRunRepository.new(boot_result.db), run_id:, kind:,
        collection: options[:collection], models: boot_result.llm_config&.header)
    end

    # The full-screen dashboard is drawn only when both stdout and stderr are
    # terminals; otherwise the run writes the plain `progress turn=N total=M`
    # lines. A drawn dashboard rides along in options[:dashboard].
    # @param documents [Integer, nil] documents the run expects
    # @return [Hash] options, with :dashboard when one is drawn
    module_function def with_dashboard(boot_result, options, stop_flag, kind:, documents:)
      return options unless terminal?

      state = Dashboard::State.initial(run_id: Boot.run_id(load_dotenv: false), kind:, collection: options[:collection],
        models: task_models(boot_result.llm_config), documents:, now: Time.now)
      options.merge(dashboard: Dashboard::Session.new(board: Dashboard::Board.new(state), stop_flag:))
    end

    module_function def terminal? = $stdout.tty? && $stderr.tty?

    # @param config [LLM::Config, nil]
    # @return [Array<String>] "task provider/model" per configured task
    module_function def task_models(config)
      return [] unless config

      config.tasks.map { |task, task_config| "#{task} #{task_config.provider}/#{task_config.model}" }
    end

    # Runs the block under the dashboard when one is drawn.
    module_function def show(options, &)
      options[:dashboard] ? options[:dashboard].run(&) : yield
    end

    # Files the ingest walk will visit, for the dashboard's document total.
    module_function def ingest_document_count(input)
      Core::Ports::Adapters::FilesystemCorpusSource.new(input).refs.size
    end

    # Opens the run row, yields, and closes it as finished, interrupted
    # (Ctrl+C) or failed (a non-zero Integer exit code, or an exception escaped).
    module_function def with_run(sink, stop_flag)
      sink.start(0)
      status = "failed"
      result = yield
      status = if stop_flag.stopped?
        "interrupted"
      elsif result.is_a?(Integer) && !result.zero?
        "failed"
      else
        "finished"
      end
      result
    ensure
      sink.finish(status:)
      LLM::Tracing.flush
      LLM::Tracing.shutdown
    end

    # The dashboard shows turn progress itself, so the `progress turn=N
    # total=M` line is written only when no dashboard is drawn.
    # +section_registry+ is passed when the run already holds one (an ingest
    # shares one registry between its two dispatch targets).
    module_function def build_conversation_engine(
      boot_result, options, stop_flag, sink: Core::Ports::Null::ProgressSink.new, section_registry: nil
    )
      logger, instrumenter, breaker = build_collaborators(options, otel_instrumenter: boot_result.instrumenter)
      section_registry ||= build_section_registry(boot_result, options, logger)
      pipeline = build_pipeline(boot_result, options, breaker:, instrumenter:, logger:, section_registry:)
      review_queue_repo = options[:store] ? Store::PgReviewQueueRepository.new(boot_result.db) : nil
      event_repo = options[:store] ? Store::PgEventRepository.new(boot_result.db) : nil
      document_repo = options[:store] ? Store::PgDocumentRepository.new(boot_result.db) : nil
      progress = CompositeProgress.new(sink:)
      writer = options[:dashboard] ? { progress_writer: -> (_line) {} } : {}

      Analysis::Engine.new(
        pipeline:, review_queue_repo:, event_repo:, document_repo:, logger:,
        on_progress: progress.method(:advance), on_turn_start: progress.method(:start),
        stop_requested: -> { stop_flag.stopped? }, **writer
      )
    end

    # Known limitation: --vision-model has no effect. LLM::ChatFactory#for
    # only resolves {provider, model} from the injected LLM::Config — it
    # has no per-call model-override parameter (verified against its
    # actual #for(task) implementation), so there is currently no way to
    # honor a per-invocation --vision-model without inventing new
    # ChatFactory API, which this slice deliberately does not do. Set
    # SFL_TASK_CONTEXT_SYNTHESIS_MODEL (the ENV convention Boot already
    # supports) to a vision-capable model instead.
    #
    # :context_synthesis is reused as the vision task (same judgment call
    # as write_narrative's narrator chat below) — Boot::TASK_NAMES has no
    # dedicated vision task, and reusing the one general-purpose chat task
    # already registered is more defensible than inventing an unrelated
    # default.
    # Build FileRefs via FilesystemCorpusSource (SFL-ING-17). Replaces the
    # former kb_refs helper's directory glob with the adapter's lazy walk,
    # which centralizes dot-dir/.gitignore/image policy in one testable place.
    module_function def corpus_refs(input, options)
      source = Core::Ports::Adapters::FilesystemCorpusSource.new(
        input, include_images: options[:images]
      )
      source.refs
    end

    module_function def build_kb_source(
      boot_result, options, stop_flag, sink: Core::Ports::Null::ProgressSink.new, section_registry: nil
    )
      logger, instrumenter, breaker = build_collaborators(options, otel_instrumenter: boot_result.instrumenter)
      section_registry ||= build_section_registry(boot_result, options, logger)
      pipeline = build_pipeline(boot_result, options, breaker:, instrumenter:, logger:, section_registry:)
      review_queue_repo = options[:store] ? Store::PgReviewQueueRepository.new(boot_result.db) : nil
      chat = boot_result.lm_factory.for(:context_synthesis) if options[:images]
      progress = CompositeProgress.new(sink:)

      Analysis::KnowledgeBaseSource.new(
        pipeline:, review_queue_repo:,
        on_progress: progress.method(:artifact), on_artifact_done: progress.method(:artifact_done),
        stop_requested: -> { stop_flag.stopped? },
        analyze_images: options[:images], chat:
      )
    end

    # Reuses build_conversation_engine/build_kb_source verbatim for the two dispatch targets
    # Ingest::Orchestrator needs — issue #52's own scope note: this is wiring only, the dispatch
    # engines themselves are unmodified. `options` here is parse_ingest_options' Hash plus
    # store: true (set by run_ingest): an ingest stores clauses, embeddings, documents and
    # sections in options[:collection]. options[:pass1_only]/[:resume] stay unset: an ingest run
    # always wants a real Pass 2 engine and never needs --resume's file cache.
    module_function def build_ingest_orchestrator(boot_result, options, stop_flag, sink: Core::Ports::Null::ProgressSink.new)
      logger, = build_collaborators(options)
      section_registry = build_section_registry(boot_result, options, logger)
      conversation_engine = build_conversation_engine(boot_result, options, stop_flag, sink:, section_registry:)
      kb_source = build_kb_source(boot_result, options, stop_flag, sink:, section_registry:)
      loader_drafter = Ingest::LoaderDrafter.new(
        client: boot_result.lm_factory.structured_client_for(:loader_drafting)
      )
      review_repo = Store::PgIngestReviewRepository.new(boot_result.db)

      Ingest::Orchestrator.new(
        conversation_engine:, kb_source:, classifier: boot_result.classifier, loader_drafter:, review_repo:, logger:,
        store: options[:store]
      )
    end

    module_function def embedding_store(boot_result)
      Store::PgEmbeddingStore.new(boot_result.db, model: boot_result.embedding_model || Store::PgEmbeddingStore::DEFAULT_MODEL)
    end

    # With the dashboard drawn, the log goes to its log panel instead of stderr.
    module_function def build_collaborators(options = {}, otel_instrumenter: nil)
      dashboard = options[:dashboard]
      logger = Boot.logger(screen: dashboard && -> (level) { dashboard.logger(level:) })
      timing = Core::Ports::TimingInstrumenter.new
      instrumenter = otel_instrumenter ? Core::Ports::CompositeInstrumenter.new(timing, otel_instrumenter) : timing
      breaker = Core::Ports::Null::Breaker.new
      [logger, instrumenter, breaker]
    end

    module_function def print_evidence(result)
      result.clauses.each_with_index do |clause, idx|
        marker = result.cited_clause_ids.include?(clause[:clause_id]) ? "*" : " "
        puts "#{marker} [#{idx + 1}] #{clause[:text]} (#{clause[:section_id]})"
      end
    end

    # "Clean quit": the first Ctrl+C sets the flag so Analysis::Engine/
    # Analysis::KnowledgeBaseSource finish the in-flight turn/artifact,
    # then stop on their own rather than this handler tearing anything
    # down directly. A second Ctrl+C (flag already set) restores the
    # default disposition and re-sends SIGINT to this process, so a user
    # who wants to hard-kill still can.
    #
    # legacy's with_interrupts_deferred (guarding PyCall's spaCy import
    # against a same-instant Ctrl+C landing inside CPython's own signal
    # machinery) is NOT ported: Pass 1 is now a subprocess sidecar spoken
    # to over Open3.popen2 (track decision 2) — there is no in-process
    # CPython call for a Ruby-level SIGINT to interrupt mid-C-call, only
    # ordinary pipe I/O, so that hazard doesn't exist here.
    module_function def install_interrupt_trap(stop_flag)
      Signal.trap("INT") do
        if stop_flag.stopped?
          Signal.trap("INT", "DEFAULT")
          Process.kill("INT", Process.pid)
        else
          stop_flag.stop!
          warn "\n[INFO] Stopping after the current turn finishes... (Ctrl+C again to force quit)"
        end
      end
    end

    module_function def print_interrupt_status(result, input, command)
      meta = result.metadata
      puts "\nStopped after #{result.turns.size}/#{meta[:total]} in #{File.basename(input.to_s)}."
      puts "   Resume with: sfl-analyze #{command} #{input} --resume " \
        "(cached turns are skipped; only the rest gets re-analyzed)"
    end

    # Best-effort: the analysis trio is already on disk; a narrative
    # failure downgrades to a warning rather than failing the run.
    #
    # Narrator chat task: :narrative_generation (Boot defaults it to
    # :context_synthesis). Unlike :pass_two_annotation, it is free-form, not
    # schema-shaped. The narrative is checked against the digest, not against
    # clause ids, which the narrator never receives.
    # The narrator's logger comes from #build_collaborators, so it follows the
    # run's log targets and the dashboard's log panel.
    module_function def write_narrative(result, output_dir, boot_result, options)
      unless boot_result.lm_factory
        warn "[WARN] narrative generation skipped: --narrative requires an LLM (omit --pass1-only)"
        return
      end

      digest = Analysis::NarrativeGenerator::Digest.from_result(result)
      generate_narrative(digest, output_dir, boot_result, options)
    end

    module_function def generate_narrative(digest, output_dir, boot_result, options)
      narrator = LLM::Narrators::NarrativeGenerator.new(
        **boot_result.lm_factory.credentials_for(:narrative_generation),
        variant: boot_result.narrative_variant || LLM::Narrators::NarrativeGenerator::DEFAULT_VARIANT,
        params: boot_result.llm_config.for(:narrative_generation).params,
        logger: build_collaborators(options).first,
        instrumenter: boot_result.instrumenter || Core::Ports::Null::Instrumenter.new
      )
      report = Analysis::NarrativeGenerator.new(narrator:).generate(digest)
      grounding = Analysis::DigestGroundingChecker.new.check(report_sections(report), digest)
      FileUtils.mkdir_p(output_dir)
      path = File.join(output_dir, "narrative_report.md")
      Formatters::NarrativeFormatter.new(report, grounding:).write_to(path)
      puts "  NARRATIVE: #{path}"
      true
    rescue Analysis::NarrativeError => e
      warn "[WARN] narrative generation failed: #{e.message}"
      false
    end
    # The six narrative sections, keyed as the grounding checker expects.
    module_function def report_sections(report)
      Analysis::NarrativeGenerator::SECTION_KEYS.to_h { |key| [key, report.public_send(key)] }
    end

    # legacy's own finish_report.
    # @return [Integer] how many clauses carry fallback/stub values —
    #   process_conversation_file turns a positive count into a non-zero exit
    #   code (see its comment), so this number is the run's verdict, not just a
    #   line of console output.
    module_function def finish_report(result, output_dir)
      paths = Formatters::ReportWriter.write(result, output_dir)

      clauses = result.turns.flat_map(&:clauses)
      defaulted = clauses.count { |c| !Core::Types::TRUSTED_ANNOTATION_SOURCES.include?(c.interpersonal.annotation_source) }
      if defaulted.positive?
        pct = (defaulted * 100.0 / clauses.size).round(1)
        warn "[WARN] #{defaulted}/#{clauses.size} clauses (#{pct}%) carry fallback/stub values — see the Data " \
          "Quality section."
        warn_fallback_causes(Formatters::FallbackSummary.from_clauses(clauses))
      end

      puts "\nGenerated:"
      paths.each { |format, path| puts "  #{format.to_s.upcase}: #{path}" }
      defaulted
    end

    module_function def warn_fallback_causes(fallback_summary)
      return if fallback_summary.empty?

      if fallback_summary.size == 1
        entry = fallback_summary.first
        reason = entry[:reason].gsub(/\s+/, " ").strip
        unit = (entry[:count] == 1) ? "clause" : "clauses"
        warn "[WARN] fallback cause: #{reason} (#{entry[:count]} #{unit})"
        return
      end

      top = fallback_summary.first(3).map { |entry| "#{entry[:reason].gsub(/\s+/, ' ').strip} (#{entry[:count]})" }
      overflow = fallback_summary.size - top.size
      suffix = overflow.positive? ? "; +#{overflow} more" : ""
      warn "[WARN] fallback causes: #{top.join('; ')}#{suffix}"
    end
  end
  # rubocop:enable Metrics/ModuleLength
end
