# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::Annotators::ClauseAnnotator do
  subject(:annotator) { described_class.new(client:) }

  let(:client) { instance_double(SFL::LLM::StructuredClient) }
  let(:context) { { text: "It works.", root_verb: "works", process_type: "material" } }
  let(:response) { { mood: "declarative", confidence: 0.9 } }

  it "delegates to StructuredClient with ClauseAnnotationContract and JSON-encoded context" do
    allow(client).to receive(:call).and_return(response)

    expect(annotator.call(context)).to eq(response)
    expect(client).to have_received(:call).with(
      contract: SFL::LLM::Contracts::ClauseAnnotationContract,
      instructions: described_class::INSTRUCTIONS,
      prompt: JSON.generate(context)
    )
  end

  it "propagates ContractViolation unchanged" do
    violation = SFL::LLM::ContractViolation.new(
      errors: [{ data_pointer: "/mood", schema_pointer: "/properties/mood/enum", type: "enum", detail: "bad" }],
      raw_content: "{}"
    )
    allow(client).to receive(:call).and_raise(violation)

    expect { annotator.call(context) }.to raise_error(SFL::LLM::ContractViolation, %r{/mood})
  end
end
