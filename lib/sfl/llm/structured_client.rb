# frozen_string_literal: true

require "json"
require "json_schemer"
require "ruby_llm"

module SFL
  module LLM
    # Shared structured-output gateway over RubyLLM (~> 2.1), Schematist, and
    # json_schemer. Builds an isolated per-call RubyLLM.context (never mutating
    # global RubyLLM.configure), enforces task parameter pinning parity with
    # global RubyLLM.configure), enforces per-task parameter pinning, selects
    # wire mode from models.supported_parameters, strips
    # markdown fences/prose, parses with create_additions: false, and validates
    # string-keyed JSON against the contract before symbolizing keys.
    # rubocop:disable-next Metrics/ClassLength -- cohesive adapter encapsulating RubyLLM pinning, wire mode, and JSONSchemer validation
    class StructuredClient
      class ConfigurationError < Error; end
      class UnusableResponseError < Error; end

      UNSUPPORTED_PARAMS = %i[seed].freeze
      ANTHROPIC_UNSUPPORTED_PARAMS = %i[seed reasoning_effort].freeze
      FIXED_SAMPLING_ANTHROPIC_MODELS = %w[claude-opus-4-7].freeze

      # rubocop:disable-next Metrics/ParameterLists -- explicit DI keywords mirror TaskConfig + catalog metadata
      def initialize(provider:, model:, api_key: nil, api_base: nil, params: {}, supported_parameters: nil,
        wire_mode: nil, fixed_sampling: nil, context_factory: nil, logger: Core::Ports::Null::Logger.new
      )
        @provider = provider
        @model = model
        @api_key = api_key
        @api_base = api_base
        @params = params || {}
        @supported_parameters = Array(supported_parameters).map(&:to_s)
        @wire_mode = wire_mode
        @fixed_sampling = fixed_sampling
        @context_factory = context_factory || -> (&block) { RubyLLM.context(&block) }
        @logger = logger
      end

      def call(contract:, instructions:, prompt:)
        provider = resolve_provider!
        effective_params = prepare_params!(provider)
        schema_hash = contract.new.to_json_schema
        mode = resolved_wire_mode

        chat = build_chat(provider, effective_params, instructions:, schema_hash:, mode:)
        response = chat.ask(prompt)
        record_generation(provider, instructions, prompt, response, mode)
        reject_unusable!(response)

        data = decode_payload(response.content)
        validate_against_schema!(schema_hash, data, response.content)
        ResponseSymbolizer.call(data)
      end

      def resolved_wire_mode
        return @wire_mode if @wire_mode

        @supported_parameters.include?("structured_outputs") ? :native_schema : :prompt_embedded
      end

      private def resolve_provider!
        provider = @provider.to_sym
        return provider if RubyLLM::Provider.providers.key?(provider)

        raise ConfigurationError, "RubyLLM has no provider #{provider.inspect}"
      end

      private def prepare_params!(provider)
        anthropic = provider == :anthropic
        unsupported = anthropic ? ANTHROPIC_UNSUPPORTED_PARAMS : UNSUPPORTED_PARAMS
        bad = unsupported.select { |key| !@params[key].nil? || (key == :seed && @params.key?(:seed)) }
        raise ConfigurationError, "cannot pin #{bad.join(', ')} on #{provider}; remove it from the task config" unless bad.empty?
        return @params unless anthropic

        reject_fixed_sampling!
        (@params.key?(:temperature) || @params.key?(:omit_temperature)) ? @params : @params.merge(omit_temperature: true)
      end

      private def reject_fixed_sampling!
        return unless @params.key?(:temperature) && !@params[:temperature].nil? && !@params[:omit_temperature]

        fixed = @fixed_sampling.nil? ? FIXED_SAMPLING_ANTHROPIC_MODELS.include?(@model.to_s) : @fixed_sampling
        return unless fixed

        raise ConfigurationError, "#{@model} uses fixed sampling and rejects a configured temperature " \
          "(#{@params[:temperature]}); set this task's temperature to none"
      end

      private def build_chat(provider, effective_params, instructions:, schema_hash:, mode:)
        context = @context_factory.call do |config|
          apply_credential(config, provider)
          apply_api_base(config, provider)
        end
        chat = context.chat(model: @model, provider:, assume_model_exists: true)
        chat.with_instructions((mode == :prompt_embedded) ? embed_schema(instructions, schema_hash) : instructions)
        chat.with_schema(schema_hash) if mode == :native_schema
        apply_params(chat, effective_params)
        chat
      end

      private def apply_credential(config, provider)
        return if @api_key.nil?

        setter = :"#{provider}_api_key="
        raise ConfigurationError, "RubyLLM has no api key setting for provider #{provider.inspect}" unless config.respond_to?(setter)

        config.public_send(setter, @api_key)
      end

      private def apply_api_base(config, provider)
        setter = :"#{provider}_api_base="
        config.public_send(setter, @api_base) if !@api_base.nil? && config.respond_to?(setter)
      end

      private def apply_params(chat, effective_params)
        chat.with_temperature(effective_params[:temperature]) if !effective_params[:omit_temperature] && !effective_params[:temperature].nil?
        chat.with_max_output_tokens(effective_params[:max_tokens]) unless effective_params[:max_tokens].nil?
        chat.with_thinking(effort: effective_params[:reasoning_effort]) unless effective_params[:reasoning_effort].nil?
      end

      private def embed_schema(instructions, schema_hash)
        "#{instructions}\n\n" \
          "Respond with a single valid JSON object matching this JSON Schema (no markdown fences, no prose):\n" \
          "#{JSON.generate(schema_hash)}"
      end

      private def reject_unusable!(response)
        raw_stop = provider_stop_reason(response)
        refused = response.content_filtered? || raw_stop == "refusal"
        raise UnusableResponseError, "provider refused the request (stop_reason #{stop_reason(response, raw_stop)})" if refused

        content = response.content
        empty = content.nil? || (content.is_a?(String) && content.strip.empty?)
        raise UnusableResponseError, "provider returned no text (stop_reason #{stop_reason(response, raw_stop)})" if empty
      end

      private def provider_stop_reason(response)
        body = response.raw.body if response.respond_to?(:raw) && response.raw.respond_to?(:body)
        body.is_a?(Hash) ? body["stop_reason"] : nil
      end

      private def stop_reason(response, raw_stop)
        finish = response.respond_to?(:finish_reason) ? response.finish_reason.inspect : "nil"
        raw_stop ? "#{finish} / provider #{raw_stop}" : finish
      end

      private def decode_payload(content)
        return stringify_keys(content) if content.is_a?(Hash)

        cleaned = strip_fences_and_prose(content.to_s)
        parse_json(cleaned)
      rescue JSON::ParserError => e
        raise ContractViolation.new(
          errors: [{ data_pointer: "", schema_pointer: "", type: "json_parse", detail: e.message }],
          raw_content: content
        )
      end

      private def record_generation(provider, instructions, prompt, response, mode)
        raw_output = response.content.is_a?(String) ? response.content : JSON.generate(response.content)
        OtelInstrumenter.record_generation(
          provider:, model: @model, input: JSON.generate(instructions:, prompt:), output: raw_output,
          wire_mode: mode, tokens: (response.tokens if response.respond_to?(:tokens)),
          finish_reason: (response.finish_reason if response.respond_to?(:finish_reason))
        )
      end

      private def parse_json(text)
        JSON::VERSION.start_with?("2.") ? JSON.parse(text, create_additions: false) : JSON.parse(text)
      end

      private def strip_fences_and_prose(text)
        fenced = text[/```(?:json)?\s*\n?(.*?)\n?\s*```/m, 1]
        candidate = (fenced || text).strip
        start_idx = candidate.index("{")
        end_idx = candidate.rindex("}")
        return candidate unless start_idx && end_idx && end_idx >= start_idx

        candidate[start_idx..end_idx]
      end

      private def stringify_keys(value)
        case value
        when Hash then value.to_h { |key, nested| [key.to_s, stringify_keys(nested)] }
        when Array then value.map { |nested| stringify_keys(nested) }
        else value
        end
      end

      private def validate_against_schema!(schema_hash, data, raw_content)
        violations = JSONSchemer.schema(schema_hash).validate(data).to_a
        return if violations.empty?

        errors = violations.map do |err|
          {
            data_pointer: err["data_pointer"].to_s,
            schema_pointer: err["schema_pointer"].to_s,
            type: err["type"].to_s,
            detail: err["error"].to_s,
          }
        end
        raise ContractViolation.new(errors:, raw_content:)
      end
    end
  end
end
