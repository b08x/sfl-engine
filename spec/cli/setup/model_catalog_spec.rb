# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::CLI::Setup::ModelCatalog do
  it "represents every ALLOWED_PROVIDERS entry and derives API key env names from Boot" do
    allowed = SFL::Boot::TaskModelResolver::ALLOWED_PROVIDERS

    expect(described_class.providers).to eq(allowed)
    expect(described_class.key_env_map.keys).to match_array(allowed)
    SFL::Boot::REQUIRED_KEY_ENV_BY_PROVIDER.each do |provider, env_name|
      expect(described_class.provider_key_env(provider)).to eq(env_name)
      expect(described_class.requires_api_key?(provider)).to be(true)
    end
  end

  it "maps :ollama to a nil API key env and reports no key required" do
    expect(described_class.provider_key_env(:ollama)).to be_nil
    expect(described_class.provider_key_env("ollama")).to be_nil
    expect(described_class.requires_api_key?(:ollama)).to be(false)
  end

  it "raises ArgumentError for unknown providers" do
    expect { described_class.provider_key_env(:unknown) }.to raise_error(ArgumentError, /unknown provider/)
    expect { described_class.models_for(:unknown) }.to raise_error(ArgumentError, /unknown provider/)
  end

  it "provides curated chat and embedding starting-point models and a custom escape hatch" do
    described_class.providers.each do |provider|
      expect(described_class.models_for(provider, capability: "chat")).not_to be_empty
    end
    expect(described_class.models_for(:ollama, capability: "embedding")).not_to be_empty
    expect(described_class.models_for(:anthropic, capability: "embedding")).to eq([])

    choices = described_class.model_choices(:ollama, capability: "chat", probed_models: ["custom-local:7b", "llama3.1:8b"])
    values = choices.map { |choice| choice[:value] }

    expect(values.first).to eq("custom-local:7b")
    expect(values.count("llama3.1:8b")).to eq(1)
    expect(described_class.custom_option?(values.last)).to be(true)
  end
end
