# frozen_string_literal: true

require "spec_helper"
require "json_schemer"

RSpec.describe SFL::LLM::Contracts::ClauseAnnotationContract do
  let(:schema_hash) { described_class.new.to_json_schema }
  let(:schemer) { JSONSchemer.schema(schema_hash) }
  let(:valid_payload) do
    {
      "mood" => "declarative",
      "modality_weight" => 0.8,
      "tenor" => 0.6,
      "speaker_attitude" => "assertive",
      "topical_theme" => "The system",
      "textual_theme" => nil,
      "interpersonal_theme" => nil,
      "rheme" => "validates schemas strictly.",
      "theme_type" => "unmarked",
      "reasoning" => "Finite subject precedes verb in declarative order.",
      "premises" => [
        {
          "type" => "POS",
          "source" => "The system",
          "value" => "DT NN",
          "weight" => 0.9,
        },
      ],
      "inference_rule" => "mood_declarative_subject_finite",
      "confidence" => 0.92,
    }
  end

  it "produces a valid Draft 2020-12 schema with canonical enums and additionalProperties: false" do
    expect(described_class.valid?).to be(true)
    expect(schema_hash["additionalProperties"]).to be(false)
    expect(schema_hash.dig("properties", "mood", "enum")).to eq(SFL::Core::ClassificationRegistry.canonical_values(:mood))
    expect(schema_hash.dig("properties", "theme_type", "anyOf", 0, "enum"))
      .to eq(SFL::Core::ClassificationRegistry.canonical_values(:theme_type))
    expect(schema_hash.dig("properties", "premises", "items", "additionalProperties")).to be(false)
  end

  it "accepts a valid clause annotation payload" do
    expect(schemer.validate(valid_payload).to_a).to eq([])
  end

  it "rejects non-canonical theme_type such as 'experiential'" do
    invalid = valid_payload.merge("theme_type" => "experiential")
    errors = schemer.validate(invalid).to_a

    expect(errors).not_to be_empty
    expect(errors.map { |err| err["data_pointer"] }).to include("/theme_type")
  end

  it "rejects echoed _type wrapper keys inside premises" do
    invalid = valid_payload.merge(
      "premises" => [{ "_type" => "Premise", "type" => "POS", "source" => "x" }]
    )
    errors = schemer.validate(invalid).to_a

    expect(errors.map { |err| err["data_pointer"] }).to include("/premises/0/_type")
    expect(errors.map { |err| err["type"] }).to include("schema", "required")
  end

  it "rejects out-of-range numeric bounds for modality_weight, tenor, and confidence" do
    invalid = valid_payload.merge("modality_weight" => 1.5, "tenor" => -0.1, "confidence" => 2.0)
    pointers = schemer.validate(invalid).map { |err| err["data_pointer"] }

    expect(pointers).to contain_exactly("/modality_weight", "/tenor", "/confidence")
  end

  it "rejects arrays where strict strings are required (no T.any(String, Array) looseness)" do
    invalid = valid_payload.merge("speaker_attitude" => ["assertive"])
    pointers = schemer.validate(invalid).map { |err| err["data_pointer"] }

    expect(pointers).to include("/speaker_attitude")
  end
end
