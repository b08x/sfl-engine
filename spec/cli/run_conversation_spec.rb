# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

# There was no coverage for run_conversation at all, which is how a run that
# annotated 0 of 134 clauses could exit 0 with a green suite. The contract
# asserted here: a conversation whose Pass 2 annotations fell back to
# placeholder values still writes its artifacts (a degraded report is useful
# for debugging Pass 1) AND reports a non-zero exit code, so nothing reading
# the exit code mistakes placeholders for findings.
RSpec.describe SFL::CLI do
  let(:boot_result) do
    SFL::Boot::Result.new(
      db: instance_double(Sequel::Database),
      llm_config: instance_double(SFL::LLM::Config, header: { "pass_two_annotation" => { "provider" => "openrouter", "model" => "m", "source" => "db" } }),
      lm_factory: instance_double(SFL::LLM::LMFactory), embedder: instance_double(SFL::LLM::Embedder),
      pass1_command: nil, spacy_model: "en_core_web_sm"
    )
  end
  let(:engine) { instance_double(SFL::Analysis::Engine) }
  let(:options) do
    {
      output_dir: "./out",
      pass1_only: false,
      resume: false,
      store: false,
      narrative: false,
      topics: nil,
      allow_fallback: false,
      disable_tracing: true,
    }
  end

  def clause(annotation_source, reasoning: nil)
    interpersonal = SFL::Core::Types::InterpersonalPayload.new(
      clause_id: "syn-1", mood: "declarative", modality_weight: 0.5, tenor: 0.5,
      speaker_attitude: nil, reasoning:, annotation_source:
    )
    instance_double(SFL::Core::Types::AnnotatedClause, interpersonal:)
  end

  def result_with(*sources)
    turn = instance_double(SFL::Core::Types::ConversationTurn, clauses: sources.map { |s| clause(s) })
    instance_double(SFL::Core::Types::AnalysisResult, metadata: { interrupted: false }, turns: [turn])
  end

  before do
    allow(SFL::Core::PassOne::SpacySidecarParser).to receive(:new)
      .and_return(instance_double(SFL::Core::PassOne::SpacySidecarParser))
    allow(SFL::Boot).to receive(:call).and_return(boot_result)
    allow(SFL::LLM::EngineBuilder).to receive(:call).and_return(instance_double(SFL::LLM::Engine))
    allow(SFL::Analysis::Engine).to receive(:new).and_return(engine)
    allow(SFL::Analysis::ConversationSource).to receive(:new)
      .and_return(instance_double(SFL::Analysis::ConversationSource))
    allow(SFL::Formatters::ReportWriter).to receive(:write).and_return({ json: "./out/a.json" })
    allow(described_class).to receive(:gather_conversation_files)
      .and_return([{ path: "spec/fixtures/inputs/sample.jsonl", source_type: "chat_native", label: "a" }])
    allow($stdout).to receive(:puts)
  end

  describe ".build_conversation_engine" do
    it "passes the Boot logger to Analysis::Engine" do
      boot_logger = instance_double(SFL::Core::Ports::StderrLogger)
      allow(SFL::Boot).to receive(:logger).and_return(boot_logger)
      allow(described_class).to receive(:build_pipeline).and_return(instance_double(SFL::Core::Pipeline))

      described_class.build_conversation_engine(boot_result, options, instance_double(SFL::CLI::StopFlag, stopped?: false))

      expect(SFL::Analysis::Engine).to have_received(:new).with(hash_including(logger: boot_logger))
    end
  end

  describe ".run_conversation" do
    it "writes a stored annotation run to the runs table and finishes it (fact 21)" do
      run_log = SFL::Core::Ports::Fake::RunLog.new
      allow(SFL::Store::PgRunRepository).to receive(:new).with(boot_result.db).and_return(run_log)
      allow(SFL::Boot).to receive(:run_id).and_return("run-3")
      allow(Thread).to receive(:new).and_return(instance_double(Thread, kill: nil))
      allow(engine).to receive(:analyze).and_return(result_with("llm"))

      described_class.run_conversation("a.jsonl", options.merge(store: true, collection: "chats"))

      expect(run_log.rows["run-3"]).to include(kind: "annotate", collection: "chats", status: "finished")
    end

    it "records the effective model per task in the run header (fact 65)" do
      run_log = SFL::Core::Ports::Fake::RunLog.new
      allow(SFL::Store::PgRunRepository).to receive(:new).with(boot_result.db).and_return(run_log)
      allow(SFL::Boot).to receive(:run_id).and_return("run-4")
      allow(Thread).to receive(:new).and_return(instance_double(Thread, kill: nil))
      allow(engine).to receive(:analyze).and_return(result_with("llm"))

      described_class.run_conversation("a.jsonl", options.merge(store: true, collection: "chats"))

      expect(run_log.rows["run-4"][:models])
        .to eq("pass_two_annotation" => { "provider" => "openrouter", "model" => "m", "source" => "db" })
    end

    it "returns 0 when every clause carries a trusted annotation" do
      allow(engine).to receive(:analyze).and_return(result_with("llm", "llm"))

      expect(described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options)).to eq(0)
    end

    it "returns 1 when ANY clause fell back — one placeholder is already a degraded report" do
      allow(engine).to receive(:analyze).and_return(result_with("llm", "fallback"))

      expect { expect(described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options)).to eq(1) }
        .to output(%r{1/2 clauses \(50.0%\) carry fallback}).to_stderr
    end

    it "emits one concise fallback cause line for a single unique reason and returns the integer defaulted count" do
      turn = instance_double(
        SFL::Core::Types::ConversationTurn,
        clauses: [clause("llm"), clause("fallback", reasoning: "HTTP 429\nrate limit")]
      )
      result = instance_double(SFL::Core::Types::AnalysisResult, metadata: { interrupted: false }, turns: [turn])

      defaulted = nil
      expect { defaulted = described_class.finish_report(result, "./out") }
        .to output(
          %r{1/2 clauses \(50.0%\) carry fallback.*\n\[WARN\] fallback cause: HTTP 429 rate limit \(1 clause\)}
        ).to_stderr
      expect(defaulted).to eq(1)
    end

    it "emits a capped semicolon-separated fallback causes line for more than 3 distinct reasons" do
      clauses = [
        clause("fallback", reasoning: "cause A"),
        clause("fallback", reasoning: "cause A"),
        clause("fallback", reasoning: "cause B"),
        clause("fallback", reasoning: "cause C"),
        clause("fallback", reasoning: "cause D"),
      ]
      turn = instance_double(SFL::Core::Types::ConversationTurn, clauses:)
      result = instance_double(SFL::Core::Types::AnalysisResult, metadata: { interrupted: false }, turns: [turn])

      defaulted = nil
      expect { defaulted = described_class.finish_report(result, "./out") }
        .to output(
          /\[WARN\] fallback causes: cause A \(2\); cause B \(1\); cause C \(1\); \+1 more/
        ).to_stderr
      expect(defaulted).to eq(5)
    end

    it "still writes the artifacts for a fully-defaulted run before failing it" do
      allow(engine).to receive(:analyze).and_return(result_with("fallback", "fallback"))

      status = nil
      expect { status = described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options) }.to output.to_stderr

      expect(status).to eq(1)
      expect(SFL::Formatters::ReportWriter).to have_received(:write).with(anything, "./out")
    end

    it "names the degraded file in the aggregated failure summary of a multi-file run" do
      allow(described_class).to receive(:gather_conversation_files).and_return(
        [
          { path: "spec/fixtures/inputs/sample.jsonl", source_type: "chat_native", label: "a" },
          { path: "spec/fixtures/inputs/sillytavern_group.jsonl", source_type: "chat_native", label: "b" },
]
      )
      allow(engine).to receive(:analyze).and_return(result_with("fallback"), result_with("llm"))

      expect { expect(described_class.run_conversation("./dir", options)).to eq(1) }
        .to output(%r{1/2 conversations failed: a \(1 fallback clauses\)}).to_stderr
    end

    it "keeps going after a file that raises and names it in the failure summary" do
      allow(described_class).to receive(:gather_conversation_files).and_return(
        [
          { path: "spec/fixtures/inputs/sample.jsonl", source_type: "chat_native", label: "a" },
          { path: "spec/fixtures/inputs/sillytavern_group.jsonl", source_type: "chat_native", label: "b" },
        ]
      )
      calls = 0
      allow(engine).to receive(:analyze) do
        calls += 1
        raise SFL::Analysis::Error, "bad export" if calls == 1

        result_with("llm")
      end

      expect { expect(described_class.run_conversation("./dir", options)).to eq(1) }
        .to output(%r{\[ERROR\] a: bad export.*1/2 conversations failed: a}m).to_stderr
      expect(engine).to have_received(:analyze).twice
    end

    it "does not fail a --pass1-only run, whose stub values are what the operator asked for" do
      allow(engine).to receive(:analyze).and_return(result_with("stub", "stub"))

      expect { expect(described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options.merge(pass1_only: true))).to eq(0) }
        .to output.to_stderr
    end

    it "honors --allow-fallback as the explicit opt-out, but only when asked" do
      allow(engine).to receive(:analyze).and_return(result_with("fallback"))

      expect { expect(described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options.merge(allow_fallback: true))).to eq(0) }
        .to output.to_stderr
    end
  end

  # Narrative generation is best-effort: the analysis trio is already on disk,
  # so a narrator provider failure downgrades to a warning. The guarantee rests
  # on NarrativeGenerator#generate converting ANY StandardError into
  # NarrativeError; narrowing that rescue would turn a provider outage into a
  # failed batch with no other test noticing.
  describe ".run_conversation with --narrative" do
    let(:digest) { instance_double(SFL::Analysis::NarrativeGenerator::Digest, to_text: "digest", source: "a") }
    let(:task_config) do
      SFL::LLM::TaskConfig.new(provider: :test_provider, model: "test-model",
        params: { temperature: 0.3, max_tokens: 900 })
    end
    let(:run_logger) { SFL::Core::Ports::Null::Logger.new }
    let(:credentials) { { provider: "test_provider", model: "test-model", api_key: "test-key" } }

    before do
      allow(engine).to receive(:analyze).and_return(result_with("llm", "llm"))
      allow(SFL::Analysis::NarrativeGenerator::Digest).to receive(:from_result).and_return(digest)
      allow(boot_result.lm_factory).to receive(:credentials_for).with(:narrative_generation).and_return(credentials)
      allow(boot_result.llm_config).to receive(:for).with(:narrative_generation).and_return(task_config)
      allow(SFL::Boot).to receive(:logger).and_return(run_logger)
    end

    # lm_factory is an instance_double with no #for stub, so any unexpected client build fails the example.
    it "builds the narrator from the task's credentials without building a client" do
      narrator = -> (_digest_text) { raise IOError, "stop after construction" }
      allow(SFL::LLM::Narrators::NarrativeGenerator).to receive(:new).and_return(narrator)

      expect { described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options.merge(narrative: true)) }
        .to output(/narrative generation failed/).to_stderr

      expect(SFL::LLM::Narrators::NarrativeGenerator).to have_received(:new)
        .with(hash_including(provider: "test_provider", model: "test-model", api_key: "test-key"))
    end

    it "warns instead of aborting the run when the narrator rejects its configuration" do
      allow(RubyLLM).to receive(:context)

      status = nil
      expect { status = described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options.merge(narrative: true)) }
        .to output(/\[WARN\] narrative generation failed: RubyLLM has no provider :test_provider/).to_stderr

      expect(status).to eq(0)
      expect(RubyLLM).not_to have_received(:context)
    end

    it "writes narrative_report.md when the narrator returns all six sections" do
      sections = SFL::Analysis::NarrativeGenerator::SECTION_KEYS.to_h { |key| [key, "Body of #{key}."] }
      allow(SFL::LLM::Narrators::NarrativeGenerator).to receive(:new).and_return(-> (_digest_text) { sections })
      grounding = SFL::Analysis::DigestGroundingChecker::Result.new(findings: [], claim_count: 0,
        weighted_total: 0, weighted_failed: 0)
      allow(SFL::Analysis::DigestGroundingChecker).to receive(:new)
        .and_return(instance_double(SFL::Analysis::DigestGroundingChecker, check: grounding))

      Dir.mktmpdir do |dir|
        described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options.merge(narrative: true, output_dir: dir))

        path = File.join(dir, "narrative_report.md")
        expect(File).to exist(path)
        expect(File.read(path)).to include("Body of overview.", "Body of takeaways.")
      end
    end

    it "passes the task's configured params and the run's logger to the narrator" do
      narrator = -> (_digest_text) { raise IOError, "stop after construction" }
      allow(SFL::LLM::Narrators::NarrativeGenerator).to receive(:new).and_return(narrator)

      expect { described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options.merge(narrative: true)) }
        .to output(/narrative generation failed/).to_stderr

      expect(SFL::LLM::Narrators::NarrativeGenerator).to have_received(:new)
        .with(hash_including(params: { temperature: 0.3, max_tokens: 900 }, logger: run_logger))
    end

    it "warns instead of failing the run when the narrator raises a provider error" do
      narrator = -> (_digest_text) { raise IOError, "provider unreachable" }
      allow(SFL::LLM::Narrators::NarrativeGenerator).to receive(:new).and_return(narrator)
      allow(SFL::Formatters::NarrativeFormatter).to receive(:new)

      status = nil
      expect { status = described_class.run_conversation("spec/fixtures/inputs/sample.jsonl", options.merge(narrative: true)) }
        .to output(/\[WARN\] narrative generation failed: Narrative generation failed: provider unreachable/).to_stderr

      expect(status).to eq(0)
      expect(SFL::Formatters::ReportWriter).to have_received(:write).with(anything, "./out")
      expect(SFL::Formatters::NarrativeFormatter).not_to have_received(:new)
    end
  end

  describe ".run" do
    it "propagates run_conversation's non-zero status as the process exit code" do
      allow(described_class).to receive(:run_conversation).and_return(1)

      expect(described_class.run(%w[conversation spec/fixtures/inputs/sample.jsonl])).to eq(1)
    end
  end

  describe "catalog loader dispatch in conversation mode" do
    let(:dialpad_csv_content) { "time,name,content\n00:00:01,Alice,Hello world.\n00:00:02,Bob,Hi Alice.\n" }
    let(:unrecognized_csv_content) { "col_a,col_b\n1,2\n" }
    let(:pass1_boot_result) do
      SFL::Boot::Result.new(
        db: nil,
        llm_config: instance_double(SFL::LLM::Config, header: {}),
        lm_factory: nil,
        embedder: nil,
        pass1_command: nil,
        spacy_model: "en_core_web_sm"
      )
    end

    before do
      allow(described_class).to receive(:gather_conversation_files).and_call_original
      allow(SFL::Analysis::DynamicFormatExpander).to receive(:expand).and_return([])
      allow(SFL::Analysis::ChatExportExpander).to receive(:expand).and_return([])
      allow(engine).to receive(:analyze).and_return(result_with("stub"))
    end

    it "routes dialpad_transcript_20261205.csv via DialpadTranscriptSource without LLM expansion" do
      allow(SFL::Boot).to receive(:call).and_return(pass1_boot_result)

      Dir.mktmpdir do |dir|
        csv_path = File.join(dir, "dialpad_transcript_20261205.csv")
        File.write(csv_path, dialpad_csv_content)
        out_dir = File.join(dir, "out")

        status = described_class.run_conversation(csv_path, options.merge(output_dir: out_dir, pass1_only: true))

        expect(status).to eq(0)
        expect(engine).to have_received(:analyze).with(
          an_instance_of(SFL::Core::Loaders::DialpadTranscriptSource),
          hash_including(label: "dialpad_transcript_20261205", pass_one_only: true)
        )
        expect(SFL::Analysis::DynamicFormatExpander).not_to have_received(:expand)
        expect(Dir).not_to exist(File.join(out_dir, "_expanded"))
      end
    end

    it "routes an arbitrarily named Dialpad CSV via header sniffing with zero LLM calls" do
      allow(SFL::Boot).to receive(:call).and_return(pass1_boot_result)

      Dir.mktmpdir do |dir|
        csv_path = File.join(dir, "export.csv")
        File.write(csv_path, dialpad_csv_content)
        out_dir = File.join(dir, "out")

        status = described_class.run_conversation(csv_path, options.merge(output_dir: out_dir, pass1_only: true))

        expect(status).to eq(0)
        expect(engine).to have_received(:analyze).with(
          an_instance_of(SFL::Core::Loaders::DialpadTranscriptSource),
          hash_including(label: "export", pass_one_only: true)
        )
        expect(SFL::Analysis::DynamicFormatExpander).not_to have_received(:expand)
        expect(Dir).not_to exist(File.join(out_dir, "_expanded"))
      end
    end

    it "warns and skips an unrecognized .csv alongside valid siblings, exiting 0" do
      allow(SFL::Boot).to receive(:call).and_return(pass1_boot_result)

      Dir.mktmpdir do |dir|
        good_csv = File.join(dir, "dialpad_transcript_20261205.csv")
        bad_csv = File.join(dir, "random_table.csv")
        File.write(good_csv, dialpad_csv_content)
        File.write(bad_csv, unrecognized_csv_content)
        out_dir = File.join(dir, "out")

        status = nil
        expect do
          status = described_class.run_conversation(dir, options.merge(output_dir: out_dir, pass1_only: true))
        end.to output(/\[WARN\] .*random_table\.csv: unrecognized \.csv header signature; skipping/).to_stderr

        expect(status).to eq(0)
        expect(SFL::Analysis::DynamicFormatExpander).not_to have_received(:expand)
        expect(engine).to have_received(:analyze).once.with(
          an_instance_of(SFL::Core::Loaders::DialpadTranscriptSource),
          hash_including(label: "dialpad_transcript_20261205")
        )
      end
    end

    it "warns and raises UsageError when an unrecognized .csv is the sole input" do
      allow(SFL::Boot).to receive(:call).and_return(pass1_boot_result)

      Dir.mktmpdir do |dir|
        bad_csv = File.join(dir, "random_table.csv")
        File.write(bad_csv, unrecognized_csv_content)
        out_dir = File.join(dir, "out")

        expect do
          expect do
            described_class.run_conversation(bad_csv, options.merge(output_dir: out_dir, pass1_only: true))
          end.to raise_error(SFL::CLI::UsageError, /No valid files found/)
        end.to output(/\[WARN\] .*random_table\.csv: unrecognized \.csv header signature; skipping/).to_stderr

        expect(SFL::Analysis::DynamicFormatExpander).not_to have_received(:expand)
      end
    end

    it "routes transcription_meeting.txt through CATALOG_LOADER_SOURCE_TYPES without DynamicFormatExpander" do
      allow(SFL::Boot).to receive(:call).and_return(pass1_boot_result)

      Dir.mktmpdir do |dir|
        txt_path = File.join(dir, "transcription_meeting.txt")
        File.write(txt_path, "00:00:01 Alice: Hello\n")
        out_dir = File.join(dir, "out")

        status = described_class.run_conversation(txt_path, options.merge(output_dir: out_dir, pass1_only: true))

        expect(status).to eq(0)
        expect(engine).to have_received(:analyze).with(
          an_instance_of(SFL::Core::Loaders::TranscriptionSource),
          hash_including(label: "transcription_meeting")
        )
        expect(SFL::Analysis::DynamicFormatExpander).not_to have_received(:expand)
      end
    end

    it "does not route image-123.meta.yaml (mode: knowledge_base) as a conversation catalog loader" do
      Dir.mktmpdir do |dir|
        yaml_path = File.join(dir, "image-123.meta.yaml")
        File.write(yaml_path, "caption: A diagram\n")

        gathered = described_class.gather_conversation_files(yaml_path, options.merge(output_dir: dir), pass1_boot_result)

        expect(gathered).to eq([])
        expect(SFL::Analysis::DynamicFormatExpander).not_to have_received(:expand)
      end
    end

    def write_mixed_dir(dir)
      paths = {
        jsonl: File.join(dir, "native.jsonl"),
        json: File.join(dir, "export.json"),
        dialpad: File.join(dir, "dialpad_transcript_20261205.csv"),
        unknown_csv: File.join(dir, "unknown.csv"),
        md: File.join(dir, "notes.md"),
        tsv: File.join(dir, "table.tsv"),
      }
      File.write(paths[:jsonl], "{}\n")
      File.write(paths[:json], "[]")
      File.write(paths[:dialpad], dialpad_csv_content)
      File.write(paths[:unknown_csv], unrecognized_csv_content)
      File.write(paths[:md], "# Notes\n")
      File.write(paths[:tsv], "a\tb\n1\t2\n")
      paths
    end

    it "handles a mixed directory preserving native, JSON export, catalog, warn-and-skip .csv, and dynamic fallback" do
      client = Object.new
      allow(boot_result.lm_factory).to receive(:structured_client_for).with(:context_synthesis).and_return(client)

      Dir.mktmpdir do |dir|
        paths = write_mixed_dir(dir)
        out_dir = File.join(dir, "out")
        expanded = { path: File.join(out_dir, "_expanded", "chat.jsonl"), source_type: "chat_chatgpt", label: "chat" }
        dynamic = { path: File.join(out_dir, "_expanded", "dyn.jsonl"), source_type: "chat_native", label: "dyn" }
        allow(SFL::Analysis::ChatExportExpander).to receive(:expand).with(paths[:json], dest_dir: anything).and_return([expanded])
        allow(SFL::Analysis::DynamicFormatExpander).to receive(:expand).with(paths[:md], dest_dir: anything, client:, logger: anything).and_return([dynamic])
        allow(SFL::Analysis::DynamicFormatExpander).to receive(:expand).with(paths[:tsv], dest_dir: anything, client:, logger: anything).and_return([])

        gathered = nil
        expect { gathered = described_class.gather_conversation_files(dir, options.merge(output_dir: out_dir), boot_result) }
          .to output(/\[WARN\] .*unknown\.csv: unrecognized \.csv header signature; skipping/).to_stderr

        expect(gathered).to contain_exactly(
          { path: paths[:jsonl], source_type: "chat_native", label: "native" }, expanded,
          { path: paths[:dialpad], source_type: "dialpad_transcript", label: "dialpad_transcript_20261205" }, dynamic
        )
        expect(SFL::Analysis::DynamicFormatExpander).not_to have_received(:expand).with(paths[:unknown_csv], any_args)
        expect(SFL::Analysis::DynamicFormatExpander).not_to have_received(:expand).with(paths[:dialpad], any_args)
      end
    end
  end
end
