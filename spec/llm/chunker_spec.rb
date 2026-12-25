# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::Chunker do
  let(:ideational) { Object.new }

  def build_clause(text:, section_id: "doc#s1", sentence_index: 0, parent_clause_id: nil, id: nil)
    SFL::Core::Types::SyntacticClause.new(
      id: id || "c-#{text}",
      text:,
      tokens: [],
      root_index: 0,
      sentence_index:,
      section_id:,
      parent_clause_id:
    )
  end

  def make_pair(text:, section_id: "doc#s1", sentence_index: 0, parent_clause_id: nil)
    [build_clause(text:, section_id:, sentence_index:, parent_clause_id:), ideational]
  end

  it "returns an empty array for empty input" do
    expect(described_class.new.call([])).to eq([])
  end

  it "never mixes clauses from different section_id values and isolates context per section" do
    pairs = [
      make_pair(text: "s1-a", section_id: "doc#1", sentence_index: 0),
      make_pair(text: "s2-a", section_id: "doc#2", sentence_index: 0),
      make_pair(text: "s1-b", section_id: "doc#1", sentence_index: 1),
    ]

    chunks = described_class.new(context_clauses: 1).call(pairs)

    expect(chunks.map(&:section_id)).to eq(%w[doc#1 doc#2])
    expect(chunks[0].pairs.map { |c, _| c.text }).to eq(%w[s1-a s1-b])
    expect(chunks[0].context_pairs).to eq([])
    expect(chunks[1].pairs.map { |c, _| c.text }).to eq(%w[s2-a])
    expect(chunks[1].context_pairs).to eq([])
  end

  it "groups by parent_clause_id ahead of sentence_index" do
    pairs = [
      make_pair(text: "p1-a", sentence_index: 0, parent_clause_id: "parent-1"),
      make_pair(text: "p2-a", sentence_index: 0, parent_clause_id: "parent-2"),
      make_pair(text: "p1-b", sentence_index: 1, parent_clause_id: "parent-1"),
    ]

    chunks = described_class.new(max_clauses: 2, max_output_tokens: 1000, context_clauses: 1).call(pairs)

    expect(chunks.map(&:parent_key)).to eq([[:parent, "parent-1"], [:parent, "parent-2"]])
    expect(chunks[0].pairs.map { |c, _| c.text }).to eq(%w[p1-a p1-b])
    expect(chunks[1].pairs.map { |c, _| c.text }).to eq(%w[p2-a])
    expect(chunks[1].context_pairs.map { |c, _| c.text }).to eq(%w[p1-b])
  end

  it "enforces dual caps on max_clauses and max_output_tokens" do
    pairs = Array.new(12) { |i| make_pair(text: "c#{i}", sentence_index: i) }

    token_capped = described_class.new.call(pairs)
    expect(token_capped.map(&:size)).to eq([9, 3])

    clause_capped = described_class.new(max_output_tokens: 10_000, max_clauses: 4).call(pairs)
    expect(clause_capped.map(&:size)).to eq([4, 4, 4])
  end

  it "supports configurable context_clauses overlap (0, 1, 2)" do
    pairs = Array.new(4) { |i| make_pair(text: "c#{i}", sentence_index: i) }

    no_overlap = described_class.new(max_clauses: 2, max_output_tokens: 10_000, context_clauses: 0).call(pairs)
    expect(no_overlap[1].context_pairs).to eq([])

    one_overlap = described_class.new(max_clauses: 2, max_output_tokens: 10_000, context_clauses: 1).call(pairs)
    expect(one_overlap[1].context_pairs.map { |c, _| c.text }).to eq(%w[c1])

    two_overlap = described_class.new(max_clauses: 2, max_output_tokens: 10_000, context_clauses: 2).call(pairs)
    expect(two_overlap[1].context_pairs.map { |c, _| c.text }).to eq(%w[c0 c1])
  end

  it "isolates a mega-clause as a size-1 chunk without dropping it" do
    huge_text = "x" * 16_000
    pairs = [
      make_pair(text: "before", sentence_index: 0),
      make_pair(text: huge_text, sentence_index: 1),
      make_pair(text: "after", sentence_index: 2),
    ]

    chunks = described_class.new.call(pairs)

    expect(chunks.map(&:size)).to eq([1, 1, 1])
    expect(chunks[1].pairs.first.first.text).to eq(huge_text)
  end

  it "reassembles chunked results deterministically into original input order" do
    pairs = [
      make_pair(text: "s1-0", section_id: "doc#1", sentence_index: 0),
      make_pair(text: "s2-0", section_id: "doc#2", sentence_index: 0),
      make_pair(text: "s1-1", section_id: "doc#1", sentence_index: 1),
      make_pair(text: "s2-1", section_id: "doc#2", sentence_index: 1),
    ]

    chunker = described_class.new
    chunks = chunker.call(pairs)
    results = chunks.map { |chunk| chunk.pairs.map { |c, _| "ann:#{c.text}" } }

    expect(chunker.reassemble(chunks, results)).to eq(%w[ann:s1-0 ann:s2-0 ann:s1-1 ann:s2-1])
  end
end
