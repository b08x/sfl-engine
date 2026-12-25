# frozen_string_literal: true

require "spec_helper"
require "json_schemer"

RSpec.describe SFL::LLM::Contracts::DynamicConversationContract do
  let(:schema_hash) { described_class.new.to_json_schema }
  let(:schemer) { JSONSchemer.schema(schema_hash) }
  let(:valid_turn) do
    {
      "name" => "Alice",
      "mes" => "Hello world",
      "send_date" => nil,
      "is_user" => true,
    }
  end

  it "produces a valid Draft 2020-12 schema with additionalProperties: false" do
    expect(described_class.valid?).to be(true)
    expect(schema_hash["additionalProperties"]).to be(false)
    expect(schema_hash.dig("properties", "turns", "items", "additionalProperties")).to be(false)
  end

  it "accepts valid turns including nullable fields" do
    expect(schemer.validate({ "turns" => [valid_turn] }).to_a).to eq([])
  end

  it "rejects extra properties on turns and non-boolean is_user" do
    bad = valid_turn.merge("is_user" => "yes", "extra" => true)
    pointers = schemer.validate({ "turns" => [bad] }).map { |err| err["data_pointer"] }

    expect(pointers).to include("/turns/0/is_user", "/turns/0/extra")
  end
end
