# frozen_string_literal: true

require "spec_helper"
require "ruby_llm"
require "stringio"
require "tempfile"

RSpec.describe SFL::Boot do
  let(:base_tasks) do
    {
      "pass_two_annotation" => { "provider" => "openrouter", "model" => "openrouter/gemini-pro" },
      "pass_two_grouped_annotation" => { "provider" => "openrouter", "model" => "openrouter/gemini-pro" },
      "embedding" => { "provider" => "ollama", "model" => "embeddinggemma:latest" },
    }
  end
  let(:default_models_yaml) { YAML.dump("tasks" => base_tasks) }
  let(:base_env) do
    {
      "DATABASE_URL" => "postgresql:///irrelevant-for-these-examples",
      "OPENROUTER_API_KEY" => "or-key",
      "EMBEDDING_MODEL" => "embeddinggemma:latest",
    }
  end

  def models_yaml_with(overrides) = YAML.dump("tasks" => base_tasks.merge(overrides))

  def with_models_yaml(content)
    Tempfile.create(["models", ".yml"]) do |file|
      file.write(content)
      file.flush
      yield file.path
    end
  end

  def boot(env:, models_yaml: default_models_yaml, **overrides)
    if models_yaml && !env.key?("SFL_MODELS_CONFIG")
      with_models_yaml(models_yaml) do |path|
        return described_class.call(
          env: env.merge("SFL_MODELS_CONFIG" => path),
          load_dotenv: false,
          require_db: false,
          require_tracing: false,
          **overrides
        )
      end
    end

    described_class.call(
      env:, load_dotenv: false, require_db: false, require_tracing: false,
      **overrides
    )
  end

  describe "ENV loading" do
    it "loads .env via Dotenv when load_dotenv: true" do
      allow(Dotenv).to receive(:load)

      described_class.call(env: base_env, load_dotenv: true, require_db: false, require_tracing: false)

      expect(Dotenv).to have_received(:load)
    end

    it "does not touch Dotenv when load_dotenv: false" do
      allow(Dotenv).to receive(:load)

      boot(env: base_env)

      expect(Dotenv).not_to have_received(:load)
    end
  end

  describe "models YAML configuration (SFL_MODELS_CONFIG and default config/models.yml)" do
    it "loads the default config/models.yml when SFL_MODELS_CONFIG is unset" do
      result = described_class.call(env: base_env, load_dotenv: false, require_db: false, require_tracing: false)

      expect(result.llm_config.for(:pass_two_annotation).source).to eq(:config)
      expect(result.llm_config.for(:embedding).provider).to eq(:ollama)
    end

    it "loads an explicit YAML config via SFL_MODELS_CONFIG" do
      yaml = models_yaml_with(
        "pass_two_annotation" => {
          "provider" => "openrouter",
          "model" => "custom/model",
          "params" => { "temperature" => 0.3, "seed" => 42, "max_tokens" => 2048, "reasoning_effort" => "low" },
        },
        "embedding" => { "provider" => "ollama", "model" => "nomic-embed-text" }
      )
      result = boot(env: base_env, models_yaml: yaml)

      expect(result.llm_config.for(:pass_two_annotation)).to have_attributes(
        provider: :openrouter, model: "custom/model", source: :config, env_var: nil,
        params: { temperature: 0.3, seed: 42, max_tokens: 2048, reasoning_effort: "low" }
      )
      expect(result.llm_config.for(:embedding)).to have_attributes(
        provider: :ollama, model: "nomic-embed-text", source: :config
      )
    end

    it "raises Boot::Error when explicit SFL_MODELS_CONFIG does not exist" do
      env = base_env.merge("SFL_MODELS_CONFIG" => "/nonexistent/path/models.yml")

      expect { boot(env:, models_yaml: nil) }
        .to raise_error(SFL::Boot::Error, /models config file not found/)
    end

    it "raises Boot::Error on malformed YAML" do
      expect { boot(env: base_env, models_yaml: "tasks:\n  pass_two_annotation: [unclosed") }
        .to raise_error(SFL::Boot::Error, /cannot load models config/)
    end

    it "raises Boot::Error when the YAML root is not a Hash" do
      expect { boot(env: base_env, models_yaml: "- not\n- a\n- hash\n") }
        .to raise_error(SFL::Boot::Error, /must be a YAML mapping at the root/)
    end

    it "treats an absent default config/models.yml as empty config" do
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with(SFL::Boot::DEFAULT_MODELS_CONFIG_PATH).and_return(false)

      expect(described_class.load_models_config({})).to eq({})
    end
  end

  describe "per-task LLM config (require_llm: true, the default)" do
    it "defaults context_synthesis to whatever pass_two_annotation resolved to" do
      yaml = models_yaml_with("pass_two_annotation" => { "provider" => "openrouter", "model" => "some-model" })

      result = boot(env: base_env, models_yaml: yaml)

      expect(result.llm_config.for(:context_synthesis).model).to eq("some-model")
      expect(result.llm_config.for(:context_synthesis).provider).to eq(:openrouter)
      expect(result.llm_config.for(:context_synthesis).source).to eq(:default)
    end

    it "gives narrative_generation its own task, defaulting to context_synthesis when unconfigured" do
      yaml = models_yaml_with("context_synthesis" => { "provider" => "openrouter", "model" => "synth-model" })

      result = boot(env: base_env, models_yaml: yaml)

      expect(result.llm_config.for(:narrative_generation).model).to eq("synth-model")
    end

    it "selects the narrative variant from SFL_NARRATIVE_VARIANT, defaulting to v1 (fact 9)" do
      expect(boot(env: base_env).narrative_variant).to eq(:v1)
      expect(boot(env: base_env.merge("SFL_NARRATIVE_VARIANT" => "v2")).narrative_variant).to eq(:v2)
      expect(boot(env: base_env.merge("SFL_NARRATIVE_VARIANT" => "V0")).narrative_variant).to eq(:v0)
    end

    it "fails at startup on an unknown SFL_NARRATIVE_VARIANT" do
      expect { boot(env: base_env.merge("SFL_NARRATIVE_VARIANT" => "v7")) }
        .to raise_error(SFL::Boot::Error, /SFL_NARRATIVE_VARIANT must be one of v0, v1, v2/)
    end

    it "stores nil instrumenter when require_tracing is false" do
      expect(boot(env: base_env).instrumenter).to be_nil
    end

    it "lets narrative_generation override the narrator without touching context_synthesis" do
      yaml = models_yaml_with(
        "context_synthesis" => { "provider" => "openrouter", "model" => "synth-model" },
        "narrative_generation" => { "provider" => "openrouter", "model" => "narrator-model" }
      )

      result = boot(env: base_env, models_yaml: yaml)

      expect(result.llm_config.for(:narrative_generation).model).to eq("narrator-model")
      expect(result.llm_config.for(:context_synthesis).model).to eq("synth-model")
    end

    it "builds a real Embedder wired to OLLAMA_BASE_URL/the resolved embedding model" do
      env = base_env.merge("OLLAMA_BASE_URL" => "http://tinybot:11434")

      result = boot(env:)

      expect(result.embedder).to be_a(SFL::LLM::Embedder)
    end

    it "raises Boot::Error when MISTRAL_API_KEY is missing for a mistral-provider task" do
      yaml = models_yaml_with("pass_two_annotation" => { "provider" => "mistral", "model" => "mistral-small-latest" })

      expect { boot(env: base_env, models_yaml: yaml) }.to raise_error(SFL::Boot::Error, /MISTRAL_API_KEY/)
    end

    it "does not require an API key for :ollama as a primary task provider, not just embedding" do
      yaml = models_yaml_with("pass_two_annotation" => { "provider" => "ollama", "model" => "llama3" })

      expect { boot(env: base_env, models_yaml: yaml) }.not_to raise_error
    end

    it "raises Boot::Error when a required provider API key is missing" do
      yaml = models_yaml_with("context_synthesis" => { "provider" => "openai", "model" => "gpt-x" })

      expect { boot(env: base_env, models_yaml: yaml) }.to raise_error(SFL::Boot::Error, /OPENAI_API_KEY/)
    end

    it "does not require an API key for the ollama-provider embedding task" do
      expect { boot(env: base_env) }.not_to raise_error
    end

    it "returns nil llm_config/embedder/classifier when require_llm: false and skips build_llm_collaborators" do
      allow(described_class).to receive(:build_llm_collaborators)

      result = boot(env: base_env, require_llm: false)

      expect(described_class).not_to have_received(:build_llm_collaborators)
      expect(result.llm_config).to be_nil
      expect(result.embedder).to be_nil
      expect(result.classifier).to be_nil
    end
  end

  describe "tracing" do
    let(:tracing_env) do
      base_env.merge(
        "LANGFUSE_PUBLIC_KEY" => "pk", "LANGFUSE_SECRET_KEY" => "sk", "LANGFUSE_HOST" => "http://example.invalid"
      )
    end

    it "does not call LangfuseReachability at all when no Langfuse keys are set" do
      allow(SFL::Boot::LangfuseReachability).to receive(:decide)

      boot(env: base_env, require_tracing: true)

      expect(SFL::Boot::LangfuseReachability).not_to have_received(:decide)
    end

    it "configures tracing when the endpoint is reachable" do
      allow(SFL::Boot::LangfuseReachability).to receive(:reachable?).and_return(true)
      allow(SFL::LLM::Tracing).to receive(:configure)

      boot(env: tracing_env, require_tracing: true)

      expect(SFL::LLM::Tracing).to have_received(:configure).with(
        host: "http://example.invalid",
        public_key: "pk",
        secret_key: "sk",
        session_id: described_class.run_id(env: tracing_env, load_dotenv: false)
      )
    end

    it "skips tracing (without raising) when unreachable and non-interactive" do
      allow(SFL::Boot::LangfuseReachability).to receive(:reachable?).and_return(false)
      allow(SFL::LLM::Tracing).to receive(:configure)

      expect { boot(env: tracing_env, require_tracing: true, tty: false) }.to output.to_stderr

      expect(SFL::LLM::Tracing).not_to have_received(:configure)
    end

    it "raises Boot::Error when unreachable, interactive, and the operator declines" do
      allow(SFL::Boot::LangfuseReachability).to receive(:reachable?).and_return(false)

      expect do
        expect do
          boot(env: tracing_env, require_tracing: true, tty: true, input: StringIO.new("n\n"))
        end.to raise_error(SFL::Boot::Error, /Cancelled/)
      end.to output.to_stderr
    end

    it "does not run the reachability check at all when require_tracing: false" do
      allow(SFL::Boot::LangfuseReachability).to receive(:decide)

      boot(env: tracing_env, require_tracing: false)

      expect(SFL::Boot::LangfuseReachability).not_to have_received(:decide)
    end
  end

  describe "api_debug_errors (issue #3)" do
    it "defaults to false when SFL_API_DEBUG_ERRORS is unset" do
      result = boot(env: base_env)

      expect(result.api_debug_errors).to be false
    end

    it "is true only when SFL_API_DEBUG_ERRORS is exactly \"true\"" do
      expect(boot(env: base_env.merge("SFL_API_DEBUG_ERRORS" => "true")).api_debug_errors).to be true
      expect(boot(env: base_env.merge("SFL_API_DEBUG_ERRORS" => "1")).api_debug_errors).to be false
    end
  end

  describe "api_cors_origins (issue #35)" do
    it "defaults to an empty array when SFL_API_CORS_ORIGINS is unset" do
      result = boot(env: base_env)

      expect(result.api_cors_origins).to eq([])
    end

    it "splits SFL_API_CORS_ORIGINS on commas and trims surrounding whitespace" do
      result = boot(env: base_env.merge(
        "SFL_API_CORS_ORIGINS" => "https://webui.example.com, https://admin.example.com "
      ))

      expect(result.api_cors_origins).to eq(%w[https://webui.example.com https://admin.example.com])
    end
  end

  describe "Pass 1 sidecar command resolution" do
    it "returns a nil pass1_command when .sfl-python/interpreter_path has not been provisioned" do
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with(SFL::Boot::INTERPRETER_PATH_FILE).and_return(false)

      result = boot(env: base_env)

      expect(result.pass1_command).to be_nil
      expect(result.pass1_env).to be_nil
      expect(result.spacy_model).to eq("en_core_web_sm")
    end

    it "builds [interpreter, sidecar_script, --model, model] when interpreter_path is provisioned" do
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with(SFL::Boot::INTERPRETER_PATH_FILE).and_return(true)
      allow(File).to receive(:read).with(SFL::Boot::INTERPRETER_PATH_FILE).and_return("/opt/py/bin/python3\n")

      result = boot(env: base_env.merge("SPACY_MODEL" => "en_core_web_lg"))

      expect(result.pass1_command).to eq(
        [
          "/opt/py/bin/python3",
          SFL::Core::PassOne::SpacySidecarParser::DEFAULT_SCRIPT_PATH,
          "--model",
          "en_core_web_lg",
]
      )
    end

    it "sets pass1_env to PYTHONPATH=PYTHON_TARGET_DIR when interpreter_path is provisioned (the vendored " \
      "install lives in an isolated --target dir, not the interpreter's own site-packages)" do
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with(SFL::Boot::INTERPRETER_PATH_FILE).and_return(true)
      allow(File).to receive(:read).with(SFL::Boot::INTERPRETER_PATH_FILE).and_return("/opt/py/bin/python3\n")

      result = boot(env: base_env)

      expect(result.pass1_env).to eq("PYTHONPATH" => SFL::Boot::PYTHON_TARGET_DIR)
    end
  end

  describe "ingest_classification and loader_drafting task configs" do
    it "defaults ingest_classification to the embedding task's default provider/model" do
      result = boot(env: base_env)

      task = result.llm_config.for(:ingest_classification)
      expect(task.provider).to eq(:ollama)
      expect(task.model).to eq("embeddinggemma:latest")
    end

    it "honors ingest_classification overrides in models YAML" do
      yaml = models_yaml_with("ingest_classification" => { "provider" => "openrouter", "model" => "custom-cheap-model" })

      result = boot(env: base_env, models_yaml: yaml)

      task = result.llm_config.for(:ingest_classification)
      expect(task.provider).to eq(:openrouter)
      expect(task.model).to eq("custom-cheap-model")
    end

    it "defaults loader_drafting to the same default provider/model as pass_two_annotation" do
      result = boot(env: base_env)

      pass_two = result.llm_config.for(:pass_two_annotation)
      loader_drafting = result.llm_config.for(:loader_drafting)
      expect(loader_drafting.provider).to eq(pass_two.provider)
      expect(loader_drafting.model).to eq(pass_two.model)
    end

    it "honors loader_drafting overrides in models YAML" do
      yaml = models_yaml_with("loader_drafting" => { "provider" => "anthropic", "model" => "custom-reasoning-model" })

      result = boot(env: base_env.merge("ANTHROPIC_API_KEY" => "anthropic-key"), models_yaml: yaml)

      task = result.llm_config.for(:loader_drafting)
      expect(task.provider).to eq(:anthropic)
      expect(task.model).to eq("custom-reasoning-model")
    end
  end

  describe "Result#classifier" do
    it "builds an LLM::Classifier wired to the ingest_classification task" do
      result = boot(env: base_env)

      expect(result.classifier).to be_a(SFL::LLM::Classifier)
    end
  end

  describe "database (require_db: true), against a real Postgres — see spec/support/store_test_db.rb" do
    it "returns a connected, extension-ready Sequel::Database" do
      env = base_env.merge("DATABASE_URL" => SFL::Store::StoreTestDb::TEST_DATABASE_URL)

      result = described_class.call(env:, load_dotenv: false, require_db: true, require_llm: false,
        require_tracing: false)

      begin
        expect(result.db).to be_a(Sequel::Database)
        expect(result.db.test_connection).to be true
      ensure
        result.db.disconnect
      end
    end

    it "raises Boot::Error when DATABASE_URL is unset" do
      env = base_env.except("DATABASE_URL")

      expect do
        described_class.call(env:, load_dotenv: false, require_db: true, require_llm: false, require_tracing: false)
      end.to raise_error(SFL::Boot::Error, /DATABASE_URL/)
    end

    it "resolves task models from YAML config without querying task_models even when require_db: true" do
      with_models_yaml(default_models_yaml) do |path|
        env = base_env.merge(
          "DATABASE_URL" => SFL::Store::StoreTestDb::TEST_DATABASE_URL,
          "SFL_MODELS_CONFIG" => path
        )

        result = described_class.call(env:, load_dotenv: false, require_db: true, require_tracing: false)

        begin
          expect(result.llm_config.for(:pass_two_annotation)).to have_attributes(model: "gemini-pro", source: :config)
          expect(result.llm_config.for(:loader_drafting).source).to eq(:default)
          expect(result.llm_config.tasks.values.map(&:source).uniq).to contain_exactly(:config, :default)
        ensure
          result.db.disconnect
        end
      end
    end

    it "resolves task models from config and defaults only when require_db: false" do
      result = boot(env: base_env)

      expect(result.llm_config.tasks.values.map(&:source).uniq).to contain_exactly(:config, :default)
      expect(result.model_resolver.resolve[:loader_drafting].source).to eq(:default)
    end

    it "checks the schema after connecting only when require_schema: true" do
      env = base_env.merge("DATABASE_URL" => SFL::Store::StoreTestDb::TEST_DATABASE_URL)
      allow(described_class).to receive(:ensure_schema_current!).and_raise(SFL::Boot::Error, "behind")

      expect do
        described_class.call(env:, load_dotenv: false, require_db: true, require_llm: false, require_tracing: false, require_schema: true)
      end.to raise_error(SFL::Boot::Error, "behind")
      described_class.call(env:, load_dotenv: false, require_db: true, require_llm: false, require_tracing: false).db.disconnect
      boot(env: base_env, require_schema: true)
      expect(described_class).to have_received(:ensure_schema_current!).once
    end

    it "returns a nil db when require_db: false" do
      result = boot(env: base_env)

      expect(result.db).to be_nil
    end
  end

  describe ".ensure_schema_current!, against a real Postgres" do
    let(:latest) { Dir[File.join(described_class::MIGRATIONS_DIR, "*.rb")].map { |path| File.basename(path).to_i }.max }

    it "passes on the migrated test database" do
      expect { described_class.ensure_schema_current!(SFL::Store::StoreTestDb.db) }.not_to raise_error
    end

    it "names the database, its version and the latest version when the schema is behind" do
      schema = "sfl_unmigrated_#{Process.pid}"
      SFL::Store::StoreTestDb.db.run("CREATE SCHEMA #{schema}")
      db = SFL::Store::Database.connect(SFL::Store::StoreTestDb::TEST_DATABASE_URL.then { |url| "#{url}?search_path=#{schema}" })
      message = "database #{db.opts[:database]} is at schema version 0, latest is #{latest}; run `bundle exec rake db:migrate`"

      expect { described_class.ensure_schema_current!(db) }.to raise_error(SFL::Boot::SchemaError, message)
    ensure
      db&.disconnect
      SFL::Store::StoreTestDb.db.run("DROP SCHEMA IF EXISTS #{schema} CASCADE")
    end

    it "wraps a database failure in Boot::SchemaError" do
      db = SFL::Store::StoreTestDb.db
      allow(Sequel::Migrator).to receive(:is_current?).and_raise(Sequel::DatabaseError, "gone")

      expect { described_class.ensure_schema_current!(db) }.to raise_error(SFL::Boot::SchemaError, /schema check failed for database .*: gone/)
    end
  end

  # Fact 72: the values other code used to read from ENV itself.
  describe "settings read for other code" do
    it "resolves the embedding store's model from EMBEDDING_MODEL, else the store default" do
      expect(boot(env: base_env.merge("EMBEDDING_MODEL" => "nomic")).embedding_model).to eq("nomic")
      expect(boot(env: base_env.except("EMBEDDING_MODEL"), require_llm: false).embedding_model)
        .to eq(SFL::Store::PgEmbeddingStore::DEFAULT_MODEL)
    end

    it "returns DATABASE_URL, raising when it is unset" do
      expect(described_class.database_url(env: { "DATABASE_URL" => "postgres:///x" }, load_dotenv: false)).to eq("postgres:///x")
      expect { described_class.database_url(env: {}, load_dotenv: false) }.to raise_error(SFL::Boot::Error, /DATABASE_URL/)
    end

    it "opts into docker auto-start only with SFL_AUTO_START_DOCKER=1" do
      expect(described_class.auto_start_docker?(env: { "SFL_AUTO_START_DOCKER" => "1" })).to be(true)
      expect(described_class.auto_start_docker?(env: {})).to be(false)
    end

    it "skips the rack boot's LLM wiring only with SFL_SKIP_LLM_BOOT=true" do
      expect(described_class.skip_llm_boot?(env: { "SFL_SKIP_LLM_BOOT" => "true" })).to be(true)
      expect(described_class.skip_llm_boot?(env: { "SFL_SKIP_LLM_BOOT" => "1" })).to be(false)
      expect(described_class.skip_llm_boot?(env: {})).to be(false)
    end

    it "enables the rack boot's tracing only with SFL_ENABLE_TRACING=true" do
      expect(described_class.tracing_enabled?(env: { "SFL_ENABLE_TRACING" => "true" })).to be(true)
      expect(described_class.tracing_enabled?(env: { "SFL_ENABLE_TRACING" => "1" })).to be(false)
      expect(described_class.tracing_enabled?(env: {})).to be(false)
    end

    it "binds the API to HOST and PORT, defaulting to 0.0.0.0:3001" do
      expect(described_class.api_bind(env: {})).to eq(host: "0.0.0.0", port: "3001")
      expect(described_class.api_bind(env: { "HOST" => "localhost", "PORT" => "9" })).to eq(host: "localhost", port: "9")
    end
  end

  describe ".web_settings (the Roda app's Config)" do
    def web(env) = described_class.web_settings(env:, load_dotenv: false)

    let(:production) { { "RACK_ENV" => "production", "SESSION_SECRET" => "s3cret", "DATABASE_URL" => "postgres:///prod" } }

    it "passes SESSION_SECRET, RACK_ENV and DATABASE_URL through in production" do
      expect(web(production)).to eq(secret: "s3cret", environment: "production", db: { url: "postgres:///prod" })
    end

    it "raises in production when SESSION_SECRET or DATABASE_URL is unset" do
      expect { web(production.except("SESSION_SECRET")) }.to raise_error(SFL::Boot::Error, /SESSION_SECRET/)
      expect { web(production.except("DATABASE_URL")) }.to raise_error(SFL::Boot::Error, /DATABASE_URL/)
    end

    it "defaults to development with a random per-process secret and a local database" do
      settings = web({})

      expect(settings[:environment]).to eq("development")
      expect(settings[:secret]).to match(/\A\h{128}\z/)
      expect(web({})[:secret]).to eq(settings[:secret])
      expect(settings[:db][:url]).to eq("postgres://user:password@localhost:5432/app_development")
    end

    it "uses DATABASE_URL outside production when it is set" do
      expect(web("RACK_ENV" => "test", "DATABASE_URL" => "postgres:///t")[:db][:url]).to eq("postgres:///t")
    end

    it "loads .env only outside production" do
      allow(Dotenv).to receive(:load)

      described_class.web_settings(env: production, load_dotenv: true)
      expect(Dotenv).not_to have_received(:load)

      described_class.web_settings(env: {}, load_dotenv: true)
      expect(Dotenv).to have_received(:load)
    end

    it "reads RACK_ENV without .env, defaulting to development" do
      expect(described_class.rack_environment(env: {})).to eq("development")
      expect(described_class.rack_environment(env: { "RACK_ENV" => "production" })).to eq("production")
    end
  end
end
