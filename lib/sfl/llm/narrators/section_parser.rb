# frozen_string_literal: true

module SFL
  module LLM
    module Narrators
      # Splits a narrator's headed text into one body per section key. The
      # narrator asks for "## Heading" lines; text before the first heading is
      # discarded. Bold headings ("**Heading:**") are accepted too.
      module SectionParser
        # A required section is absent or has an empty body. Subclasses
        # Analysis::NarrativeError so the analysis layer passes it through.
        class MissingSectionsError < Analysis::NarrativeError; end

        # Section key => [heading the model writes, intent carried over from
        # the narrative output fields (V1/V2 field descriptions)].
        SECTIONS = {
          overview: ["Overview", "What this conversation is: topic, participants, setting"],
          cast_and_roles: ["Cast and roles", "Each speaker's role as the grammar reveals it"],
          interpersonal_dynamics: ["Interpersonal dynamics", "Tenor/modality patterns and shifts between speakers"],
          conversational_arc: ["Conversational arc", "Phases, pivots, and how the interaction resolves"],
          data_quality: ["Data quality", "Annotation coverage caveats; which turns are unmeasured"],
          takeaways: ["Takeaways", "Three to five grounded conclusions"],
        }.freeze

        # Matches a heading line: "## Heading", "## 1. Heading", "**Heading:**",
        # "**1. Heading:**", "1. **Heading**:", "## Heading: echoed intent", or "Heading:".
        HEADING_PATTERN = /\A\s*(?:\#{1,6}\s+(?:\d+[.)]\s*)?|\d+[.)]\s+\*{0,2}|\*{2}(?:\d+[.)]\s*)?)([A-Za-z][A-Za-z &_]*?)(?:[\s*]*:.*|[\s*]*)\z/
        PLAIN_LABEL_PATTERN = /\A\s*([A-Za-z][A-Za-z &_]*?):\s*\z/
        HEADING_KEYS = SECTIONS.keys.to_h { |key| [key.to_s, key] }.freeze

        # @param text [String] the narrator's response text
        # @return [Hash] symbol-keyed, one String per SECTIONS key
        # @raise [MissingSectionsError] when a section is absent or empty
        module_function def call(text)
          found = Hash.new { |hash, key| hash[key] = +"" }
          current = nil
          text.to_s.each_line do |line|
            key = heading_key(line)
            if key
              current = key
            elsif current
              found[current] << line
            end
          end
          sections = SECTIONS.keys.to_h { |key| [key, found.fetch(key, "").strip] }
          missing = sections.select { |_key, body| body.empty? }.keys
          if missing.any?
            preview = text.to_s.strip.lines.first(3).map(&:strip).join(" | ")[0, 160]
            raise MissingSectionsError,
              "narrator response missing sections #{missing.join(', ')} (content_chars #{text.to_s.length}; starts: #{preview.inspect})"
          end

          sections
        end

        # @return [Symbol, nil] the section key the line heads, or nil
        module_function def heading_key(line)
          cleaned = line.chomp
          match = HEADING_PATTERN.match(cleaned) || PLAIN_LABEL_PATTERN.match(cleaned)
          return nil unless match

          normalized = match[1].downcase.gsub("&", " and ").gsub(/[^a-z]+/, "_").delete_prefix("_").delete_suffix("_")
          HEADING_KEYS[normalized]
        end
      end
    end
  end
end
