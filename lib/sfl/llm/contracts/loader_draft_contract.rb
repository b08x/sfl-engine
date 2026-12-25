# frozen_string_literal: true

require "schematist"

module SFL
  module LLM
    module Contracts
      # Strict Draft 2020-12 JSON Schema contract for Ingest::LoaderDrafter.
      # The drafted ruby_source is never executed by this contract or adapter.
      class LoaderDraftContract < Schematist::Schema
        description "Draft a Ruby loader class based on a JSON/CSV schema mapping."
        additional_properties false

        string :class_name, description: "PascalCase class name, e.g. GenericJsonlChatSource"
        string :ruby_source,
          description: "Complete Ruby source for a class under SFL::Core::Loaders implementing " \
            "#each_unit (yielding SFL::Core::Types::Unit), matching the Core::Loaders::Source mixin contract"
        string :field_mapping_explanation,
          description: "Plain-language explanation of how sample fields map to speaker/text/sent_at, " \
            "and why no existing loader matched"
        number :confidence, minimum: 0.0, maximum: 1.0,
          description: "Confidence this draft is usable as-is, 0.0-1.0"
      end
    end
  end
end
