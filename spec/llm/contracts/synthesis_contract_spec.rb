# frozen_string_literal: true

require "spec_helper"
require "json_schemer"

RSpec.describe SFL::LLM::Contracts::SynthesisContract do
  let(:schema_hash) { described_class.new.to_json_schema }
  let(:schemer) { JSONSchemer.schema(schema_hash) }
  let(:valid_payload) do
    {
      "answer" => "The system validates schemas strictly.",
      "cited_clause_numbers" => [1, 3],
      "confidence" => 0.85,
    }
  end

  it "produces a valid Draft 2020-12 schema with additionalProperties: false" do
    expect(described_class.valid?).to be(true)
    expect(schema_hash["additionalProperties"]).to be(false)
    expect(schema_hash.dig("properties", "cited_clause_numbers", "items", "type")).to eq("integer")
  end

  it "accepts a valid synthesis payload" do
    expect(schemer.validate(valid_payload).to_a).to eq([])
  end

  it "rejects non-integer citations, out-of-range confidence, and extra properties" do
    bad = valid_payload.merge("cited_clause_numbers" => ["1"], "confidence" => -0.1, "extra" => "x")
    pointers = schemer.validate(bad).map { |err| err["data_pointer"] }

    expect(pointers).to include("/cited_clause_numbers/0", "/confidence", "/extra")
  end
end
