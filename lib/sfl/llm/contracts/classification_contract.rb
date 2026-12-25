# frozen_string_literal: true

require "schematist"

module SFL
  module LLM
    module Contracts
      # Strict Draft 2020-12 JSON Schema contract for ingest file classification.
      class ClassificationContract < Schematist::Schema
        MODES = %w[conversation knowledge_base documentation].freeze

        description(
          "Classify this file sample for an ingest pipeline that routes files to one of three analysis " \
            "modes: \"conversation\" (chat/dialogue transcripts), \"knowledge_base\" (reference documents, " \
            "notes, articles), or \"documentation\" (technical docs, specs, READMEs)."
        )
        additional_properties false

        string :format,
          description: "A short lowercase_with_underscores tag for the detected file format " \
            "(e.g. chatgpt_export, markdown_chat, generic_jsonl_chat, unknown)"
        optional :mode, description: "Which existing analysis mode this file belongs to, or null if undeterminable" do
          string enum: MODES
        end
        number :confidence, minimum: 0.0, maximum: 1.0, description: "Confidence in this classification, 0.0-1.0"
        string :reasoning, description: "Step-by-step reasoning for the format/mode classification"
      end
    end
  end
end
