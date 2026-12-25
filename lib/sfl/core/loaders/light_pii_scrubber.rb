# frozen_string_literal: true

module SFL
  module Core
    module Loaders
      # Deterministic regex-based light PII/PHI scrubber for transcript text
      # and speaker labels. Uses Ruby stdlib patterns only and replaces
      # matched tokens with typed placeholders.
      #
      # Callable collaborator (`#call(text)`) designed to be injected as a
      # strategy so redaction can be swapped without modifying callers.
      class LightPiiScrubber
        Rule = Data.define(:pattern, :replacement)

        RULES = [
          Rule.new(
            pattern: /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/,
            replacement: "[EMAIL]"
          ),
          Rule.new(
            pattern: /\b\d{3}-\d{2}-\d{4}\b/,
            replacement: "[SSN]"
          ),
          Rule.new(
            pattern: /(?<!\d)(?:\+?1[-.\s]?)?(?:\(\d{3}\)[-.\s]?|\d{3}[-.\s])\d{3}[-.\s]\d{4}(?!\d)/,
            replacement: "[PHONE]"
          ),
          Rule.new(
            pattern: /\b(MRN[:#\s]+)\d+\b/i,
            replacement: '\1[MRN]'
          ),
          Rule.new(
            pattern: %r{\b(DOB[:#\s]+)(?:\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4})\b}i,
            replacement: '\1[DOB]'
          ),
        ].freeze

        # @param text [String, nil]
        # @return [String, nil]
        def call(text)
          return nil if text.nil?

          RULES.reduce(text) { |result, rule| result.gsub(rule.pattern, rule.replacement) }
        end
      end
    end
  end
end
