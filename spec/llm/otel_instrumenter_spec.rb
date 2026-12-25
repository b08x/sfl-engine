# frozen_string_literal: true

require "spec_helper"
require "opentelemetry/sdk"
require "ruby_llm"

RSpec.describe SFL::LLM::OtelInstrumenter do
  let(:exporter) { OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new }
  let(:provider) do
    OpenTelemetry::SDK::Trace::TracerProvider.new.tap do |tp|
      tp.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(exporter))
    end
  end
  let(:tracer) { provider.tracer("sfl-engine") }
  let(:instrumenter) { described_class.new(tracer:) }

  it "records spans with stringified attributes and preserves the block return value" do
    result = instrumenter.instrument("pass_two.batch", clause_count: 5, batch_id: :abc, tags: %i[a b]) { :done }

    expect(result).to eq(:done)
    span = exporter.finished_spans.first
    expect(span.name).to eq("pass_two.batch")
    expect(span.attributes).to eq("clause_count" => 5, "batch_id" => "abc", "tags" => %w[a b])
  end

  it "attaches langfuse.session.id when configured with session_id" do
    session_instrumenter = described_class.new(tracer:, session_id: "run-123")
    session_instrumenter.instrument("pass_two.batch", clause_count: 2) { :ok }

    span = exporter.finished_spans.first
    expect(span.attributes).to eq("clause_count" => 2, "langfuse.session.id" => "run-123")
  end

  it "records exceptions, sets error status, and re-raises unchanged" do
    expect do
      instrumenter.instrument("context_synthesis.synthesize", query: "q") { raise "boom" }
    end.to raise_error(RuntimeError, "boom")

    span = exporter.finished_spans.first
    expect(span.name).to eq("context_synthesis.synthesize")
    expect(span.status.code).to eq(OpenTelemetry::Trace::Status::ERROR)
    expect(span.status.description).to include("RuntimeError")
    expect(span.attributes).to include(
      "sfl.error.class" => "RuntimeError",
      "sfl.error.message" => "boom",
      "langfuse.observation.status_message" => "boom"
    )
    expect(span.events.map(&:name)).to eq(["exception"])
  end

  it "records Langfuse and GenAI generation attributes on the active span" do
    tokens = RubyLLM::Tokens.new(input: 120, output: 45)
    instrumenter.instrument("pass_two.provider_request", provider: "openrouter") do
      described_class.record_generation(
        provider: "openrouter", model: "dolphin-mistral", input: '{"prompt":"hi"}',
        output: '{"mood":"declarative"}', wire_mode: :prompt_embedded, tokens:, finish_reason: "stop"
      )
    end

    span = exporter.finished_spans.first
    expect(span.attributes).to include(
      "langfuse.observation.type" => "generation",
      "gen_ai.system" => "openrouter",
      "gen_ai.request.model" => "dolphin-mistral",
      "langfuse.observation.model.name" => "dolphin-mistral",
      "langfuse.observation.input" => '{"prompt":"hi"}',
      "langfuse.observation.output" => '{"mood":"declarative"}',
      "sfl.wire_mode" => "prompt_embedded",
      "gen_ai.usage.input_tokens" => 120,
      "gen_ai.usage.output_tokens" => 45,
      "gen_ai.response.finish_reasons" => ["stop"]
    )
  end
end
