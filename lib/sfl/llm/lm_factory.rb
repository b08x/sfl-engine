# frozen_string_literal: true

module SFL
  module LLM
    # Builds a StructuredClient (or returns plain provider credentials) for a
    # given task, resolving {provider, model, params} from an injected Config.
    class LMFactory
      # @param env [#[]] provider API keys, passed by Boot
      def initialize(config:, env:)
        @config = config
        @env = env
      end

      # @param task [Symbol] e.g. :pass_two_annotation
      # @param supported_parameters [Array<String>, nil] provider-reported model capabilities
      # @param logger [Core::Ports::Logger]
      # @return [StructuredClient]
      def for(task, supported_parameters: nil, logger: Core::Ports::Null::Logger.new)
        structured_client_for(task, supported_parameters:, logger:)
      end

      # @param task [Symbol] e.g. :pass_two_annotation
      # @param supported_parameters [Array<String>, nil] provider-reported model capabilities
      # @param logger [Core::Ports::Logger]
      # @return [StructuredClient]
      def structured_client_for(task, supported_parameters: nil, logger: Core::Ports::Null::Logger.new)
        task_config = config.for(task)
        creds = credentials_for(task)
        StructuredClient.new(
          provider: creds[:provider],
          model: creds[:model],
          api_key: creds[:api_key],
          api_base: creds[:api_base],
          params: task_config.params,
          supported_parameters:,
          logger:
        )
      end

      # The task's provider, model and API key as plain values.
      #
      # @param task [Symbol] e.g. :narrative_generation
      # @return [Hash] provider: String, model: String, api_key: String or nil,
      #   api_base: String or nil (nil for every provider but ollama)
      def credentials_for(task)
        task_config = config.for(task)
        provider_name = task_config.provider&.to_s || "ollama"
        {
          provider: provider_name,
          model: task_config.model,
          api_key: key_for(provider_name),
          api_base: base_for(provider_name),
        }
      end

      attr_reader :config, :env

      # RubyLLM's Ollama provider posts to "<api_base>/chat/completions", Ollama's
      # OpenAI-compatible route under /v1; OLLAMA_BASE_URL names the bare host.
      private def base_for(provider_name)
        return nil unless provider_name == "ollama"

        host = env["OLLAMA_BASE_URL"].to_s.strip
        host = Boot::DEFAULT_OLLAMA_BASE_URL if host.empty?
        host = host.chomp("/")
        host.end_with?("/v1") ? host : "#{host}/v1"
      end

      private def key_for(provider_name)
        case provider_name
        when "openrouter" then env["OPENROUTER_API_KEY"]
        when "openai" then env["OPENAI_API_KEY"]
        when "anthropic" then env["ANTHROPIC_API_KEY"]
        when "gemini" then env["GOOGLE_API_KEY"]
        when "mistral" then env["MISTRAL_API_KEY"]
        else nil
        end
      end
    end
  end
end
