# frozen_string_literal: true

require "json"

module SFL
  module LLM
    module Annotators
      # Calls the LLM for a single clause's Pass 2 annotation via
      # SFL::LLM::StructuredClient and ClauseAnnotationContract.
      class ClauseAnnotator
        INSTRUCTIONS = "Analyze the provided linguistic clause and annotate its SFL properties."

        # @param client [StructuredClient]
        # @param instrumenter [Core::Ports::Instrumenter]
        def initialize(client:, instrumenter: Core::Ports::Null::Instrumenter.new)
          @client = client
          @instrumenter = instrumenter
        end

        # @param context [Hash] :text, :root_verb, :process_type, :participants, :pos_tags,
        #   :dependencies, :semantic_coherence_score (optional)
        # @return [Hash] validated annotation fields, symbol-keyed
        def call(context)
          prompt = JSON.generate(context)
          result = instrumenter.instrument("pass_two.provider_request", provider: client.class.name) do
            client.call(contract: Contracts::ClauseAnnotationContract, instructions: INSTRUCTIONS, prompt:)
          end
          instrumenter.instrument("pass_two.parse.classification") { result }
        end

        private attr_reader :client, :instrumenter
      end
    end
  end
end
