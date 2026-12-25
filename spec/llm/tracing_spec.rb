# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::Tracing do
  describe ".configure" do
    let(:exporter_instance) { OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new }
    let(:exporter_class) { class_double(OpenTelemetry::Exporter::OTLP::Exporter, new: exporter_instance) }
    let(:sdk_config) do
      Struct.new(:service_name, :processors) do
        def add_span_processor(processor) = processors << processor
      end.new(nil, [])
    end
    let(:sdk) do
      Class.new do
        def initialize(config) = @config = config
        def configure = yield(@config)
      end.new(sdk_config)
    end

    it "configures OpenTelemetry OTLP/HTTP with strict Base64 Basic auth and returns OtelInstrumenter" do
      instrumenter = described_class.configure(
        host: "http://langfuse.test:3000/",
        public_key: "pk-test",
        secret_key: "sk-test",
        sdk:,
        exporter_class:
      )

      expected_token = Base64.strict_encode64("pk-test:sk-test")
      expect(exporter_class).to have_received(:new).with(
        endpoint: "http://langfuse.test:3000/api/public/otel/v1/traces",
        headers: { "Authorization" => "Basic #{expected_token}" }
      )
      expect(sdk_config.service_name).to eq("sfl-engine")
      expect(sdk_config.processors.size).to eq(1)
      expect(instrumenter).to be_a(SFL::LLM::OtelInstrumenter)
      expect(expected_token).not_to include("\n")
    end

    it "passes session_id through to the returned OtelInstrumenter" do
      allow(SFL::LLM::OtelInstrumenter).to receive(:new).and_call_original

      described_class.configure(
        host: "http://langfuse.test:3000",
        public_key: "pk-test",
        secret_key: "sk-test",
        session_id: "run-456",
        sdk:,
        exporter_class:
      )

      expect(SFL::LLM::OtelInstrumenter).to have_received(:new).with(session_id: "run-456")
    end

    it "does not read or mutate ENV" do
      before = ENV.to_h
      described_class.configure(host: "http://h", public_key: "p", secret_key: "s", sdk:, exporter_class:)

      expect(ENV.to_h).to eq(before)
    end
  end

  describe ".flush and .shutdown" do
    before { described_class.instance_variable_set(:@shutdown_called, false) }

    it "delegates to OpenTelemetry.tracer_provider with timeout" do
      provider = instance_double(OpenTelemetry::SDK::Trace::TracerProvider, force_flush: 0, shutdown: 0)
      allow(OpenTelemetry).to receive(:tracer_provider).and_return(provider)

      described_class.flush(timeout: 3)
      described_class.shutdown(timeout: 4)

      expect(provider).to have_received(:force_flush).with(timeout: 3)
      expect(provider).to have_received(:shutdown).with(timeout: 4)
    end
  end
end
