# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Core::PassOne::MarkdownStripper do
  it "returns empty string for nil, blank, or punctuation-only markdown rules" do
    expect(described_class.call(nil)).to eq("")
    expect(described_class.call("   \n\t  ")).to eq("")
    expect(described_class.call("---\n***\n___")).to eq("")
    expect(described_class.call("| --- | :---: | ---: |")).to eq("")
  end

  it "unwraps markdown links and images to their visible label" do
    input = "See ([Full paper](https://www2.psych.ubc.ca/~henrich/WeirdPeople.pdf?a=1&b=2)) and ![diagram](https://example.com/a.png)."
    expect(described_class.call(input)).to eq("See (Full paper) and diagram.")
  end

  it "strips emphasis markers while preserving snake_case identifiers" do
    input = "**Strong version:*\n**DMN, literally:**\nUse _italic_ and keep snake_case_name intact."
    expect(described_class.call(input)).to eq("Strong version:\nDMN, literally:\nUse italic and keep snake_case_name intact.")
  end

  it "splits markdown table rows into separate lines and strips separator rows" do
    input = <<~MD
      | Claim | Level |
      | --- | --- |
      | Americans are not uniformly individualistic | Medium |
    MD

    expect(described_class.call(input)).to eq(
      "Claim\nLevel\nAmericans are not uniformly individualistic\nMedium"
    )
  end

  it "strips heading and blockquote prefixes" do
    expect(described_class.call("## Summary\n> Quoted text.")).to eq("Summary\nQuoted text.")
  end

  it "strips ordered list prefixes and drops bare ordered list markers" do
    input = "1.\n2. First item.\n3) Second item.\n8."
    expect(described_class.call(input)).to eq("First item.\nSecond item.")
  end

  it "preserves numbers inside normal prose" do
    expect(described_class.call("There are 6 items in 2026.")).to eq("There are 6 items in 2026.")
  end

  it "strips HTML comments, code fences, and escaped backticks before pipe splitting" do
    input = "```\nFrom \\`osbuild\\<!--||||\\[\\]-->\\`/\\`composer-cli\\<!--||||\\[\\]-->\\` to bootc.\n```"
    expect(described_class.call(input)).to eq("From osbuild/composer-cli to bootc.")
  end

  it "preserves blank-line paragraph breaks while collapsing excess blank lines" do
    input = "Robert: “first claim”\n\n\nLanguage Model Response: “second claim.”"
    expect(described_class.call(input)).to eq("Robert: “first claim”\n\nLanguage Model Response: “second claim.”")
  end
end
