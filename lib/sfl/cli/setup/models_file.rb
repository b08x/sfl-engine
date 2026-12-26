# frozen_string_literal: true

require "fileutils"
require "yaml"

module SFL
  module CLI
    module Setup
      # Safe YAML adapter for `config/models.yml` (or an explicit path).
      # Gates every write through {SFL::Boot::TaskModelResolver#resolve} and
      # overwrites the target file directly via `File.write` (preserving mode
      # or defaulting to `0644` for new files; no temp-rename or `.bak` files).
      class ModelsFile
        DEFAULT_MODE = 0o644
        PARAM_KEYS = %w[temperature max_tokens reasoning_effort seed].freeze
        HEADER_COMMENT = <<~YAML.freeze
          # Non-secret per-task LLM configuration for SFL Engine.
          # Override this path with SFL_MODELS_CONFIG. API keys remain in .env.
          # Supported providers: #{Boot::TaskModelResolver::ALLOWED_PROVIDERS.join(', ')}.
          # Tasks: #{Boot::TASK_NAMES.join(', ')}.
          # Optional per-task params: temperature (number or "none"), max_tokens,
          # reasoning_effort (string or "none"), seed.

        YAML

        attr_reader :path

        def initialize(path: Boot::DEFAULT_MODELS_CONFIG_PATH)
          @path = path.to_s
        end

        def load
          return {} unless File.exist?(path)

          parsed = YAML.safe_load_file(path, permitted_classes: [], aliases: false)
          raise Boot::Error, "models config #{path} must be a YAML mapping at the root" unless parsed.is_a?(Hash)

          extract_tasks(parsed)
        rescue Psych::Exception, SystemCallError => e
          raise Boot::Error, "cannot load models config #{path}: #{e.class}: #{e.message}"
        end

        def validate(tasks)
          Boot::TaskModelResolver.new(config: tasks).resolve
        end

        def serialize(tasks)
          validate(tasks)
          render(tasks)
        end

        def save(tasks)
          validate(tasks)
          write_direct(render(tasks))
          path
        end

        private def extract_tasks(parsed)
          tasks = parsed.fetch("tasks", {})
          return {} if tasks.nil?
          raise Boot::Error, "models config #{path} 'tasks' must be a YAML mapping" unless tasks.is_a?(Hash)

          tasks
        end

        private def render(tasks)
          body = YAML.dump("tasks" => normalize_tasks(tasks)).delete_prefix("---\n")
          "#{HEADER_COMMENT}#{body}"
        end

        private def write_direct(content)
          existing = File.exist?(path)
          mode = existing ? (File.stat(path).mode & 0o7777) : DEFAULT_MODE
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, content)
          File.chmod(mode, path)
        end

        private def normalize_tasks(tasks)
          Boot::TASK_NAMES.each_with_object({}) do |task, normalized|
            key = task.to_s
            next unless tasks.key?(key) || tasks.key?(task)

            raw_entry = tasks.key?(key) ? tasks[key] : tasks[task]
            normalized[key] = normalize_entry(raw_entry)
          end
        end

        private def normalize_entry(raw_entry)
          return {} if raw_entry.nil?

          entry = {}
          provider = fetch_string(raw_entry, "provider")
          model = fetch_string(raw_entry, "model")
          params = normalize_params(fetch_raw(raw_entry, "params"))

          entry["provider"] = provider if provider
          entry["model"] = model if model
          entry["params"] = params unless params.empty?
          entry
        end

        private def normalize_params(raw_params)
          return {} if raw_params.nil?

          PARAM_KEYS.each_with_object({}) do |key, params|
            value = fetch_raw(raw_params, key)
            next if blank_value?(value)

            params[key] = coerce_param(key, value)
          end
        end

        private def coerce_param(key, value)
          case key
          when "seed", "max_tokens"
            Integer(value.to_s, 10)
          when "reasoning_effort"
            value.to_s.strip
          when "temperature"
            value.to_s.strip.casecmp?("none") ? "none" : value
          end
        end

        private def fetch_raw(hash, key)
          hash.key?(key) ? hash[key] : hash[key.to_sym]
        end

        private def fetch_string(hash, key)
          value = fetch_raw(hash, key)
          Boot.presence(value&.to_s)&.strip
        end

        private def blank_value?(value)
          value.nil? || value.to_s.strip.empty?
        end
      end
    end
  end
end
