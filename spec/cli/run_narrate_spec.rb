# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"

RSpec.describe SFL::CLI, ".run_narrate" do
  let(:report_hash) do
    {
      "metadata" => { "conversation_id" => "conv-narrate", "turn_count" => 1, "speakers" => ["Alice"] },
      "turns" => [
        {
          "turn_id" => 1,
          "speaker" => "Alice",
          "preview" => "Opening line",
          "message_text" => "Opening line followed by full resolution.",
          "avg_tenor" => 0.5,
          "avg_modality" => 0.8,
          "dominant_mood" => "declarative",
          "clause_count" => 1,
          "defaulted_count" => 0,
        },
      ],
    }
  end

  let(:boot_result) do
    instance_double(
      SFL::Boot::Result,
      lm_factory: instance_double(SFL::LLM::LMFactory, credentials_for: { provider: "p", model: "m", api_key: "k" }),
      narrative_variant: :v1,
      llm_config: instance_double(SFL::LLM::Config, for: instance_double(SFL::LLM::TaskConfig, params: {})),
      instrumenter: nil
    )
  end
  let(:narrative_sections) do
    {
      overview: "Overview text.",
      cast_and_roles: "Cast text.",
      interpersonal_dynamics: "Dynamics text.",
      conversational_arc: "Arc text.",
      data_quality: "Quality text.",
      takeaways: "Takeaways text.",
    }
  end

  it "parses narrate <path> with --output-dir and --disable-tracing" do
    parsed = described_class.parse(["narrate", "out/report.json", "--output-dir", "out/alt", "--disable-tracing"])

    expect(parsed).to eq(
      command: :narrate,
      input: "out/report.json",
      options: { output_dir: "out/alt", disable_tracing: true }
    )
  end

  it "generates narrative_report.md from a saved report JSON without requiring Postgres" do
    Dir.mktmpdir do |dir|
      report_path = File.join(dir, "conversation_analysis.json")
      File.write(report_path, JSON.generate(report_hash))
      allow(SFL::Boot).to receive(:call).and_return(boot_result)
      allow(SFL::LLM::Tracing).to receive(:flush)
      allow(SFL::LLM::Tracing).to receive(:shutdown)
      narrator = instance_double(SFL::LLM::Narrators::NarrativeGenerator, call: narrative_sections)
      allow(SFL::LLM::Narrators::NarrativeGenerator).to receive(:new).and_return(narrator)

      status = described_class.run_narrate(report_path, { output_dir: nil, disable_tracing: true })

      expect(status).to eq(0)
      expect(SFL::Boot).to have_received(:call).with(require_llm: true, require_tracing: false, require_db: false)
      expect(narrator).to have_received(:call).with(a_string_including("Opening line followed by full resolution."))
      expect(File.file?(File.join(dir, "narrative_report.md"))).to be(true)
    end
  end

  it "raises UsageError when the report file does not exist" do
    expect { described_class.run_narrate("/nonexistent/report.json", { output_dir: nil, disable_tracing: true }) }
      .to raise_error(SFL::CLI::UsageError, /Report file not found/)
  end
end
