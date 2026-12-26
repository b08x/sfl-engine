# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe SFL::CLI::Setup::Presenter do
  let(:ansi_pattern) { /\e\[[0-9;]*m/ }

  let(:nord_kitty) do
    <<~CONF
      background #2e3440
      foreground #e5e9f0
      color1 #bf616a
      color2 #a3be8c
      color3 #ebcb8b
      color4 #81a1c1
      color8 #4c566a
      url_color #88c0d0
    CONF
  end

  let(:seven_tasks) do
    [
      { task: "ingest_routing", provider: "ollama", model: "qwen3:8b", params: { temperature: 0.0 } },
      { task: "loader_drafting", provider: "anthropic", model: "claude-sonnet-4", params: { max_tokens: 4096 } },
      { task: "clause_segmentation", provider: "openai", model: "gpt-4.1-mini", params: { seed: 42 } },
      { task: "metafunction_annotation", provider: "ollama", model: "qwen3:14b", params: {} },
      { task: "embedding", provider: "ollama", model: "nomic-embed-text", params: nil },
      { task: "review_summary", provider: "openai", model: "gpt-4.1", params: { reasoning_effort: "low" } },
      { task: "prompt_audit", provider: "anthropic", model: "claude-sonnet-4", params: { temperature: "none" } },
    ]
  end

  def build_theme(dir, name: "nord", meta: "COLOR_SCHEME=\"prefer-dark\"\n", enabled: true)
    theme_dir = File.join(dir, name)
    FileUtils.mkdir_p(theme_dir)
    File.write(File.join(theme_dir, "kitty-theme.conf"), nord_kitty)
    File.write(File.join(theme_dir, "meta.env"), meta) if meta
    SFL::CLI::Setup::SwayTheme.load(name, themes_dir: dir, enabled:)
  end

  describe "plain mode (enabled: false)" do
    subject(:presenter) { described_class.new(enabled: false) }

    it "emits no ANSI escape codes across all formatting helpers" do
      outputs = [
        presenter.banner(title: "SFL Setup", subtitle: "Configure providers and models"),
        presenter.section("Secrets"),
        presenter.status("Mode", "interactive", role: :ok),
        presenter.ok("Saved"),
        presenter.warn("Fallback active"),
        presenter.error("Probe failed"),
        presenter.hint("Press Enter to keep current value"),
        presenter.secret_status("OPENAI_API_KEY", configured: true),
        presenter.secret_status("ANTHROPIC_API_KEY", configured: false),
        presenter.task_table(seven_tasks),
        presenter.theme_preview,
      ]

      expect(presenter.enabled?).to be(false)
      outputs.each do |rendered|
        expect(rendered).not_to match(ansi_pattern)
      end
    end
  end

  describe "TTY default detection" do
    it "defaults enabled state from output stream tty?" do
      tty_stream = instance_double(IO, tty?: true)
      pipe_stream = instance_double(IO, tty?: false)

      expect(described_class.new(output: tty_stream).enabled?).to be(true)
      expect(described_class.new(output: pipe_stream).enabled?).to be(false)
    end
  end

  describe "Pastel fallback without SwayTheme" do
    it "delegates colorization to Pastel when enabled with no theme" do
      pastel = Pastel.new(enabled: true)
      presenter = described_class.new(enabled: true, theme: nil, pastel:)

      expect(presenter.enabled?).to be(true)
      expect(presenter.ok("Ready")).to include("Ready")
      expect(presenter.ok("Ready")).to match(ansi_pattern)
      expect(presenter.error("Boom")).to match(ansi_pattern)
      expect(presenter.colorize("plain fg", :fg)).to eq("plain fg")
    end

    it "accepts an injected Pastel collaborator" do
      pastel = instance_double(Pastel::Delegator)
      allow(pastel).to receive(:decorate).with("✓ Done", :green).and_return("<GREEN>✓ Done</GREEN>")
      presenter = described_class.new(enabled: true, pastel:)

      expect(presenter.ok("Done")).to eq("<GREEN>✓ Done</GREEN>")
    end
  end

  describe "active SwayTheme styling" do
    it "emits 24-bit truecolor ANSI sequences from the active theme" do
      Dir.mktmpdir do |dir|
        theme = build_theme(dir)
        presenter = described_class.new(enabled: true, theme:)

        expect(presenter.section("Ollama")).to include("\e[38;2;136;192;208m")
        expect(presenter.ok("Connected")).to include("\e[38;2;163;190;140m")
        expect(presenter.warn("Slow")).to include("\e[38;2;235;203;139m")
        expect(presenter.error("Offline")).to include("\e[38;2;191;97;106m")
        expect(presenter.hint("Optional")).to include("\e[38;2;76;86;106m")
      end
    end

    it "renders a theme swatch and header preview with semantic roles and hex values" do
      Dir.mktmpdir do |dir|
        theme = build_theme(dir)
        presenter = described_class.new(enabled: true, theme:)
        preview = presenter.theme_preview

        expect(preview).to include("Theme Preview: nord (prefer-dark)")
        expect(preview).to include("██")
        expect(preview).to include("#88c0d0")
        expect(preview).to include("#a3be8c")
        expect(preview).to include("#ebcb8b")
        expect(preview).to include("#bf616a")
        expect(preview).to include("accent")
        expect(preview).to include("muted")
      end
    end
  end

  describe "#secret_status" do
    subject(:presenter) { described_class.new(enabled: false) }

    it "renders secrets strictly as configured or unset without leaking raw values" do
      raw_secret = "sk-super-secret-value-12345"

      expect(presenter.secret_status("OPENAI_API_KEY", configured: true)).to eq("  OPENAI_API_KEY: configured")
      expect(presenter.secret_status("OPENAI_API_KEY", configured: false)).to eq("  OPENAI_API_KEY: unset")
      expect(presenter.secret_status("OPENAI_API_KEY", configured: nil)).to eq("  OPENAI_API_KEY: unset")
      expect(presenter.secret_status("OPENAI_API_KEY", configured: "   ")).to eq("  OPENAI_API_KEY: unset")

      leaked_check = presenter.secret_status("OPENAI_API_KEY", configured: raw_secret)
      expect(leaked_check).to eq("  OPENAI_API_KEY: configured")
      expect(leaked_check).not_to include(raw_secret)
    end
  end

  describe "#task_table" do
    subject(:presenter) { described_class.new(enabled: false) }

    it "displays all 7 tasks with task, provider, model, and active params" do
      table = presenter.task_table(seven_tasks)
      lines = table.lines

      expect(lines.first).to include("Task", "Provider", "Model", "Params")
      expect(lines.length).to eq(9) # header + rule + 7 rows
      expect(table).to include("ingest_routing", "ollama", "qwen3:8b", "temperature=0.0")
      expect(table).to include("loader_drafting", "anthropic", "claude-sonnet-4", "max_tokens=4096")
      expect(table).to include("clause_segmentation", "openai", "gpt-4.1-mini", "seed=42")
      expect(table).to include("metafunction_annotation", "qwen3:14b")
      expect(table).to include("embedding", "nomic-embed-text")
      expect(table).to include("review_summary", "reasoning_effort=low")
      expect(table).to include("prompt_audit", "temperature=none")
    end

    it "accepts a task-keyed Hash matching ModelsFile output" do
      task_hash = {
        "ingest_routing" => { "provider" => "ollama", "model" => "qwen3:8b", "params" => { "temperature" => 0.2 } },
      }

      table = presenter.task_table(task_hash)

      expect(table).to include("ingest_routing", "ollama", "qwen3:8b", "temperature=0.2")
    end
  end

  describe "config isolation" do
    it "does not read ENV directly" do
      source = File.read(File.expand_path("../../../lib/sfl/cli/setup/presenter.rb", __dir__))

      expect(source).not_to match(/\bENV\b/)
    end
  end
end
