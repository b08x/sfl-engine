# frozen_string_literal: true

module SFL
  module Boot
    # Resolves each task's provider, model, and optional request params in the
    # order: the task's entry in the parsed YAML models config (`config/models.yml`
    # or `SFL_MODELS_CONFIG`), then the built-in default. Reads no ENV and no
    # database; `env:` and `store:` remain accepted and ignored for transition
    # compatibility.
    class TaskModelResolver
      CAPABILITY_BY_TASK = { embedding: "embedding" }.freeze
      DEFAULT_CAPABILITY = "chat"
      ALLOWED_PROVIDERS = (REQUIRED_KEY_ENV_BY_PROVIDER.keys + [:ollama]).freeze
      DERIVED_DEFAULTS = {
        context_synthesis: :pass_two_annotation,
        narrative_generation: :context_synthesis,
        ingest_classification: :embedding,
        loader_drafting: :pass_two_annotation,
      }.freeze

      # One task's effective model (`source`: `:config` or `:default`, `env_var`: always nil).
      Resolution = Data.define(:task, :provider, :model, :source, :env_var, :params) do
        def to_task_config = LLM::TaskConfig.new(model:, provider:, params:, source:, env_var:)
      end

      def self.capability(task) = CAPABILITY_BY_TASK.fetch(task.to_sym, DEFAULT_CAPABILITY)

      def initialize(config: {}, env: {}, store: nil)
        @config = config || {}
        _ = [env, store]
      end

      # @return [Hash{Symbol => Resolution}] every Boot::TASK_NAMES task, in that order
      def resolve
        entries = normalize_config(@config)
        TASK_NAMES.each_with_object({}) do |task, resolved|
          resolved[task] = resolve_task(task, entries[task], default_for(task, resolved))
        end
      end

      # @return [LLM::Config] each task's TaskConfig, carrying its source
      def call = LLM::Config.new(tasks: resolve.transform_values(&:to_task_config))

      private def normalize_config(raw_config)
        raise Error, "models config tasks must be a Hash" unless raw_config.is_a?(Hash)

        raw_config.each_with_object({}) do |(raw_task, raw_entry), normalized|
          task = raw_task.to_sym
          raise Error, "unknown task #{raw_task.inspect} in models config (expected one of #{TASK_NAMES.join(', ')})" unless TASK_NAMES.include?(task)

          normalized[task] = normalize_entry(task, raw_entry)
        end
      end

      private def normalize_entry(task, raw_entry)
        return {} if raw_entry.nil?
        raise Error, "task #{task} config must be a Hash" unless raw_entry.is_a?(Hash)

        provider = normalize_provider(fetch_key(raw_entry, :provider))
        if provider && !ALLOWED_PROVIDERS.include?(provider)
          raise Error,
            "unknown provider #{provider.inspect} for task #{task} (expected one of #{ALLOWED_PROVIDERS.join(', ')})"
        end

        raw_model = fetch_key(raw_entry, :model)
        { provider:, model: raw_model && Boot.presence(raw_model.to_s), params: normalize_params(task, fetch_key(raw_entry, :params)) }
      end

      private def normalize_params(task, raw_params)
        return {} if raw_params.nil?
        raise Error, "task #{task} params must be a Hash" unless raw_params.is_a?(Hash)

        params = {}
        apply_temperature_param(params, fetch_key(raw_params, :temperature))
        %i[seed max_tokens].each do |key|
          val = fetch_key(raw_params, key)
          params[key] = Boot.env_integer("task #{task} #{key}", val.to_s) unless val.nil?
        end
        effort = Boot.presence(fetch_key(raw_params, :reasoning_effort)&.to_s)
        params[:reasoning_effort] = effort.strip if effort && !effort.strip.casecmp?("none")
        params
      end

      private def apply_temperature_param(params, raw_temperature)
        text = raw_temperature&.to_s&.strip
        return if text.nil? || text.empty?

        text.casecmp?("none") ? params[:omit_temperature] = true : params[:temperature] = raw_temperature.to_f
      end

      private def default_for(task, resolved)
        base = DERIVED_DEFAULTS[task]
        return [resolved.fetch(base).provider, resolved.fetch(base).model] if base
        return [DEFAULT_EMBEDDING_PROVIDER, nil] if task == :embedding

        [DEFAULT_PROVIDER, nil]
      end

      private def resolve_task(task, entry, (default_provider, default_model))
        cfg_provider, cfg_model, params = entry ? entry.values_at(:provider, :model, :params) : [nil, nil, {}]

        if cfg_model
          guard_derived_provider!(task, cfg_provider:, default_provider:)
          return build_resolution(task:, provider: cfg_provider || default_provider, model: cfg_model, source: :config, params:)
        end

        guard_cross_provider_default!(task, provider: cfg_provider, default_provider:, default_model:)
        build_resolution(task:, provider: cfg_provider || default_provider, model: default_model, source: :default, params:)
      end

      private def guard_cross_provider_default!(task, provider:, default_provider:, default_model:)
        return if provider.nil? || default_model.nil? || provider == default_provider

        raise Error, "task #{task} sets provider=#{provider} without a model, which would inherit #{default_provider} " \
          "default model #{default_model.inspect}; set an explicit model for #{provider}"
      end

      private def guard_derived_provider!(task, cfg_provider:, default_provider:)
        return unless cfg_provider.nil? && DERIVED_DEFAULTS.key?(task)

        base_provider = (task == :ingest_classification) ? DEFAULT_EMBEDDING_PROVIDER : DEFAULT_PROVIDER
        return if default_provider == base_provider

        raise Error, "task #{task} sets model without an explicit provider, while its derived default provider is " \
          "#{default_provider} (base default is #{base_provider}); set provider explicitly"
      end

      private def build_resolution(task:, provider:, model:, source:, params:)
        Resolution.new(task:, provider:, model: strip_provider_prefix(provider, model), source:, env_var: nil, params:)
      end

      private def fetch_key(hash, key) = hash.key?(key.to_s) ? hash[key.to_s] : hash[key]
      private def normalize_provider(raw)
        present = Boot.presence(raw&.to_s)
        present && present.strip.downcase.to_sym
      end

      private def strip_provider_prefix(provider, model)
        return model unless model && provider

        prefix = "#{provider}/"
        (model.length > prefix.length && model.downcase.start_with?(prefix.downcase)) ? model[(prefix.length)..] : model
      end
    end
  end
end
