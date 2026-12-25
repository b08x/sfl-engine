# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::Synthesizers::ContextSynthesizer do
  subject(:synthesizer) { described_class.new(client:, instrumenter:) }

  let(:client) { instance_double(SFL::LLM::StructuredClient) }
  let(:instrumenter) { instance_spy(SFL::Core::Ports::Instrumenter) }
  let(:payload) { { answer: "Grounded answer.", cited_clause_numbers: [1], confidence: 0.88 } }

  before { allow(instrumenter).to receive(:instrument).and_yield }

  it "delegates to StructuredClient with SynthesisContract and emits context_synthesis.synthesize span" do
    allow(client).to receive(:call).and_return(payload)

    result = synthesizer.call(query: "Why?", evidence: "[1] Because.")

    expect(result).to eq(payload)
    expect(instrumenter).to have_received(:instrument).with("context_synthesis.synthesize", query: "Why?")
    expect(client).to have_received(:call).with(
      contract: SFL::LLM::Contracts::SynthesisContract,
      instructions: described_class::INSTRUCTIONS,
      prompt: JSON.generate(query: "Why?", evidence: "[1] Because.")
    )
  end
end
