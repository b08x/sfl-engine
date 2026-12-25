# frozen_string_literal: true

require "schematist"

module SFL
  module LLM
    module Contracts
      # Strict Draft 2020-12 JSON Schema contract for extracting conversation
      # turns from an unrecognized transcript format.
      class DynamicConversationContract < Schematist::Schema
        description(
          "Extract the conversation turns from the raw text transcript. " \
            "Preserve exact message text without summarizing. If timestamps exist, include them. Identify speakers."
        )
        additional_properties false

        # Single extracted conversation turn.
        class Turn < Schematist::Schema
          description "A single extracted conversation turn."
          additional_properties false

          optional :name, description: "The name of the speaker." do
            string
          end
          optional :mes, description: "The message text." do
            string
          end
          optional :send_date, description: "Timestamp of the message, ISO8601 if available." do
            string
          end
          optional :is_user, description: "True if the speaker is a human user, false if AI/System." do
            boolean
          end
        end

        array :turns, of: Turn, description: "The sequence of conversation turns extracted from the text."
      end
    end
  end
end
