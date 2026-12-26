# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Formatters::FallbackSummary do
  describe ".from_clauses" do
    def clause_with(id:, source:, reasoning: nil)
      clause = build_annotated_clause(id:, annotation_source: source)
      clause.new(interpersonal: clause.interpersonal.new(reasoning:))
    end

    it "returns an empty array for an empty list of clauses" do
      expect(described_class.from_clauses([])).to eq([])
    end

    it "returns an empty array when all clauses are llm-annotated" do
      clauses = [
        clause_with(id: "c1", source: "llm", reasoning: "reason a"),
        clause_with(id: "c2", source: "llm", reasoning: "reason b"),
      ]

      expect(described_class.from_clauses(clauses)).to eq([])
    end

    it "deduplicates fallback reasons and ignores llm, human, stub, and chunk_artifact" do
      clauses = [
        clause_with(id: "c1", source: "fallback", reasoning: "timeout"),
        clause_with(id: "c2", source: "fallback", reasoning: "timeout"),
        clause_with(id: "c3", source: "fallback", reasoning: "rate limit"),
        clause_with(id: "c4", source: "llm", reasoning: "timeout"),
        clause_with(id: "c5", source: "human", reasoning: "timeout"),
        clause_with(id: "c6", source: "stub", reasoning: "timeout"),
        clause_with(id: "c7", source: "chunk_artifact", reasoning: "timeout"),
      ]

      expect(described_class.from_clauses(clauses)).to eq([
        { reason: "timeout", count: 2 },
        { reason: "rate limit", count: 1 },
      ])
    end

    it "sorts by descending count and tie-breaks deterministically by ascending reason" do
      clauses = [
        clause_with(id: "c1", source: "fallback", reasoning: "zeta error"),
        clause_with(id: "c2", source: "fallback", reasoning: "alpha error"),
        clause_with(id: "c3", source: "fallback", reasoning: "beta error"),
        clause_with(id: "c4", source: "fallback", reasoning: "beta error"),
        clause_with(id: "c5", source: "fallback", reasoning: "middle error"),
        clause_with(id: "c6", source: "fallback", reasoning: "middle error"),
      ]

      expect(described_class.from_clauses(clauses)).to eq([
        { reason: "beta error", count: 2 },
        { reason: "middle error", count: 2 },
        { reason: "alpha error", count: 1 },
        { reason: "zeta error", count: 1 },
      ])
    end

    it "normalizes blank, whitespace-only, and nil reasoning to the default message" do
      clauses = [
        clause_with(id: "c1", source: "fallback", reasoning: nil),
        clause_with(id: "c2", source: "fallback", reasoning: ""),
        clause_with(id: "c3", source: "fallback", reasoning: "   \t\n  "),
        clause_with(id: "c4", source: "fallback", reasoning: "  timeout  "),
      ]

      expect(described_class.from_clauses(clauses)).to eq([
        { reason: "Pass 2 annotation unavailable — defaults applied", count: 3 },
        { reason: "timeout", count: 1 },
      ])
    end
  end
end
