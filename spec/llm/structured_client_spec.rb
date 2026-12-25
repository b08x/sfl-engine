# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::StructuredClient do
  let(:contract) { SFL::LLM::Contracts::ClauseAnnotationContract }
  let(:valid_json) do
    JSON.generate(
      mood: "declarative",
      modality_weight: 0.8,
      tenor: 0.6,
      speaker_attitude: "neutral",
      topical_theme: "It",
      textual_theme: nil,
      interpersonal_theme: nil,
      rheme: "works.",
      theme_type: "unmarked",
      reasoning: "Simple declarative clause.",
      premises: [{ type: "POS", source: "It", value: "PRP", weight: 0.9 }],
      inference_rule: "mood_declarative",
      confidence: 0.9
    )
  end

  let(:config_spy) { Struct.new(:openai_api_key, :openai_api_base, :anthropic_api_key, :openrouter_api_key).new }
  let(:chat_spy) { instance_double(RubyLLM::Chat) }
  let(:context_spy) { instance_double(RubyLLM::Context, chat: chat_spy) }
  let(:context_factory) do
    lambda do |&block|
      block.call(config_spy)
      context_spy
    end
  end

  def stub_response(content:, finish_reason: "stop", filtered: false, raw_body: nil)
    raw = raw_body ? Struct.new(:body).new(raw_body) : nil
    Struct.new(:content, :finish_reason, :content_filtered?, :raw)
      .new(content, finish_reason, filtered, raw)
  end

  def stub_chat(response)
    allow(chat_spy).to receive_messages(
      with_instructions: chat_spy,
      with_schema: chat_spy,
      with_temperature: chat_spy,
      with_max_output_tokens: chat_spy,
      with_thinking: chat_spy,
      with_provider_options: chat_spy,
      ask: response
    )
  end

  def build_client(**overrides)
    described_class.new(
      provider: "openrouter",
      model: "cognitivecomputations/dolphin-mistral-24b-venice-edition",
      api_key: "secret",
      context_factory:,
      **overrides
    )
  end

  it "uses native schema wire mode when supported_parameters includes structured_outputs" do
    stub_chat(stub_response(content: valid_json))
    result = build_client(supported_parameters: %w[structured_outputs temperature])
      .call(contract:, instructions: "Annotate.", prompt: "It works.")

    expect(chat_spy).to have_received(:with_schema).with(contract.new.to_json_schema)
    expect(chat_spy).not_to have_received(:with_provider_options)
    expect(result[:mood]).to eq("declarative")
    expect(result[:premises].first[:type]).to eq("POS")
  end

  it "falls back to prompt-embedded JSON Schema when supported_parameters is nil or empty" do
    stub_chat(stub_response(content: valid_json))
    build_client(supported_parameters: nil).call(contract:, instructions: "Annotate.", prompt: "It works.")

    expect(chat_spy).not_to have_received(:with_schema)
    expect(chat_spy).to have_received(:with_instructions).with(a_string_including("JSON Schema"))
  end

  it "strips markdown fences and surrounding prose before JSON.parse" do
    wrapped = "Sure, here is the JSON:\n```json\n#{valid_json}\n```\nHope this helps!"
    stub_chat(stub_response(content: wrapped))

    result = build_client.call(contract:, instructions: "Annotate.", prompt: "It works.")

    expect(result[:topical_theme]).to eq("It")
  end

  it "rejects echoed _type wrappers and raises ContractViolation with JSON pointers" do
    bad = JSON.parse(valid_json)
    bad["premises"] = [{ "_type" => "Premise", "type" => "POS", "source" => "x" }]
    stub_chat(stub_response(content: JSON.generate(bad)))

    expect { build_client.call(contract:, instructions: "Annotate.", prompt: "It works.") }
      .to raise_error(SFL::LLM::ContractViolation) do |err|
        expect(err.errors.map { |entry| entry[:data_pointer] }).to include("/premises/0/_type")
        expect(err.message).to include("/premises/0/_type")
      end
  end

  it "raises ContractViolation on empty/malformed JSON" do
    stub_chat(stub_response(content: "not json at all"))

    expect { build_client.call(contract:, instructions: "Annotate.", prompt: "It works.") }
      .to raise_error(SFL::LLM::ContractViolation) do |err|
        expect(err.errors.first[:type]).to eq("json_parse")
        expect(err.raw_content).to eq("not json at all")
      end
  end

  it "applies temperature, max_tokens, and reasoning_effort on non-Anthropic providers" do
    stub_chat(stub_response(content: valid_json))
    build_client(params: { temperature: 0.2, max_tokens: 1500, reasoning_effort: "high" })
      .call(contract:, instructions: "Annotate.", prompt: "It works.")

    expect(chat_spy).to have_received(:with_temperature).with(0.2)
    expect(chat_spy).to have_received(:with_max_output_tokens).with(1500)
    expect(chat_spy).to have_received(:with_thinking).with(effort: "high")
    expect(chat_spy).not_to have_received(:with_provider_options)
  end

  it "honors omit_temperature and defaults Anthropic unset temperature to omitted" do
    stub_chat(stub_response(content: valid_json))
    build_client(provider: "anthropic", model: "claude-sonnet-4-6", params: {})
      .call(contract:, instructions: "Annotate.", prompt: "It works.")

    expect(chat_spy).not_to have_received(:with_temperature)
  end

  it "raises ConfigurationError on :seed and on Anthropic :reasoning_effort" do
    expect do
      build_client(params: { seed: 42 }).call(contract:, instructions: "Annotate.", prompt: "It works.")
    end.to raise_error(SFL::LLM::StructuredClient::ConfigurationError, /seed/)

    expect do
      build_client(provider: "anthropic", model: "claude-sonnet-4-6", params: { reasoning_effort: "low" })
        .call(contract:, instructions: "Annotate.", prompt: "It works.")
    end.to raise_error(SFL::LLM::StructuredClient::ConfigurationError, /reasoning_effort/)
  end

  it "raises ConfigurationError when a numeric temperature is set on a fixed-sampling Anthropic model" do
    expect do
      build_client(provider: "anthropic", model: "claude-opus-4-7", params: { temperature: 0.3 })
        .call(contract:, instructions: "Annotate.", prompt: "It works.")
    end.to raise_error(SFL::LLM::StructuredClient::ConfigurationError, /fixed sampling/)
  end

  it "raises UnusableResponseError on refusal or empty response" do
    stub_chat(stub_response(content: "", finish_reason: "stop"))
    expect { build_client.call(contract:, instructions: "Annotate.", prompt: "It works.") }
      .to raise_error(SFL::LLM::StructuredClient::UnusableResponseError, /no text/)

    stub_chat(stub_response(content: "sorry", finish_reason: "stop", filtered: true))
    expect { build_client.call(contract:, instructions: "Annotate.", prompt: "It works.") }
      .to raise_error(SFL::LLM::StructuredClient::UnusableResponseError, /refused/)
  end

  it "handles already-parsed Hash responses by stringifying keys for validation" do
    stub_chat(stub_response(content: JSON.parse(valid_json)))

    result = build_client.call(contract:, instructions: "Annotate.", prompt: "It works.")

    expect(result[:confidence]).to eq(0.9)
  end
end
