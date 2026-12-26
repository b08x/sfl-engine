# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "tmpdir"
require "fileutils"

RSpec.describe SFL::CLI::Setup::Wizard do
  let(:app_root) { Dir.mktmpdir }
  let(:env_path) { File.join(app_root, ".env") }
  let(:models_path) { File.join(app_root, "config", "models.yml") }
  let(:output) { StringIO.new }
  let(:presenter) { SFL::CLI::Setup::Presenter.new(output:, enabled: false) }

  after { FileUtils.remove_entry(app_root) }

  # Scripted fake replacing TTY::Prompt so specs never block on stdin.
  # rubocop:disable-next Metrics/MethodLength -- anonymous fake implements the 4 TTY::Prompt methods used by Wizard
  def build_prompt(responses = {})
    Class.new do
      attr_reader :calls

      def initialize(responses)
        @queues = responses.transform_values { |values| Array(values).dup }
        @calls = []
      end

      def select(message, choices, **options)
        @calls << [:select, message, choices, options]
        next_value(:select)
      end

      def ask(message, **options)
        @calls << [:ask, message, options]
        next_value(:ask)
      end

      def mask(message, **options)
        @calls << [:mask, message, options]
        next_value(:mask)
      end

      def yes?(message, **options)
        @calls << [:yes?, message, options]
        next_value(:yes?)
      end

      def calls_for(kind) = @calls.select { |entry| entry.first == kind }

      private def next_value(kind)
        queue = @queues.fetch(kind) { raise "Unexpected #{kind} prompt call" }
        raise "Exhausted scripted #{kind} prompt responses" if queue.empty?

        value = queue.shift
        raise value if value.is_a?(Exception)

        value
      end
    end.new(responses)
  end

  def write_theme(themes_dir, name, accent: "#7aa2f7", ok_color: "#9ece6a")
    dir = File.join(themes_dir, name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "kitty-theme.conf"), <<~CONF)
      foreground #c0caf5
      background #1a1b26
      color1 #f7768e
      color2 #{ok_color}
      color3 #e0af68
      color4 #{accent}
      color8 #565f89
    CONF
    File.write(File.join(dir, "meta.env"), "COLOR_SCHEME=dark\n")
  end

  def ok_probe(models, url: "http://tinybot:11434/api/tags")
    instance_double(
      SFL::CLI::Setup::OllamaProbe,
      probe: SFL::CLI::Setup::OllamaProbe::Result.new(ok: true, models:, error: nil, url:)
    )
  end

  def failing_probe(error = "Connection refused", url: "http://tinybot:11434/api/tags")
    instance_double(
      SFL::CLI::Setup::OllamaProbe,
      probe: SFL::CLI::Setup::OllamaProbe::Result.new(ok: false, models: [], error:, url:)
    )
  end

  it "runs Quick Setup, deduplicates API keys, skips Ollama key, auto-probes Ollama, and saves" do
    probe = ok_probe(["embeddinggemma:latest", "nomic-embed-text:latest"])
    prompt = build_prompt(
      select: [:quick_setup, :openrouter, "upstage/solar-pro4", :ollama, "embeddinggemma:latest", :save_and_exit],
      ask: [SFL::Boot::DEFAULT_OLLAMA_BASE_URL],
      mask: ["sk-or-test-123"]
    )

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe:)

    expect(code).to eq(0)
    expect(probe).to have_received(:probe).with(SFL::Boot::DEFAULT_OLLAMA_BASE_URL).once
    expect(prompt.calls_for(:mask).map { |call| call[1] }).to eq(["OPENROUTER_API_KEY (optional/blank to skip):"])

    saved_env = SFL::CLI::Setup::EnvFile.new(env_path).values
    expect(saved_env["OPENROUTER_API_KEY"]).to eq("sk-or-test-123")
    expect(saved_env["OLLAMA_BASE_URL"]).to eq(SFL::Boot::DEFAULT_OLLAMA_BASE_URL)

    saved_tasks = SFL::CLI::Setup::ModelsFile.new(path: models_path).load
    expect(saved_tasks["pass_two_annotation"]).to eq("provider" => "openrouter", "model" => "upstage/solar-pro4")
    expect(saved_tasks["embedding"]).to eq("provider" => "ollama", "model" => "embeddinggemma:latest")
    expect(saved_tasks["ingest_classification"]).to eq("provider" => "ollama", "model" => "embeddinggemma:latest")
  end

  it "deduplicates the API key prompt when chat and embedding share the same provider" do
    prompt = build_prompt(
      select: [:quick_setup, :openai, "gpt-4.1-mini", :openai, "text-embedding-3-small", :save_and_exit],
      mask: ["sk-openai-once"]
    )

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe: failing_probe)

    expect(code).to eq(0)
    expect(prompt.calls_for(:mask).size).to eq(1)
    expect(SFL::CLI::Setup::EnvFile.new(env_path).values["OPENAI_API_KEY"]).to eq("sk-openai-once")
  end

  it "falls back to manual model entry when Ollama probe fails" do
    prompt = build_prompt(
      select: %i[quick_setup ollama ollama save_and_exit],
      ask: ["http://offline:11434", "llama3.1:8b", "embeddinggemma:latest"]
    )

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe: failing_probe)

    expect(code).to eq(0)
    expect(output.string).to include("Ollama probe failed (Connection refused). Falling back to manual model entry.")
    saved_tasks = SFL::CLI::Setup::ModelsFile.new(path: models_path).load
    expect(saved_tasks["pass_two_annotation"]["model"]).to eq("llama3.1:8b")
    expect(saved_tasks["embedding"]["model"]).to eq("embeddinggemma:latest")
  end

  it "edits a single task including optional params and later clears params" do
    SFL::CLI::Setup::ModelsFile.new(path: models_path).save(
      "narrative_generation" => { "provider" => "openrouter", "model" => "upstage/solar-pro4" }
    )
    edit_seq = [:edit_task, :narrative_generation, :openrouter, "upstage/solar-pro4"]
    prompt = build_prompt(
      select: [*edit_seq, :edit, *edit_seq, :clear, :save_and_exit],
      ask: %w[0.3 2048 low 42],
      mask: ["", ""]
    )

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe: failing_probe)

    expect(code).to eq(0)
    saved_tasks = SFL::CLI::Setup::ModelsFile.new(path: models_path).load
    expect(saved_tasks["narrative_generation"]).to eq("provider" => "openrouter", "model" => "upstage/solar-pro4")
  end

  it "persists optional params when editing a single task" do
    prompt = build_prompt(
      select: [:edit_task, :narrative_generation, :openrouter, "upstage/solar-pro4", :edit, :save_and_exit],
      ask: %w[0.2 4096 low 7],
      mask: [""]
    )

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe: failing_probe)

    expect(code).to eq(0)
    saved = SFL::CLI::Setup::ModelsFile.new(path: models_path).load["narrative_generation"]
    expect(saved["params"]).to eq("temperature" => 0.2, "max_tokens" => 4096, "reasoning_effort" => "low", "seed" => 7)
  end

  it "supports theme choosing with live preview and handles missing themes_dir gracefully" do
    themes_dir = File.join(app_root, "themes")
    write_theme(themes_dir, "tokyo-night")
    color_presenter = SFL::CLI::Setup::Presenter.new(output:, enabled: true)
    prompt = build_prompt(select: [:choose_theme, "tokyo-night", :quit])

    code = described_class.run(app_root:, themes_dir:, prompt:, output:, presenter: color_presenter, probe: failing_probe)
    expect(code).to eq(0)
    expect(output.string).to include("Theme Preview: tokyo-night (dark)")
    expect(output.string).to include("\e[38;2;")

    missing_out = StringIO.new
    missing_presenter = SFL::CLI::Setup::Presenter.new(output: missing_out, enabled: false)
    missing_prompt = build_prompt(select: %i[choose_theme quit])
    missing_code = described_class.run(
      app_root:, themes_dir: File.join(app_root, "no-such-dir"), prompt: missing_prompt,
      output: missing_out, presenter: missing_presenter, probe: failing_probe
    )

    expect(missing_code).to eq(0)
    expect(missing_out.string).to include("No Sway themes found")
  end

  it "resolves SFL_MODELS_CONFIG relative to app_root and warns before editing and saving" do
    File.write(env_path, "SFL_MODELS_CONFIG=custom/alt_models.yml\n")
    alt_path = File.join(app_root, "custom", "alt_models.yml")
    prompt = build_prompt(
      select: [:edit_task, :embedding, :ollama, "embeddinggemma:latest", :keep, :save_and_exit],
      ask: [SFL::Boot::DEFAULT_OLLAMA_BASE_URL]
    )

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe: ok_probe(["embeddinggemma:latest"]))

    expect(code).to eq(0)
    expect(output.string).to include("SFL_MODELS_CONFIG is set to custom/alt_models.yml; target YAML is #{alt_path}")
    expect(File.exist?(alt_path)).to be(true)
    expect(File.exist?(models_path)).to be(false)
  end

  it "blocks Save & Exit on validation error without corrupting disk" do
    FileUtils.mkdir_p(File.dirname(models_path))
    File.write(models_path, "tasks:\n  pass_two_annotation:\n    provider: openrouter\n    model: original-model\n")
    original_models = File.read(models_path)

    prompt = build_prompt(
      select: [:edit_task, :narrative_generation, :openrouter, "upstage/solar-pro4", :edit, :save_and_exit, :quit],
      ask: ["0.2", "not-an-integer", "", ""],
      mask: [""]
    )

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe: failing_probe)

    expect(code).to eq(0)
    expect(output.string).to include("Cannot save invalid configuration")
    expect(File.read(models_path)).to eq(original_models)
    expect(File.exist?(env_path)).to be(false)
  end

  it "prompts about legacy SFL_TASK_ lines defaulting to No and strips only when confirmed" do
    legacy_key = %w[SFL TASK LEGACY MODEL].join("_")
    File.write(env_path, "#{legacy_key}=old-model\nKEEP_ME=yes\n")

    keep_prompt = build_prompt(select: [:save_and_exit], yes?: [false])
    described_class.run(app_root:, prompt: keep_prompt, output:, presenter:, probe: failing_probe)
    expect(keep_prompt.calls_for(:yes?).first[2]).to eq(default: false)
    expect(File.read(env_path)).to include("#{legacy_key}=old-model")

    strip_prompt = build_prompt(select: [:save_and_exit], yes?: [true])
    described_class.run(app_root:, prompt: strip_prompt, output:, presenter:, probe: failing_probe)
    expect(File.read(env_path)).not_to include(legacy_key)
    expect(File.read(env_path)).to include("KEEP_ME=yes")
  end

  it "exits with 130 on TTY::Reader::InputInterrupt with no partial writes" do
    prompt = build_prompt(select: [TTY::Reader::InputInterrupt.new])

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe: failing_probe)

    expect(code).to eq(130)
    expect(output.string).to include("Setup interrupted")
    expect(File.exist?(env_path)).to be(false)
    expect(File.exist?(models_path)).to be(false)
  end

  it "emits a clear message and exits non-zero on non-TTY stdin when no prompt is injected" do
    code = described_class.run(app_root:, input: StringIO.new, output:, presenter:)

    expect(code).to eq(1)
    expect(output.string).to include("requires an interactive terminal (TTY)")
  end

  it "makes no disk writes when quitting without saving" do
    prompt = build_prompt(
      select: %i[edit_env quit],
      ask: ["postgres://localhost/sfl", SFL::Boot::DEFAULT_OLLAMA_BASE_URL, SFL::Boot::DEFAULT_SPACY_MODEL],
      mask: Array.new(SFL::Boot::REQUIRED_KEY_ENV_BY_PROVIDER.size, "secret")
    )

    code = described_class.run(app_root:, prompt:, output:, presenter:, probe: failing_probe)

    expect(code).to eq(0)
    expect(File.exist?(env_path)).to be(false)
    expect(File.exist?(models_path)).to be(false)
  end
end
