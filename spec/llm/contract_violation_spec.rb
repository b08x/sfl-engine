# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::ContractViolation do
  it "inherits from SFL::LLM::Error" do
    expect(described_class.ancestors).to include(SFL::LLM::Error)
  end

  it "stores normalized structured errors and raw_content" do
    entry = {
      data_pointer: "/annotations/3/theme_type",
      schema_pointer: "/properties/annotations/items/properties/theme_type/enum",
      type: "enum",
      detail: "experiential is not one of the allowed values",
    }
    error = described_class.new(errors: [entry], raw_content: '{"annotations":[]}')

    expect(error.raw_content).to eq('{"annotations":[]}')
    expect(error.errors).to eq([entry])
    expect(error.errors).to be_frozen
    expect(error.errors.first).to be_frozen
  end

  it "formats failing JSON pointers cleanly in the message" do
    error = described_class.new(
      errors: [
        {
          data_pointer: "/annotations/3/theme_type",
          schema_pointer: "/properties/theme_type/enum",
          type: "enum",
          detail: "unexpected value",
        },
        {
          data_pointer: "/annotations/1/mood",
          schema_pointer: "/properties/mood/required",
          type: "required",
          detail: "missing property",
        },
      ],
      raw_content: "{}"
    )

    expect(error.message).to include("/annotations/3/theme_type (enum): unexpected value")
    expect(error.message).to include("/annotations/1/mood (required): missing property")
  end

  it "formats empty/malformed JSON parse failures with root JSON pointer" do
    error = described_class.new(
      errors: [
        {
          data_pointer: "",
          schema_pointer: "",
          type: "json_parse",
          detail: "unexpected token",
        },
      ],
      raw_content: "not json"
    )

    expect(error.message).to eq("LLM response violated contract: / (json_parse): unexpected token")
  end

  it "accepts string-keyed error hashes and normalizes them to symbol keys" do
    error = described_class.new(
      errors: [
        {
          "data_pointer" => "/annotations/0/index",
          "schema_pointer" => "/properties/index/type",
          "type" => "integer",
          "detail" => "expected integer",
        },
      ]
    )

    expect(error.errors.first).to eq(
      data_pointer: "/annotations/0/index",
      schema_pointer: "/properties/index/type",
      type: "integer",
      detail: "expected integer"
    )
    expect(error.raw_content).to be_nil
  end

  it "handles an empty error list with a readable fallback message" do
    error = described_class.new(errors: [], raw_content: "")

    expect(error.errors).to eq([])
    expect(error.message).to eq("LLM response violated contract (no details provided)")
  end
end
