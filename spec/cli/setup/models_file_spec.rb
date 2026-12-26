# frozen_string_literal: true

require "tmpdir"

RSpec.describe SFL::CLI::Setup::ModelsFile do
  around do |example|
    Dir.mktmpdir do |dir|
      self.tmpdir = dir
      example.run
    end
  end

  attr_accessor :tmpdir

  let(:path) { File.join(tmpdir, "models.yml") }
  let(:adapter) { described_class.new(path:) }

  describe "#load" do
    it "returns an empty hash when the file does not exist" do
      expect(adapter.load).to eq({})
    end

    it "loads valid YAML tasks safely" do
      yaml = <<~YAML
        tasks:
          pass_two_annotation:
            provider: openrouter
            model: upstage/solar-pro4
            params:
              temperature: 0.2
              max_tokens: 4096
              reasoning_effort: low
              seed: 42
          embedding:
            provider: ollama
            model: embeddinggemma:latest
      YAML
      File.write(path, yaml)

      loaded = adapter.load
      expect(loaded["pass_two_annotation"]["params"]).to eq(
        "temperature" => 0.2, "max_tokens" => 4096, "reasoning_effort" => "low", "seed" => 42
      )
      expect(loaded["embedding"]).to eq("provider" => "ollama", "model" => "embeddinggemma:latest")
    end

    it "returns an empty hash when tasks is nil" do
      File.write(path, "tasks:\n")

      expect(adapter.load).to eq({})
    end

    it "raises SFL::Boot::Error on malformed YAML" do
      File.write(path, "tasks: [unclosed\n")

      expect { adapter.load }.to raise_error(SFL::Boot::Error, /cannot load models config/)
    end

    it "raises SFL::Boot::Error on non-Hash root" do
      File.write(path, "- item1\n- item2\n")

      expect { adapter.load }.to raise_error(SFL::Boot::Error, /must be a YAML mapping at the root/)
    end

    it "raises SFL::Boot::Error when tasks is not a Hash" do
      File.write(path, "tasks:\n  - bad\n")

      expect { adapter.load }.to raise_error(SFL::Boot::Error, /'tasks' must be a YAML mapping/)
    end
  end

  describe "#save" do
    let(:valid_tasks) do
      {
        pass_two_annotation: {
          provider: "openrouter",
          model: "upstage/solar-pro4",
          params: {
            temperature: 0.2,
            max_tokens: 4096,
            reasoning_effort: "low",
            seed: 42,
          },
        },
        embedding: {
          provider: "ollama",
          model: "embeddinggemma:latest",
          params: {},
        },
      }
    end

    it "writes clean YAML with header covering all 7 task names and round-trips params" do
      adapter.save(valid_tasks)

      raw = File.read(path)
      SFL::Boot::TASK_NAMES.each do |task_name|
        expect(raw).to include(task_name.to_s)
      end
      expect(raw).to include("temperature", "max_tokens", "reasoning_effort", "seed")

      reloaded = adapter.load
      expect(reloaded["pass_two_annotation"]["params"]).to eq(
        "temperature" => 0.2,
        "max_tokens" => 4096,
        "reasoning_effort" => "low",
        "seed" => 42
      )
      expect(reloaded["embedding"]).not_to have_key("params")
    end

    it "preserves 'none' sentinel values for temperature and reasoning_effort" do
      adapter.save(
        pass_two_annotation: {
          provider: "openai",
          model: "gpt-5",
          params: { temperature: "none", reasoning_effort: "none" },
        }
      )

      reloaded = adapter.load
      expect(reloaded["pass_two_annotation"]["params"]).to eq(
        "temperature" => "none",
        "reasoning_effort" => "none"
      )
    end

    it "refuses to write disk on unknown task" do
      expect do
        adapter.save(not_a_real_task: { provider: "openrouter", model: "x" })
      end.to raise_error(SFL::Boot::Error, /unknown task/)

      expect(File.exist?(path)).to be(false)
    end

    it "refuses to write disk on unknown provider" do
      expect do
        adapter.save(pass_two_annotation: { provider: "bogus", model: "x" })
      end.to raise_error(SFL::Boot::Error, /unknown provider/)

      expect(File.exist?(path)).to be(false)
    end

    it "refuses to write disk on cross-provider default guard violation" do
      tasks = {
        pass_two_annotation: { provider: "openrouter", model: "upstage/solar-pro4" },
        context_synthesis: { provider: "gemini" },
      }

      expect do
        adapter.save(tasks)
      end.to raise_error(SFL::Boot::Error, /without a model/)

      expect(File.exist?(path)).to be(false)
    end

    it "writes directly without creating .bak backup files" do
      File.write(path, "# custom comment\ntasks: {}\n")
      original_inode = File.stat(path).ino

      adapter.save(valid_tasks)

      expect(File.stat(path).ino).to eq(original_inode)
      expect(Dir.glob(File.join(tmpdir, "*.bak*"))).to be_empty
      expect(File.read(path)).not_to include("# custom comment")
    end

    it "creates new files with mode 0644 and preserves existing mode on overwrite" do
      adapter.save(valid_tasks)
      expect(File.stat(path).mode & 0o7777).to eq(0o644)

      File.chmod(0o600, path)
      adapter.save(valid_tasks)
      expect(File.stat(path).mode & 0o7777).to eq(0o600)
    end
  end

  describe "#serialize" do
    it "returns formatted YAML without touching disk" do
      yaml = adapter.serialize(
        pass_two_annotation: { provider: "openrouter", model: "upstage/solar-pro4" }
      )

      expect(yaml).to start_with("# Non-secret per-task LLM configuration")
      expect(yaml).to include("pass_two_annotation:")
      expect(File.exist?(path)).to be(false)
    end
  end
end
