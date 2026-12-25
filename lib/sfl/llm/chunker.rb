# frozen_string_literal: true

module SFL
  module LLM
    # Pure, deterministic semantic packer for Pass 2 batch annotation.
    # Groups (clause, ideational) pairs by section_id -> parent_clause_id ->
    # sentence_index -> clause order, enforces dual caps on output tokens and
    # clause count, attaches read-only preceding-clause context overlap strictly
    # within the same section_id, isolates mega-clauses as size-1 chunks, and
    # reassembles annotated results into original input order.
    class Chunker
      DEFAULT_MAX_OUTPUT_TOKENS = 3200
      DEFAULT_ESTIMATED_OUTPUT_TOKENS_PER_CLAUSE = 350
      DEFAULT_MAX_CLAUSES = 10
      DEFAULT_CONTEXT_CLAUSES = 1
      CHARS_PER_TOKEN = 4.0

      Chunk = Data.define(:section_id, :parent_key, :pairs, :context_pairs, :original_indices) { def size = pairs.size }

      attr_reader :max_output_tokens, :estimated_output_tokens_per_clause, :max_clauses, :context_clauses

      def initialize(
        max_output_tokens: DEFAULT_MAX_OUTPUT_TOKENS,
        estimated_output_tokens_per_clause: DEFAULT_ESTIMATED_OUTPUT_TOKENS_PER_CLAUSE,
        max_clauses: DEFAULT_MAX_CLAUSES,
        context_clauses: DEFAULT_CONTEXT_CLAUSES
      )
        @max_output_tokens = max_output_tokens
        @estimated_output_tokens_per_clause = estimated_output_tokens_per_clause
        @max_clauses = [max_clauses, 1].max
        @context_clauses = [context_clauses, 0].max
      end

      # @param pairs [Array<Array(SyntacticClause, Object)>]
      # @return [Array<Chunk>]
      def call(pairs)
        return [] if pairs.empty?

        indexed = pairs.each_with_index.to_a
        indexed.group_by { |pair, _idx| pair.first.section_id }.flat_map do |section_id, section_items|
          chunk_section(section_id, section_items)
        end
      end

      # Restores annotated results to the original input pair ordering.
      # @param chunks [Array<Chunk>]
      # @param results_per_chunk [Array<Array>]
      # @return [Array]
      def reassemble(chunks, results_per_chunk)
        raise ArgumentError, "chunk count (#{chunks.size}) does not match result count (#{results_per_chunk.size})" unless chunks.size == results_per_chunk.size

        output = []
        chunks.zip(results_per_chunk).each do |chunk, results|
          raise ArgumentError, "expected #{chunk.original_indices.size} results for chunk, got #{results.size}" unless chunk.original_indices.size == results.size

          chunk.original_indices.zip(results).each { |orig_idx, result| output[orig_idx] = result }
        end
        output
      end

      private def chunk_section(section_id, section_items)
        groups = section_items.group_by { |pair, idx| boundary_key(pair.first, idx) }
        packed_buckets = pack_groups(groups)
        attach_context(section_id, packed_buckets)
      end

      private def boundary_key(clause, idx)
        parent = clause.parent_clause_id
        return [:parent, parent] if parent && !parent.to_s.empty?

        sentence = clause.sentence_index
        return [:sentence, sentence] unless sentence.nil?

        [:clause, idx]
      end

      private def pack_groups(groups)
        buckets = []
        current = []
        current_tokens = 0
        current_keys = []

        groups.each do |key, items|
          group_tokens = items.sum { |item| estimate_tokens(item.first.first) }
          if !current.empty? && (current.size + items.size) <= @max_clauses && (current_tokens + group_tokens) <= @max_output_tokens
            current.concat(items)
            current_tokens += group_tokens
            current_keys << key unless current_keys.include?(key)
          else
            buckets << [current_keys.first, current] unless current.empty?
            current, current_tokens, current_keys = append_or_split_group(buckets, key, items)
          end
        end
        buckets << [current_keys.first, current] unless current.empty?
        buckets
      end

      private def append_or_split_group(buckets, key, items)
        current = []
        current_tokens = 0

        items.each do |item|
          item_tokens = estimate_tokens(item.first.first)
          if item_tokens > @max_output_tokens
            buckets << [key, current] unless current.empty?
            buckets << [key, [item]]
            current = []
            current_tokens = 0
          elsif !current.empty? && (current.size >= @max_clauses || (current_tokens + item_tokens) > @max_output_tokens)
            buckets << [key, current]
            current = [item]
            current_tokens = item_tokens
          else
            current << item
            current_tokens += item_tokens
          end
        end

        [current, current_tokens, current.empty? ? [] : [key]]
      end

      private def attach_context(section_id, buckets)
        seen_pairs = []
        buckets.map do |parent_key, items|
          context_pairs = @context_clauses.zero? ? [] : seen_pairs.last(@context_clauses)
          pairs = items.map(&:first)
          original_indices = items.map(&:last)
          seen_pairs.concat(pairs)
          Chunk.new(section_id:, parent_key:, pairs:, context_pairs:, original_indices:)
        end
      end

      private def estimate_tokens(clause)
        text_estimate = (clause.text.to_s.length / CHARS_PER_TOKEN).ceil
        [@estimated_output_tokens_per_clause, text_estimate].max
      end
    end
  end
end
