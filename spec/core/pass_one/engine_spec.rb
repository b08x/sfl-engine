# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Core::PassOne::Engine do
  def build_clause(id:, text:, tokens:)
    SFL::Core::Types::SyntacticClause.new(
      id:, text:, tokens:, root_index: 0, sentence_index: 0, section_id: "doc#turn-1"
    )
  end

  def token(text:, pos:, dep: "ROOT", index: 0)
    SFL::Core::Types::SyntacticToken.new(
      text:, lemma: text.downcase, pos:, tag: pos, dep:, head_index: -1, morphology: {}, index:
    )
  end

  it "strips markdown before passing text to the parser" do
    parser = instance_double(SFL::Core::PassOne::SpacySidecarParser)
    allow(parser).to receive(:parse).and_return([])

    described_class.new(parser:).process("**See** ([Menon](https://example.com/1)).", section_id: "doc#turn-1")

    expect(parser).to have_received(:parse).with("See (Menon).", section_id: "doc#turn-1")
  end

  it "skips calling the parser when input contains only markdown debris" do
    parser = instance_double(SFL::Core::PassOne::SpacySidecarParser)
    allow(parser).to receive(:parse)

    expect(described_class.new(parser:).process("---\n| --- | --- |\n**", section_id: "doc#turn-1")).to eq([])
    expect(parser).not_to have_received(:parse)
  end

  it "drops punctuation- and symbol-only clauses returned by the parser" do
    underscore = build_clause(id: "c1", text: "_", tokens: [token(text: "_", pos: "PUNCT")])
    star = build_clause(id: "c2", text: "**", tokens: [token(text: "*", pos: "PUNCT"), token(text: "*", pos: "PUNCT", index: 1)])
    pipe = build_clause(id: "c3", text: "|", tokens: [token(text: "|", pos: "ADV")])
    real = build_clause(
      id: "c4", text: "It works.",
      tokens: [token(text: "It", pos: "PRON", dep: "nsubj"), token(text: "works", pos: "VERB", index: 1)]
    )

    parser = instance_double(SFL::Core::PassOne::SpacySidecarParser, parse: [underscore, star, pipe, real])
    clauses = described_class.new(parser:).process("It works.", section_id: "doc#turn-1")

    expect(clauses.map(&:id)).to eq(["c4"])
  end

  it "parses blank-line-separated paragraphs independently and reindexes sentence_index sequentially" do
    first = build_clause(id: "c1", text: "Robert: first claim",
      tokens: [token(text: "first", pos: "ADJ"), token(text: "claim", pos: "NOUN", index: 1)])
    second = build_clause(id: "c2", text: "Assistant: second claim.",
      tokens: [token(text: "second", pos: "ADJ"), token(text: "claim", pos: "NOUN", index: 1)])
    parser = instance_double(SFL::Core::PassOne::SpacySidecarParser)
    allow(parser).to receive(:parse).with("Robert: first claim", section_id: "doc#turn-1").and_return([first])
    allow(parser).to receive(:parse).with("Assistant: second claim.", section_id: "doc#turn-1").and_return([second])

    clauses = described_class.new(parser:).process("Robert: first claim\n\nAssistant: second claim.",
      section_id: "doc#turn-1")

    expect(clauses.map { |c| [c.id, c.sentence_index] }).to eq([["c1", 0], ["c2", 1]])
  end
end
