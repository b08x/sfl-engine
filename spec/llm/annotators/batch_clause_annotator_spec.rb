# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::Annotators::BatchClauseAnnotator do
  subject(:annotator) { described_class.new(client:) }

  let(:client) { instance_double(SFL::LLM::StructuredClient) }
  let(:contexts) do
    [
      { text: "It works.", root_verb: "works" },
      { text: "We ship it.", root_verb: "ship" },
    ]
  end

  it "separates read-only context_clauses from indexed target_clauses in the prompt" do
    prior = [{ text: "Earlier turn.", root_verb: "say" }]
    allow(client).to receive(:call).and_return(
      annotations: [{ index: 0, mood: "declarative" }, { index: 1, mood: "declarative" }]
    )

    result = annotator.call(contexts, context_clauses: prior)

    expect(result.map { |entry| entry[:index] }).to eq([0, 1])
    expect(client).to have_received(:call) do |args|
      parsed = JSON.parse(args[:prompt])
      expect(args[:contract]).to eq(SFL::LLM::Contracts::BatchClauseAnnotationContract)
      expect(parsed["context_clauses"]).to eq([{ "text" => "Earlier turn.", "root_verb" => "say" }])
      expect(parsed["target_clauses"]).to eq([
        { "index" => 0, "text" => "It works.", "root_verb" => "works" },
        { "index" => 1, "text" => "We ship it.", "root_verb" => "ship" },
      ])
    end
  end

  it "omits context_clauses when none are given" do
    allow(client).to receive(:call).and_return(annotations: [{ index: 0, mood: "declarative" }])

    annotator.call([contexts.first])

    expect(client).to have_received(:call) do |args|
      expect(JSON.parse(args[:prompt]).keys).to eq(["target_clauses"])
    end
  end

  it "rejects out-of-bounds indices as ContractViolation" do
    allow(client).to receive(:call).and_return(
      annotations: [{ index: 0, mood: "declarative" }, { index: 5, mood: "declarative" }]
    )

    expect { annotator.call(contexts) }.to raise_error(SFL::LLM::ContractViolation) do |err|
      expect(err.errors.first[:type]).to eq("out_of_bounds")
      expect(err.errors.first[:data_pointer]).to eq("/annotations/1/index")
    end
  end

  it "rejects duplicate indices as ContractViolation" do
    allow(client).to receive(:call).and_return(
      annotations: [{ index: 0, mood: "declarative" }, { index: 0, mood: "interrogative" }]
    )

    expect { annotator.call(contexts) }.to raise_error(SFL::LLM::ContractViolation) do |err|
      expect(err.errors.first[:type]).to eq("duplicate_index")
      expect(err.errors.first[:data_pointer]).to eq("/annotations/1/index")
    end
  end
end
