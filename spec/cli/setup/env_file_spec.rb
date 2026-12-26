# frozen_string_literal: true

require "fileutils"
require "spec_helper"
require "tmpdir"

RSpec.describe SFL::CLI::Setup::EnvFile do
  let(:tmpdir) { Dir.mktmpdir }
  let(:env_path) { File.join(tmpdir, ".env") }
  let(:adapter) { described_class.new(env_path) }

  after { FileUtils.remove_entry(tmpdir) }

  describe "#values" do
    it "returns an empty hash when the .env file does not exist" do
      expect(adapter.exists?).to be(false)
      expect(adapter.values).to eq({})
      expect(adapter.legacy_keys).to eq([])
      expect(adapter.legacy_lines).to eq([])
    end

    it "reads managed keys while ignoring comments, blank lines, and unmanaged keys" do
      File.write(env_path, <<~ENV)
        # Header comment

        UNMANAGED_VAR=ignore-me
        DATABASE_URL=postgres://user:pass@localhost:5432/sfl
        export OPENROUTER_API_KEY="sk-or-123"
        OLLAMA_BASE_URL='http://localhost:11434'
        SPACY_MODEL=en_core_web_sm # inline comment
        LANGFUSE_HOST=https://cloud.langfuse.com
      ENV

      expect(adapter.values).to eq(
        "DATABASE_URL" => "postgres://user:pass@localhost:5432/sfl",
        "OPENROUTER_API_KEY" => "sk-or-123",
        "OLLAMA_BASE_URL" => "http://localhost:11434",
        "SPACY_MODEL" => "en_core_web_sm",
        "LANGFUSE_HOST" => "https://cloud.langfuse.com"
      )
    end

    it "unescapes double-quoted values and leaves single-quoted values literal" do
      File.write(env_path, <<~ENV)
        OPENAI_API_KEY="line1\\nline2\\"quoted\\"\\\\slash"
        ANTHROPIC_API_KEY='literal\\nvalue'
      ENV

      expect(adapter.values).to eq(
        "OPENAI_API_KEY" => "line1\nline2\"quoted\"\\slash",
        "ANTHROPIC_API_KEY" => 'literal\nvalue'
      )
    end
  end

  describe "#legacy_keys and #legacy_lines" do
    it "detects legacy lines matching the legacy prefix without matching comments" do
      legacy_var = "SFL_TASK_OLD_MODEL"
      other_legacy = "SFL_TASK_OTHER_PROVIDER"
      File.write(env_path, <<~ENV)
        # #{legacy_var}=commented_out
        #{legacy_var}=gpt-4o
        export #{other_legacy}=openai
        OLLAMA_BASE_URL=http://localhost:11434
      ENV

      expect(adapter.legacy_keys).to eq([legacy_var, other_legacy])
      expect(adapter.legacy_lines).to eq([
        "#{legacy_var}=gpt-4o",
        "export #{other_legacy}=openai",
      ])
    end
  end

  describe "#write" do
    it "creates a new .env file with mode 0600 and no backup files" do
      changed = adapter.write({
        "DATABASE_URL" => "postgres://localhost/sfl",
        "SFL_LOG_TARGET" => "stderr",
      })

      expect(changed).to be(true)
      expect(File.read(env_path)).to eq(<<~ENV)
        DATABASE_URL=postgres://localhost/sfl
        SFL_LOG_TARGET=stderr
      ENV
      expect(File.stat(env_path).mode & 0o777).to eq(0o600)
      expect(Dir.children(tmpdir)).to eq([".env"])
    end

    it "updates keys in place, preserves comments/blank/unmanaged lines, and appends new keys" do
      File.write(env_path, <<~ENV)
        # Top comment

        UNMANAGED="keep me" # keep inline
        export OLLAMA_BASE_URL=http://old:11434
        SFL_TASK_LEGACY_MODEL=old-model
        SFL_LOG_LEVEL=info
      ENV

      changed = adapter.write({ "OLLAMA_BASE_URL" => "http://new:11434", "SPACY_MODEL" => "en_core_web_lg", "LANGFUSE_PUBLIC_KEY" => "pk with spaces" })

      expect(changed).to be(true)
      expect(File.read(env_path)).to eq(<<~ENV)
        # Top comment

        UNMANAGED="keep me" # keep inline
        export OLLAMA_BASE_URL=http://new:11434
        SFL_TASK_LEGACY_MODEL=old-model
        SFL_LOG_LEVEL=info
        SPACY_MODEL=en_core_web_lg
        LANGFUSE_PUBLIC_KEY="pk with spaces"
      ENV
      expect(Dir.children(tmpdir)).to eq([".env"])
    end

    it "removes legacy lines only when remove_legacy: true" do
      legacy_var = "SFL_TASK_LEGACY_MODEL"
      File.write(env_path, <<~ENV)
        # Keep comment
        #{legacy_var}=old-model
        SFL_LOG_LEVEL=info
      ENV

      expect(adapter.write({}, remove_legacy: false)).to be(false)
      expect(File.read(env_path)).to include(legacy_var)

      expect(adapter.write({}, remove_legacy: true)).to be(true)
      expect(File.read(env_path)).to eq(<<~ENV)
        # Keep comment
        SFL_LOG_LEVEL=info
      ENV
    end

    it "is a no-op and does not invoke File.write when content is unchanged" do
      File.write(env_path, "SFL_LOG_TARGET=stderr\nSFL_LOG_LEVEL=info\n")
      allow(File).to receive(:write).and_call_original

      changed = adapter.write({ "SFL_LOG_TARGET" => "stderr", "SFL_LOG_LEVEL" => "info" })

      expect(changed).to be(false)
      expect(File).not_to have_received(:write)
    end

    it "handles appending when the existing file lacks a trailing newline" do
      File.write(env_path, "SFL_LOG_TARGET=stderr")

      changed = adapter.write({ "SFL_LOG_LEVEL" => "debug" })

      expect(changed).to be(true)
      expect(File.read(env_path)).to eq("SFL_LOG_TARGET=stderr\nSFL_LOG_LEVEL=debug\n")
    end

    it "skips nil values in updates" do
      File.write(env_path, "SFL_LOG_LEVEL=warn\n")

      changed = adapter.write({ "SFL_LOG_LEVEL" => nil, "SFL_LOG_TARGET" => "stderr" })

      expect(changed).to be(true)
      expect(File.read(env_path)).to eq("SFL_LOG_LEVEL=warn\nSFL_LOG_TARGET=stderr\n")
    end
  end
end
