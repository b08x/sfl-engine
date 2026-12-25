# frozen_string_literal: true

require "json"

module SFL
  module LLM
    module Annotators
      # Calls the LLM once for a chunk of clauses' Pass 2 annotations via
      # SFL::LLM::StructuredClient and BatchClauseAnnotationContract.
      # Separates read-only context_clauses from indexed target_clauses and
      # rejects out-of-bounds or duplicate returned indices as ContractViolation.
      class BatchClauseAnnotator
        INSTRUCTIONS = "Analyze each indexed entry in target_clauses using read-only context_clauses " \
          "for discourse reference only. Return exactly one annotation per target clause with matching " \
          "index; never annotate context_clauses."

        # @param client [StructuredClient]
        # @param instrumenter [Core::Ports::Instrumenter]
        def initialize(client:, instrumenter: Core::Ports::Null::Instrumenter.new)
          @client = client
          @instrumenter = instrumenter
        end

        # @param contexts [Array<Hash>] target clauses indexed 0...contexts.size
        # @param context_clauses [Array<Hash>] optional read-only preceding clauses (unindexed)
        # @return [Array<Hash>] validated symbol-keyed annotation hashes
        def call(contexts, context_clauses: [])
          prompt = format_prompt(contexts, context_clauses)
          result = instrumenter.instrument("pass_two.provider_request", provider: client.class.name) do
            client.call(contract: Contracts::BatchClauseAnnotationContract, instructions: INSTRUCTIONS, prompt:)
          end
          annotations = result.fetch(:annotations)
          validate_indices!(annotations, contexts.size, result)
          instrumenter.instrument("pass_two.parse.classification") { annotations }
        end

        private attr_reader :client, :instrumenter

        private def format_prompt(target_contexts, context_clauses)
          indexed_targets = target_contexts.map.with_index { |ctx, idx| ctx.merge(index: idx) }
          payload = { target_clauses: indexed_targets }
          payload[:context_clauses] = context_clauses unless context_clauses.empty?
          JSON.generate(payload)
        end

        private def validate_indices!(annotations, size, raw_result)
          errors = []
          seen = {}

          annotations.each_with_index do |annotation, pos|
            idx = annotation[:index]
            if !idx.is_a?(Integer) || idx.negative? || idx >= size
              errors << index_error(pos, "out_of_bounds", "index #{idx.inspect} outside 0...#{size}")
            elsif seen.key?(idx)
              errors << index_error(pos, "duplicate_index", "duplicate index #{idx} (first seen at #{seen[idx]})")
            else
              seen[idx] = pos
            end
          end

          raise ContractViolation.new(errors:, raw_content: raw_result) unless errors.empty?
        end

        private def index_error(pos, type, detail)
          { data_pointer: "/annotations/#{pos}/index", schema_pointer: "/properties/annotations/items/properties/index", type:, detail: }
        end
      end
    end
  end
end
