# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::LMFactory do
  let(:config) { Struct.new(:task_config) { def for(_task) = task_config }.new(task_config) }
  let(:env) { { "OPENROUTER_API_KEY" => "or-test-key" } }
  let(:factory) { described_class.new(config:, env:) }
  let(:task_config) do
    SFL::LLM::TaskConfig.new(model: "cognitivecomputations/dolphin-mistral-24b-venice-edition",
      provider: :openrouter, params: { temperature: 0.2, max_tokens: 2048 })
  end

  describe "#for" do
    it "delegates to #structured_client_for and returns a StructuredClient" do
      client = factory.for(:pass_two_annotation, supported_parameters: %w[structured_outputs])

      expect(client).to be_a(SFL::LLM::StructuredClient)
      expect(client.resolved_wire_mode).to eq(:native_schema)
    end
  end

  describe "#structured_client_for" do
    it "builds a StructuredClient with resolved credentials and params" do
      client = factory.structured_client_for(:pass_two_annotation,
        supported_parameters: %w[structured_outputs temperature])

      expect(client).to be_a(SFL::LLM::StructuredClient)
      expect(client.resolved_wire_mode).to eq(:native_schema)
    end

    it "defaults to prompt-embedded mode when supported_parameters is omitted" do
      client = factory.structured_client_for(:pass_two_annotation)

      expect(client.resolved_wire_mode).to eq(:prompt_embedded)
    end
  end

  describe "#credentials_for" do
    context "with a provider the key mapping does not cover" do
      let(:task_config) { SFL::LLM::TaskConfig.new(model: "test-model", provider: :test_provider) }

      it "returns the provider as a String, the model, and a nil api key" do
        expect(factory.credentials_for(:narrative_generation))
          .to eq(provider: "test_provider", model: "test-model", api_key: nil, api_base: nil)
      end
    end

    context "with a provider the key mapping covers" do
      let(:task_config) { SFL::LLM::TaskConfig.new(model: "test-model", provider: :openrouter) }

      it "returns the configured API key" do
        expect(factory.credentials_for(:narrative_generation))
          .to eq(provider: "openrouter", model: "test-model", api_key: "or-test-key", api_base: nil)
      end
    end

    context "with the ollama provider" do
      let(:task_config) { SFL::LLM::TaskConfig.new(model: "test-model", provider: :ollama) }

      it "uses OLLAMA_BASE_URL from the injected env as the /v1 route" do
        factory = described_class.new(config:, env: { "OLLAMA_BASE_URL" => "http://ollama.test:11434/" })

        expect(factory.credentials_for(:narrative_generation))
          .to eq(provider: "ollama", model: "test-model", api_key: nil, api_base: "http://ollama.test:11434/v1")
      end

      it "keeps a base URL that already ends in /v1" do
        factory = described_class.new(config:, env: { "OLLAMA_BASE_URL" => "http://ollama.test:11434/v1" })

        expect(factory.credentials_for(:narrative_generation)[:api_base]).to eq("http://ollama.test:11434/v1")
      end

      it "falls back to Boot::DEFAULT_OLLAMA_BASE_URL when OLLAMA_BASE_URL is unset or blank" do
        [{}, { "OLLAMA_BASE_URL" => " " }].each do |blank_env|
          factory = described_class.new(config:, env: blank_env)

          expect(factory.credentials_for(:narrative_generation)[:api_base])
            .to eq("#{SFL::Boot::DEFAULT_OLLAMA_BASE_URL}/v1")
        end
      end
    end
  end
end
