# frozen_string_literal: true

require "json"

module SFL
  module LLM
    module Synthesizers
      # Calls the LLM for evidence-grounded query synthesis through
      # StructuredClient constrained by Contracts::SynthesisContract.
      class ContextSynthesizer
        INSTRUCTIONS = "Synthesize an answer grounded strictly in the provided linguistic evidence."

        # @param client [StructuredClient]
        # @param instrumenter [Core::Ports::Instrumenter]
        def initialize(client:, instrumenter: Core::Ports::Null::Instrumenter.new)
          @client = client
          @instrumenter = instrumenter
        end

        # @param query [String]
        # @param evidence [String] numbered clauses with text and SFL annotations
        # @return [Hash] :answer, :cited_clause_numbers, :confidence — symbol-keyed
        def call(query:, evidence:)
          instrumenter.instrument("context_synthesis.synthesize", query:) do
            client.call(
              contract: Contracts::SynthesisContract,
              instructions: INSTRUCTIONS,
              prompt: JSON.generate(query:, evidence:)
            )
          end
        end

        private attr_reader :client, :instrumenter
      end
    end
  end
end
