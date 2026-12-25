# frozen_string_literal: true

module SFL
  module Core
    module PassOne
      # Lightweight Markdown-to-plain-text normalizer run before Pass 1 spaCy
      # parsing so formatting tokens (emphasis markers, links/URLs, table pipes,
      # horizontal rules) are not split into bogus punctuation-only clauses.
      module MarkdownStripper
        HTML_COMMENT_PATTERN = /<!--.*?-->/m
        CODE_FENCE_LINE = /\A\s*```[^\n]*\z/
        ESCAPED_PUNCT_PATTERN = /\\([`\[\]*_{}|<])/
        IMAGE_PATTERN = /!\[([^\]]*)\]\([^)\s]+\)/
        LINK_PATTERN = /\[([^\]]+)\]\([^)\s]+\)/
        TABLE_SEPARATOR_LINE = /\A\s*\|?(?:\s*:?-+:?\s*\|)+\s*:?-+:?\s*\|?\s*\z/
        HORIZONTAL_RULE_LINE = /\A\s*(?:[-*_]\s*){3,}\z/
        HEADING_PREFIX = /\A\s*\#{1,6}\s+/
        BLOCKQUOTE_PREFIX = /\A\s*>\s?/
        ORDERED_LIST_ONLY_LINE = /\A\s*\d+[.)]\s*\z/
        ORDERED_LIST_PREFIX = /\A\s*\d+[.)]\s+/
        EMPHASIS_UNDERSCORE = /(?<!\w)_|_(?!\w)/

        # @param text [String, nil]
        # @return [String]
        module_function def call(text)
          return "" if text.nil?

          stripped = text.to_s
            .gsub(ESCAPED_PUNCT_PATTERN, '\1')
            .gsub(HTML_COMMENT_PATTERN, "")
          stripped
            .lines
            .map { |line| normalize_line(line) }
            .reject { |line| line == :drop }
            .join("\n")
            .gsub(/\n{3,}/, "\n\n")
            .strip
        end

        private_class_method def self.normalize_line(raw_line)
          line = raw_line.chomp
          return "" if line.strip.empty?
          return :drop if line.match?(CODE_FENCE_LINE) || line.match?(TABLE_SEPARATOR_LINE) ||
            line.match?(HORIZONTAL_RULE_LINE) || line.match?(ORDERED_LIST_ONLY_LINE)

          line = line
            .sub(HEADING_PREFIX, "")
            .sub(BLOCKQUOTE_PREFIX, "")
            .sub(ORDERED_LIST_PREFIX, "")
            .delete("`")
            .gsub(IMAGE_PATTERN, '\1')
            .gsub(LINK_PATTERN, '\1')

          line = normalize_table_pipes(line) if line.include?("|")
          line = strip_emphasis(line)
          stripped = line.strip
          stripped.empty? ? :drop : stripped
        end

        private_class_method def self.normalize_table_pipes(line)
          cells = line.split("|").map(&:strip).reject(&:empty?)
          cells.join("\n")
        end

        private_class_method def self.strip_emphasis(line)
          line
            .gsub(/\*\*|__/, "")
            .delete("*")
            .gsub(EMPHASIS_UNDERSCORE, "")
        end
      end
    end
  end
end
