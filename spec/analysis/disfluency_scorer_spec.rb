# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Analysis::DisfluencyScorer do
  it "counts zero markers for empty or fluent text and stays normal confidence" do
    expect(described_class.call("")).to eq(
      filled_pauses: 0, cutoffs: 0, words: 0, rate: 0.0, flag: "normal", metrics_confidence: "normal"
    )

    result = described_class.call("This is a clear and deliberate statement about the architecture.")
    expect(result[:filled_pauses]).to eq(0)
    expect(result[:cutoffs]).to eq(0)
    expect(result[:flag]).to eq("normal")
    expect(result[:metrics_confidence]).to eq("normal")
  end

  it "flags high disfluency and low metrics_confidence without inferring dictation" do
    text = "Now, go back and re- uh, uh, parse this thread, uh, because the, uh, model."
    result = described_class.call(text)

    expect(result[:filled_pauses]).to eq(4)
    expect(result[:cutoffs]).to eq(1)
    expect(result[:rate]).to be >= described_class::HIGH_RATE_THRESHOLD
    expect(result[:flag]).to eq("high")
    expect(result[:metrics_confidence]).to eq("low")
  end

  it "does not flag a single isolated filler word" do
    result = described_class.call("Uh, yes.")
    expect(result[:filled_pauses]).to eq(1)
    expect(result[:flag]).to eq("normal")
    expect(result[:metrics_confidence]).to eq("normal")
  end
end
