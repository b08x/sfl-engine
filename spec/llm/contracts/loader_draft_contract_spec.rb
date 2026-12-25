# frozen_string_literal: true

require "spec_helper"
require "json_schemer"

RSpec.describe SFL::LLM::Contracts::LoaderDraftContract do
  let(:schema_hash) { described_class.new.to_json_schema }
  let(:schemer) { JSONSchemer.schema(schema_hash) }
  let(:valid_payload) do
    {
      "class_name" => "GenericJsonlChatSource",
      "ruby_source" => "class GenericJsonlChatSource; end",
      "field_mapping_explanation" => "Maps user -> speaker, body -> text.",
      "confidence" => 0.85,
    }
  end

  it "produces a valid Draft 2020-12 schema with additionalProperties: false" do
    expect(described_class.valid?).to be(true)
    expect(schema_hash["additionalProperties"]).to be(false)
  end

  it "accepts a valid loader draft payload" do
    expect(schemer.validate(valid_payload).to_a).to eq([])
  end

  it "rejects out-of-range confidence, missing fields, and extra properties" do
    bad = { "class_name" => "Foo", "confidence" => 2.0, "extra" => true }
    errors = schemer.validate(bad).to_a

    expect(errors.map { |err| err["data_pointer"] }).to include("/confidence", "/extra")
    expect(errors.map { |err| err["type"] }).to include("required")
  end
end
