# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::Classifier do
  subject(:classifier) { described_class.new(client:, instrumenter:) }

  let(:client) { instance_double(SFL::LLM::StructuredClient) }
  let(:instrumenter) { SFL::Core::Ports::TimingInstrumenter.new }

  describe "#classify" do
    it "returns a ClassificationResult built from StructuredClient and emits llm.classify span" do
      allow(client).to receive(:call).and_return(
        format: "generic_jsonl_chat",
        mode: nil,
        confidence: 0.2,
        reasoning: "JSONL rows resembling a chat log, but no loader recognizes this shape"
      )

      result = classifier.classify("path: weird_chat.jsonl\n...", "weird_chat.jsonl")

      expect(client).to have_received(:call).with(
        contract: SFL::LLM::Contracts::ClassificationContract,
        instructions: described_class::INSTRUCTIONS,
        prompt: JSON.generate(path: "weird_chat.jsonl", sample: "path: weird_chat.jsonl\n...")
      )
      expect(result).to be_a(SFL::Core::Types::ClassificationResult)
      expect(result).to have_attributes(format: "generic_jsonl_chat", mode: nil, confidence: 0.2)
    end

    it "returns a low-confidence unknown result when StructuredClient raises" do
      allow(client).to receive(:call).and_raise(SFL::LLM::Error, "rate limited")

      result = classifier.classify("some sample", "some/path.txt")

      expect(result).to have_attributes(format: "unknown", mode: nil, confidence: 0.0)
      expect(result.reasoning).to include("rate limited")
    end

    it "returns a low-confidence unknown result when ClassificationResult rejects the payload" do
      allow(client).to receive(:call).and_return(
        format: "markdown", mode: "documentation", confidence: 1.5, reasoning: "r"
      )

      result = classifier.classify("some sample", "some/path.txt")

      expect(result).to have_attributes(format: "unknown", confidence: 0.0)
      expect(result.reasoning).to include("confidence")
    end
  end
end
