# frozen_string_literal: true

require "spec_helper"
require "json_schemer"

RSpec.describe SFL::LLM::Contracts::ClassificationContract do
  let(:schema_hash) { described_class.new.to_json_schema }
  let(:schemer) { JSONSchemer.schema(schema_hash) }
  let(:valid_payload) do
    {
      "format" => "chatgpt_export",
      "mode" => "conversation",
      "confidence" => 0.9,
      "reasoning" => "JSON array of user/assistant message objects.",
    }
  end

  it "produces a valid Draft 2020-12 schema with additionalProperties: false" do
    expect(described_class.valid?).to be(true)
    expect(schema_hash["additionalProperties"]).to be(false)
    expect(schema_hash.dig("properties", "mode", "anyOf", 0, "enum")).to eq(described_class::MODES)
  end

  it "accepts valid modes and null mode" do
    expect(schemer.validate(valid_payload).to_a).to eq([])
    expect(schemer.validate(valid_payload.merge("mode" => nil)).to_a).to eq([])
  end

  it "rejects unknown mode, out-of-range confidence, and extra properties" do
    bad = valid_payload.merge("mode" => "blog", "confidence" => 1.5, "extra" => true)
    pointers = schemer.validate(bad).map { |err| err["data_pointer"] }

    expect(pointers).to include("/mode", "/confidence", "/extra")
  end
end
