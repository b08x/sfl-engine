# frozen_string_literal: true

require "spec_helper"
require "json_schemer"

RSpec.describe SFL::LLM::Contracts::BatchClauseAnnotationContract do
  let(:schema_hash) { described_class.new.to_json_schema }
  let(:schemer) { JSONSchemer.schema(schema_hash) }
  let(:valid_item) do
    {
      "index" => 0,
      "mood" => "declarative",
      "modality_weight" => 0.7,
      "tenor" => 0.5,
      "speaker_attitude" => "neutral",
      "topical_theme" => "It",
      "textual_theme" => nil,
      "interpersonal_theme" => nil,
      "rheme" => "works.",
      "theme_type" => "unmarked",
      "reasoning" => "Simple declarative.",
      "premises" => [{ "type" => "POS", "source" => "It", "value" => "PRP", "weight" => nil }],
      "inference_rule" => "mood_declarative",
      "confidence" => 0.9,
    }
  end

  it "produces a strict batch schema referencing target_clauses and read-only context_clauses" do
    expect(described_class.valid?).to be(true)
    expect(schema_hash["additionalProperties"]).to be(false)
    expect(schema_hash["description"]).to include("target_clauses")
    expect(schema_hash["description"]).to include("context_clauses")
    expect(schema_hash.dig("properties", "annotations", "items", "additionalProperties")).to be(false)
  end

  it "accepts a valid batch payload" do
    expect(schemer.validate({ "annotations" => [valid_item] }).to_a).to eq([])
  end

  it "rejects non-canonical theme_type and _type wrapper inside nested annotations" do
    bad = valid_item.merge(
      "theme_type" => "experiential",
      "premises" => [{ "_type" => "Premise", "type" => "POS", "source" => "x" }]
    )
    errors = schemer.validate({ "annotations" => [bad] }).to_a

    expect(errors.map { |err| err["data_pointer"] }).to include("/annotations/0/theme_type", "/annotations/0/premises/0/_type")
    expect(errors.map { |err| err["type"] }).to include("schema", "required")
  end

  it "rejects negative index values and unexpected top-level keys" do
    bad = valid_item.merge("index" => -1)
    errors = schemer.validate({ "annotations" => [bad], "extra" => true }).to_a

    expect(errors.map { |err| err["data_pointer"] }).to include("/annotations/0/index", "/extra")
    expect(errors.map { |err| err["type"] }).to include("schema")
  end
end
