# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Boot::TaskModelResolver do
  let(:config) do
    {
      "pass_two_annotation" => {
        "provider" => "openrouter",
        "model" => "upstage/solar-pro4",
        "params" => {
          "temperature" => 0.2,
          "max_tokens" => 2048,
          "reasoning_effort" => "low",
          "seed" => 42,
        },
      },
      "pass_two_grouped_annotation" => {
        "provider" => "openrouter",
        "model" => "batch/model",
      },
      "embedding" => {
        "provider" => "ollama",
        "model" => "embeddinggemma:latest",
      },
      "loader_drafting" => {
        "provider" => "mistral",
        "model" => "mistral-large",
      },
    }
  end

  def resolved(resolver) = resolver.resolve.transform_values { |res| [res.provider, res.model, res.source, res.env_var] }

  it "resolves each task from config or built-in defaults only, ignoring store and env" do
    store = Struct.new(:called) do
      def assignments
        self.called = true
      end
    end.new(false)

    env = {
      "SFL_TASK_PASS_TWO_ANNOTATION_MODEL" => "ignored/env-model",
      "SFL_TASK_LOADER_DRAFTING_PROVIDER" => "gemini",
      "EMBEDDING_MODEL" => "ignored-embedding",
    }

    expect(resolved(described_class.new(config:, env:, store:))).to eq(
      pass_two_annotation: [:openrouter, "upstage/solar-pro4", :config, nil],
      pass_two_grouped_annotation: [:openrouter, "batch/model", :config, nil],
      context_synthesis: [:openrouter, "upstage/solar-pro4", :default, nil],
      narrative_generation: [:openrouter, "upstage/solar-pro4", :default, nil],
      embedding: [:ollama, "embeddinggemma:latest", :config, nil],
      ingest_classification: [:ollama, "embeddinggemma:latest", :default, nil],
      loader_drafting: [:mistral, "mistral-large", :config, nil]
    )
    expect(store.called).to be(false)
  end

  it "resolves strictly from built-in defaults when config is empty" do
    resolutions = described_class.new(config: {}).resolve

    expect(resolutions.values.map(&:source).uniq).to eq([:default])
    expect(resolutions[:pass_two_annotation]).to have_attributes(provider: :openrouter, model: nil, source: :default,
      env_var: nil)
    expect(resolutions[:embedding]).to have_attributes(provider: :ollama, model: nil, source: :default, env_var: nil)
  end

  it "flows optional per-task params into TaskConfig#params" do
    llm_config = described_class.new(config:).call

    expect(llm_config.for(:pass_two_annotation)).to have_attributes(
      provider: :openrouter,
      model: "upstage/solar-pro4",
      source: :config,
      env_var: nil,
      params: {
        temperature: 0.2,
        max_tokens: 2048,
        reasoning_effort: "low",
        seed: 42,
      }
    )
  end

  it "supports temperature: none and reasoning_effort: none in params" do
    cfg = {
      "pass_two_annotation" => {
        "provider" => "openrouter",
        "model" => "gpt-5.6-luna-pro",
        "params" => { "temperature" => "none", "reasoning_effort" => "none" },
      },
    }

    expect(described_class.new(config: cfg).resolve[:pass_two_annotation].params).to eq(omit_temperature: true)
  end

  it "raises Boot::Error on an unknown task key" do
    expect { described_class.new(config: { "not_a_task" => { "provider" => "openrouter", "model" => "m" } }).resolve }
      .to raise_error(SFL::Boot::Error, /unknown task.*not_a_task/)
  end

  it "raises Boot::Error on an unknown provider key" do
    expect { described_class.new(config: { "pass_two_annotation" => { "provider" => "unknownco", "model" => "m" } }).resolve }
      .to raise_error(SFL::Boot::Error, /unknown provider.*unknownco.*pass_two_annotation/)
  end

  it "raises Boot::Error when a provider overrides a different provider's default model without a model" do
    cfg = config.merge("loader_drafting" => { "provider" => "gemini", "params" => { "max_tokens" => 9 } })

    expect { described_class.new(config: cfg).resolve }
      .to raise_error(SFL::Boot::Error, %r{loader_drafting.*provider=gemini.*openrouter.*upstage/solar-pro4})
  end

  it "keeps provider and params when provider matches the default without a model" do
    cfg = config.merge("loader_drafting" => { "provider" => "openrouter", "params" => { "max_tokens" => 9 } })

    expect(described_class.new(config: cfg).resolve[:loader_drafting]).to have_attributes(
      provider: :openrouter,
      model: "upstage/solar-pro4",
      source: :default,
      params: { max_tokens: 9 }
    )
  end

  it "normalizes whitespace and mixed case on provider" do
    cfg = config.merge("loader_drafting" => { "provider" => "  Mistral ", "model" => "mistral-large" })

    expect(described_class.new(config: cfg).resolve[:loader_drafting]).to have_attributes(
      provider: :mistral,
      model: "mistral-large",
      source: :config
    )
  end

  it "strips a redundant leading matching provider prefix and preserves non-matching prefixes" do
    cfg = {
      "pass_two_annotation" => {
        "provider" => "openrouter",
        "model" => "openrouter/minimax/minimax-m2.7",
      },
      "pass_two_grouped_annotation" => {
        "provider" => "openrouter",
        "model" => "minimax/minimax-m2.7",
      },
    }
    resolutions = described_class.new(config: cfg).resolve

    expect(resolutions[:pass_two_annotation]).to have_attributes(provider: :openrouter, model: "minimax/minimax-m2.7")
    expect(resolutions[:pass_two_grouped_annotation]).to have_attributes(provider: :openrouter,
      model: "minimax/minimax-m2.7")
  end

  it "raises Boot::Error when a derived task sets a model without provider after an upstream provider override" do
    cfg = {
      "pass_two_annotation" => { "provider" => "gemini", "model" => "gemini-2.5-pro" },
      "context_synthesis" => { "model" => "anthropic/claude-sonnet" },
    }

    expect { described_class.new(config: cfg).resolve }
      .to raise_error(SFL::Boot::Error, /context_synthesis.*gemini.*set provider explicitly/)
  end

  it "resolves a derived task with an explicit model and no provider to the base default when upstream is unchanged" do
    cfg = {
      "pass_two_annotation" => { "provider" => "openrouter", "model" => "upstage/solar-pro4" },
      "context_synthesis" => { "model" => "anthropic/claude-sonnet" },
    }

    expect(described_class.new(config: cfg).resolve[:context_synthesis]).to have_attributes(
      provider: :openrouter,
      model: "anthropic/claude-sonnet",
      source: :config,
      env_var: nil
    )
  end

  it "tags each resolution with its task and exposes only :config or :default provenance" do
    resolutions = described_class.new(config:).resolve

    expect(resolutions.map { |task, res| [task, res.task] }).to all(satisfy { |task, own| task == own })
    expect(resolutions.values.map(&:source).uniq).to contain_exactly(:config, :default)
    expect(resolutions.values.map(&:env_var)).to all(be_nil)
  end

  it "names the capability each task needs" do
    expect([described_class.capability(:embedding), described_class.capability("loader_drafting")]).to eq(%w[embedding chat])
  end
end
