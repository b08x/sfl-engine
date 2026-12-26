# frozen_string_literal: true

module SFL
  module CLI
    module Setup
      # Curated provider metadata and starting-point model IDs for the setup wizard.
      # Derives required API key env names from SFL::Boot::REQUIRED_KEY_ENV_BY_PROVIDER
      # so provider definitions stay anchored in Boot.
      module ModelCatalog
        CUSTOM_MODEL_OPTION = "__custom__"
        CUSTOM_MODEL_LABEL = "Custom model ID..."

        PROVIDER_KEY_ENV = SFL::Boot::REQUIRED_KEY_ENV_BY_PROVIDER.merge(ollama: nil).freeze
        PROVIDERS = SFL::Boot::TaskModelResolver::ALLOWED_PROVIDERS

        MODELS = {
          openrouter: {
            chat: %w[
              upstage/solar-pro4
              anthropic/claude-sonnet-4
              openai/gpt-4.1
              google/gemini-2.5-pro
              mistralai/mistral-large
            ],
            embedding: %w[
              openai/text-embedding-3-small
              openai/text-embedding-3-large
            ],
          },
          gemini: {
            chat: %w[
              gemini-2.5-pro
              gemini-2.5-flash
            ],
            embedding: %w[
              text-embedding-004
            ],
          },
          openai: {
            chat: %w[
              gpt-4.1
              gpt-4.1-mini
              o4-mini
            ],
            embedding: %w[
              text-embedding-3-small
              text-embedding-3-large
            ],
          },
          anthropic: {
            chat: %w[
              claude-sonnet-4-20250514
              claude-opus-4-20250514
              claude-3-5-haiku-20241022
            ],
            embedding: [],
          },
          mistral: {
            chat: %w[
              mistral-large-latest
              mistral-small-latest
            ],
            embedding: %w[
              mistral-embed
            ],
          },
          ollama: {
            chat: %w[
              llama3.1:8b
              qwen2.5:14b
              gemma3:12b
            ],
            embedding: %w[
              embeddinggemma:latest
              nomic-embed-text:latest
              mxbai-embed-large:latest
            ],
          },
        }.freeze

        module_function def providers = PROVIDERS

        module_function def key_env_map = PROVIDER_KEY_ENV

        module_function def provider_key_env(provider)
          key = provider.to_sym
          PROVIDER_KEY_ENV.fetch(key) do
            raise ArgumentError, "unknown provider #{provider.inspect}"
          end
        end

        module_function def requires_api_key?(provider) = !provider_key_env(provider).nil?

        module_function def models_for(provider, capability: "chat")
          provider_models = MODELS.fetch(provider.to_sym) do
            raise ArgumentError, "unknown provider #{provider.inspect}"
          end
          provider_models.fetch(capability.to_sym, [])
        end

        module_function def model_choices(provider, capability: "chat", probed_models: [])
          candidates = (Array(probed_models) + models_for(provider, capability:)).uniq
          choices = candidates.map { |model_id| { name: model_id, value: model_id } }
          choices << { name: CUSTOM_MODEL_LABEL, value: CUSTOM_MODEL_OPTION }
          choices
        end

        module_function def custom_option?(value) = value == CUSTOM_MODEL_OPTION
      end
    end
  end
end
