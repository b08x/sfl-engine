# frozen_string_literal: true

require "schematist"

module SFL
  module LLM
    module Contracts
      # Strict Draft 2020-12 JSON Schema contract for evidence-grounded query synthesis.
      class SynthesisContract < Schematist::Schema
        description "Synthesize an answer grounded in the provided linguistic evidence."
        additional_properties false

        string :answer, description: "Answer grounded in the evidence"
        array :cited_clause_numbers, of: :integer,
          description: "Evidence numbers actually used (subset of the input numbering)"
        number :confidence, minimum: 0.0, maximum: 1.0,
          description: "0.0-1.0, lower when evidence is thin or conflicting"
      end
    end
  end
end
