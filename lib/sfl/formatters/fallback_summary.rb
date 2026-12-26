# frozen_string_literal: true

module SFL
  module Formatters
    # Deduplicates and ranks fallback annotation reasons from clauses for
    # shared reporting across JSON, Markdown, and CLI output.
    module FallbackSummary
      DEFAULT_REASON = "Pass 2 annotation unavailable — defaults applied"

      module_function def from_clauses(clauses)
        reasons = clauses.filter_map do |clause|
          next unless clause.interpersonal.annotation_source == "fallback"

          reason = clause.interpersonal.reasoning.to_s.strip
          reason.empty? ? DEFAULT_REASON : reason
        end

        reasons
          .tally
          .map { |reason, count| { reason:, count: } }
          .sort_by { |entry| [-entry[:count], entry[:reason]] }
      end
    end
  end
end
