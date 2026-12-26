# frozen_string_literal: true

require "tty-prompt"

module SFL
  module CLI
    module Setup
      # Interactive setup wizard coordinating .env and config/models.yml editing
      # through injected collaborators. Menu actions dispatch via strategy handlers.
      # rubocop:disable-next Metrics/ClassLength -- wizard coordinates 7 focused menu strategies over shared session state
      class Wizard
        EXIT_OK = 0
        EXIT_NON_TTY = 1
        EXIT_INTERRUPT = 130

        CHAT_TASKS = %i[
          pass_two_annotation
          pass_two_grouped_annotation
          context_synthesis
          narrative_generation
          loader_drafting
        ].freeze

        EMBEDDING_TASKS = %i[
          embedding
          ingest_classification
        ].freeze

        MENU_CHOICES = [
          { name: "Quick Setup (recommended)", value: :quick_setup },
          { name: "Edit Task", value: :edit_task },
          { name: "Edit Env", value: :edit_env },
          { name: "Choose Theme", value: :choose_theme },
          { name: "Validate / Probe", value: :validate_probe },
          { name: "Save & Exit", value: :save_and_exit },
          { name: "Quit (without saving)", value: :quit },
        ].freeze

        PARAM_MODE_CHOICES = [
          { name: "Keep current params", value: :keep },
          { name: "Edit params", value: :edit },
          { name: "Clear params", value: :clear },
        ].freeze

        # rubocop:disable Metrics/ParameterLists -- explicit DI seams for prompt, streams, adapters, and probe
        def self.run(
          app_root:,
          themes_dir: nil,
          prompt: nil,
          input: $stdin,
          output: $stdout,
          env_file: nil,
          models_file: nil,
          presenter: nil,
          probe: nil
        )
          new(
            app_root:,
            themes_dir:,
            prompt:,
            input:,
            output:,
            env_file:,
            models_file:,
            presenter:,
            probe:
          ).run
        end

        def initialize(
          app_root:,
          themes_dir: nil,
          prompt: nil,
          input: $stdin,
          output: $stdout,
          env_file: nil,
          models_file: nil,
          presenter: nil,
          probe: nil
        )
          @app_root = app_root.to_s
          @themes_dir = themes_dir
          @input = input
          @output = output
          @prompt = prompt
          @env_file = env_file || EnvFile.new(File.join(@app_root, ".env"))
          @env_updates = @env_file.values.dup
          @models_config_override = resolve_models_config_override
          @models_file = models_file || build_models_file
          @presenter = presenter || Presenter.new(output: @output)
          @probe = probe || OllamaProbe.new
          @tasks = load_initial_tasks
          @handlers = build_handlers
          @done = false
          @exit_code = EXIT_OK
        end
        # rubocop:enable Metrics/ParameterLists

        def run
          return handle_non_tty if @prompt.nil? && !tty?(@input)

          @prompt ||= TTY::Prompt.new(input: @input, output: @output)
          run_session
        rescue TTY::Reader::InputInterrupt
          write_line("")
          write_line(@presenter.warn("Setup interrupted. No changes were written."))
          EXIT_INTERRUPT
        end

        # Altitude 2: session loop and strategy action handlers.

        private def run_session
          write_line(@presenter.banner(title: "SFL Engine Setup Wizard", subtitle: "Configure models.yml and .env"))
          warn_models_config_override if @models_config_override

          until @done
            print_summary
            action = @prompt.select("Choose an action:", MENU_CHOICES, default: 1)
            @handlers.fetch(action) { method(:run_unknown_action) }.call
          end

          @exit_code
        end

        private def run_quick_setup
          write_line(@presenter.section("Quick Setup"))
          probed_cache = {}

          chat_provider = select_provider("Chat provider:", current_provider(:pass_two_annotation, Boot::DEFAULT_PROVIDER))
          chat_model = choose_model_for_provider(chat_provider, capability: "chat", probed_cache:,
            current: current_model(:pass_two_annotation))

          embedding_provider = select_provider("Embedding provider:",
            current_provider(:embedding, Boot::DEFAULT_EMBEDDING_PROVIDER))
          embedding_model = choose_model_for_provider(embedding_provider, capability: "embedding", probed_cache:,
            current: current_model(:embedding))

          apply_group_tasks(CHAT_TASKS, provider: chat_provider, model: chat_model)
          apply_group_tasks(EMBEDDING_TASKS, provider: embedding_provider, model: embedding_model)
          prompt_provider_keys([chat_provider, embedding_provider])

          write_line(@presenter.ok("Quick setup updated in memory. Choose 'Save & Exit' to persist."))
        end

        private def run_edit_task
          write_line(@presenter.section("Edit Task"))
          task = @prompt.select("Select a task:", Boot::TASK_NAMES.map { |name| { name: name.to_s, value: name } })
          capability = Boot::TaskModelResolver.capability(task)
          entry = @tasks[task.to_s] || {}

          provider = select_provider("Provider for #{task}:", current_provider(task, default_provider_for(task)))
          model = choose_model_for_provider(provider, capability:, probed_cache: {}, current: entry["model"])
          params = edit_task_params(task, entry["params"])

          updated = { "provider" => provider.to_s, "model" => model }
          updated["params"] = params unless params.nil? || params.empty?
          @tasks[task.to_s] = updated

          prompt_missing_key_for(provider)
          write_line(@presenter.ok("Updated task #{task} in memory."))
        end

        private def run_edit_env
          write_line(@presenter.section("Edit Environment (.env)"))
          prompt_runtime_settings
          prompt_distinct_api_keys
          write_line(@presenter.ok("Environment settings updated in memory."))
        end

        private def run_choose_theme
          write_line(@presenter.section("Choose Theme"))
          available = discover_themes
          if available.empty?
            write_line(@presenter.warn(missing_themes_message))
            return
          end

          choices = [{ name: "default (pastel)", value: nil }] + available.map { |name| { name:, value: name } }
          selected = @prompt.select("Select a theme:", choices)
          theme = selected ? SwayTheme.load(selected, themes_dir: @themes_dir, enabled: @presenter.enabled?) : nil
          @presenter = Presenter.new(output: @output, enabled: @presenter.enabled?, theme:)
          write_line(@presenter.theme_preview(theme))
        end

        private def run_validate_probe
          write_line(@presenter.section("Validate / Probe"))
          validate_current_tasks
          maybe_probe_ollama
        end

        private def run_save_and_exit
          write_line(@presenter.section("Save & Exit"))
          warn_models_config_override if @models_config_override
          return unless validate_before_save

          remove_legacy = remove_legacy?
          @env_file.write(@env_updates, remove_legacy:)
          @models_file.save(@tasks)
          write_line(@presenter.ok("Saved #{@env_file.path} and #{@models_file.path}."))
          @done = true
          @exit_code = EXIT_OK
        end

        private def run_quit
          write_line(@presenter.hint("Exited without saving changes."))
          @done = true
          @exit_code = EXIT_OK
        end

        private def run_unknown_action
          write_line(@presenter.warn("Unknown menu selection."))
        end

        # Altitude 3: setup, prompting, validation, and theme helpers.

        private def build_handlers
          {
            quick_setup: method(:run_quick_setup),
            edit_task: method(:run_edit_task),
            edit_env: method(:run_edit_env),
            choose_theme: method(:run_choose_theme),
            validate_probe: method(:run_validate_probe),
            save_and_exit: method(:run_save_and_exit),
            quit: method(:run_quit),
          }.freeze
        end

        private def print_summary
          write_line("")
          write_line(@presenter.section("Current Configuration"))
          write_line(@presenter.task_table(summary_rows))
          write_line(@presenter.status(".env file", @env_file.path, role: :muted))
          write_line(@presenter.status("Models file", @models_file.path, role: :muted))
          ModelCatalog.key_env_map.values.compact.uniq.each do |key_env|
            write_line(@presenter.secret_status(key_env, configured: present_env?(key_env)))
          end
        end

        private def summary_rows
          Boot::TASK_NAMES.map do |task|
            entry = @tasks[task.to_s] || {}
            { task: task.to_s, provider: entry["provider"], model: entry["model"], params: entry["params"] }
          end
        end

        private def select_provider(message, default_provider)
          choices = ModelCatalog.providers.map { |provider| { name: provider.to_s, value: provider } }
          default_index = ModelCatalog.providers.index(default_provider)
          options = default_index ? { default: default_index + 1 } : {}
          @prompt.select(message, choices, **options)
        end

        private def choose_model_for_provider(provider, capability:, probed_cache:, current:)
          probed = (provider.to_sym == :ollama) ? fetch_ollama_models(probed_cache) : nil
          return ask_manual_model("Enter Ollama #{capability} model ID:", default: current) if provider.to_sym == :ollama && probed.nil?

          choices = ModelCatalog.model_choices(provider, capability:, probed_models: Array(probed))
          selection = @prompt.select("Select #{provider} #{capability} model:", choices)
          return ask_manual_model("Enter custom #{provider} #{capability} model ID:", default: current) if ModelCatalog.custom_option?(selection)

          selection
        end

        private def fetch_ollama_models(probed_cache)
          base_url = ensure_ollama_base_url
          return probed_cache[base_url] if probed_cache.key?(base_url)

          result = @probe.probe(base_url)
          if result.ok? && !result.models.empty?
            write_line(@presenter.ok("Found #{result.models.size} Ollama model(s) at #{result.url}."))
            probed_cache[base_url] = result.models
          elsif result.ok?
            write_line(@presenter.warn("Ollama at #{result.url} returned no models. Enter a model ID manually."))
            probed_cache[base_url] = nil
          else
            write_line(@presenter.warn("Ollama probe failed (#{result.error}). Falling back to manual model entry."))
            probed_cache[base_url] = nil
          end
        end

        private def ensure_ollama_base_url
          existing = @env_updates["OLLAMA_BASE_URL"]
          return existing unless existing.nil? || existing.strip.empty?

          entered = @prompt.ask("Ollama base URL:", default: Boot::DEFAULT_OLLAMA_BASE_URL)
          url = (entered.nil? || entered.strip.empty?) ? Boot::DEFAULT_OLLAMA_BASE_URL : entered.strip
          @env_updates["OLLAMA_BASE_URL"] = url
          url
        end

        private def ask_manual_model(message, default:)
          options = default ? { default: } : {}
          @prompt.ask(message, **options).to_s.strip
        end

        private def apply_group_tasks(tasks, provider:, model:)
          tasks.each do |task|
            existing = @tasks[task.to_s] || {}
            updated = { "provider" => provider.to_s, "model" => model }
            updated["params"] = existing["params"] if existing["params"].is_a?(Hash) && !existing["params"].empty?
            @tasks[task.to_s] = updated
          end
        end

        private def prompt_provider_keys(providers)
          keys = providers.filter_map { |provider| ModelCatalog.provider_key_env(provider) }.uniq
          keys.each { |key_env| prompt_secret(key_env) }
        end

        private def prompt_missing_key_for(provider)
          key_env = ModelCatalog.provider_key_env(provider)
          return unless key_env && !present_env?(key_env)

          prompt_secret(key_env)
        end

        private def prompt_runtime_settings
          prompt_setting("DATABASE_URL", "DATABASE_URL:", default: @env_updates["DATABASE_URL"])
          prompt_setting("OLLAMA_BASE_URL", "OLLAMA_BASE_URL:",
            default: @env_updates["OLLAMA_BASE_URL"] || Boot::DEFAULT_OLLAMA_BASE_URL)
          prompt_setting("SPACY_MODEL", "SPACY_MODEL:",
            default: @env_updates["SPACY_MODEL"] || Boot::DEFAULT_SPACY_MODEL)
        end

        private def prompt_setting(key, label, default:)
          options = default ? { default: } : {}
          value = @prompt.ask(label, **options)
          @env_updates[key] = value.strip unless value.nil? || value.strip.empty?
        end

        private def prompt_distinct_api_keys
          ModelCatalog.key_env_map.values.compact.uniq.each { |key_env| prompt_secret(key_env) }
        end

        private def prompt_secret(key_env)
          status = present_env?(key_env) ? "leave blank to keep current" : "optional/blank to skip"
          value = @prompt.mask("#{key_env} (#{status}):")
          @env_updates[key_env] = value.strip unless value.nil? || value.strip.empty?
        end

        private def edit_task_params(task, existing_params)
          mode = @prompt.select("Params for #{task}:", PARAM_MODE_CHOICES, default: 1)
          return existing_params if mode == :keep
          return {} if mode == :clear

          current = existing_params.is_a?(Hash) ? existing_params : {}
          ModelsFile::PARAM_KEYS.each_with_object({}) do |key, params|
            default = current[key]&.to_s
            options = default ? { default: } : {}
            raw = @prompt.ask("#{key} (blank to omit):", **options)
            next if raw.nil? || raw.strip.empty?

            params[key] = parse_param_value(key, raw.strip)
          end
        end

        private def parse_param_value(key, raw)
          case key
          when "temperature"
            raw.casecmp?("none") ? "none" : parse_numeric_or_raw(raw, :to_f) { Float(raw) }
          when "max_tokens", "seed"
            parse_numeric_or_raw(raw, :to_i) { Integer(raw, 10) }
          else
            raw
          end
        end

        private def parse_numeric_or_raw(raw, _hint)
          yield
        rescue ArgumentError
          raw
        end

        private def validate_current_tasks
          @models_file.validate(@tasks)
          write_line(@presenter.ok("Task model configuration is valid."))
        rescue Boot::Error => e
          write_line(@presenter.error("Validation failed: #{e.message}"))
        end

        private def validate_before_save
          @models_file.validate(@tasks)
          true
        rescue Boot::Error => e
          write_line(@presenter.error("Cannot save invalid configuration: #{e.message}"))
          false
        end

        private def maybe_probe_ollama
          base_url = @env_updates["OLLAMA_BASE_URL"] || Boot::DEFAULT_OLLAMA_BASE_URL
          return unless @prompt.yes?("Probe Ollama server at #{base_url}?", default: uses_ollama?)

          result = @probe.probe(base_url)
          if result.ok?
            write_line(@presenter.ok("Ollama reachable at #{result.url} (#{result.models.size} model(s))."))
          else
            write_line(@presenter.warn("Ollama probe failed: #{result.error}"))
          end
        end

        private def remove_legacy?
          legacy = @env_file.legacy_lines
          return false if legacy.empty?

          keys = @env_file.legacy_keys.join(", ")
          write_line(@presenter.warn("Found #{legacy.size} legacy SFL_TASK_* line(s) in .env: #{keys}"))
          @prompt.yes?("Strip legacy SFL_TASK_* lines from .env?", default: false)
        end

        private def discover_themes
          return [] unless @themes_dir

          SwayTheme.new(themes_dir: @themes_dir).available_themes
        end

        private def missing_themes_message
          return "No themes directory configured; keeping current style." unless @themes_dir

          "No Sway themes found in #{@themes_dir}; keeping current style."
        end

        # Altitude 4: initialization and leaf helpers.

        private def resolve_models_config_override
          raw = @env_updates["SFL_MODELS_CONFIG"]
          return nil if raw.nil? || raw.strip.empty?

          trimmed = raw.strip
          File.absolute_path?(trimmed) ? trimmed : File.expand_path(trimmed, @app_root)
        end

        private def build_models_file
          path = @models_config_override || File.join(@app_root, "config", "models.yml")
          ModelsFile.new(path:)
        end

        private def warn_models_config_override
          raw = @env_updates["SFL_MODELS_CONFIG"]
          write_line(@presenter.warn("SFL_MODELS_CONFIG is set to #{raw}; target YAML is #{@models_file.path}"))
        end

        private def load_initial_tasks
          loaded = @models_file.load
          normalize_loaded_tasks(loaded)
        rescue Boot::Error => e
          write_line(@presenter.warn("Could not load #{@models_file.path}: #{e.message}"))
          {}
        end

        private def normalize_loaded_tasks(loaded)
          loaded.each_with_object({}) do |(task, entry), acc|
            next unless entry.is_a?(Hash)

            normalized = {}
            normalized["provider"] = entry["provider"].to_s if entry["provider"]
            normalized["model"] = entry["model"].to_s if entry["model"]
            normalized["params"] = entry["params"].transform_keys(&:to_s) if entry["params"].is_a?(Hash) && !entry["params"].empty?
            acc[task.to_s] = normalized
          end
        end

        private def handle_non_tty
          write_line("Setup wizard requires an interactive terminal (TTY) when no prompt is provided.")
          EXIT_NON_TTY
        end

        private def current_provider(task, fallback)
          raw = @tasks.dig(task.to_s, "provider")
          (raw && !raw.empty?) ? raw.to_sym : fallback
        end

        private def current_model(task) = @tasks.dig(task.to_s, "model")

        private def default_provider_for(task)
          EMBEDDING_TASKS.include?(task.to_sym) ? Boot::DEFAULT_EMBEDDING_PROVIDER : Boot::DEFAULT_PROVIDER
        end

        private def uses_ollama?
          @tasks.values.any? { |entry| entry.is_a?(Hash) && entry["provider"].to_s == "ollama" }
        end

        private def present_env?(key)
          value = @env_updates[key]
          !value.nil? && !value.to_s.strip.empty?
        end

        private def tty?(stream) = stream.respond_to?(:tty?) && stream.tty?

        private def write_line(text)
          @output.puts(text)
        end
      end
    end
  end
end
