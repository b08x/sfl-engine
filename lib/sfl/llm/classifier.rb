# frozen_string_literal: true

require "json"

module SFL
  module LLM
    # Real Core::Ports::Classifier adapter: sends a file sample to an LLM
    # through StructuredClient constrained by Contracts::ClassificationContract.
    class Classifier
      include Core::Ports::Classifier

      INSTRUCTIONS = "Classify this file sample for an ingest pipeline that routes files to " \
        "conversation, knowledge_base, or documentation analysis modes."

      # @param client [StructuredClient]
      # @param breaker [#call] Core::Ports::Breaker-compatible
      # @param instrumenter [Core::Ports::Instrumenter]
      # @param logger [#debug,#info,#warn,#error] Core::Ports::Logger-compatible
      def initialize(
        client:,
        breaker: Core::Ports::Null::Breaker.new,
        instrumenter: Core::Ports::Null::Instrumenter.new,
        logger: Core::Ports::Null::Logger.new
      )
        @client = client
        @breaker = breaker
        @instrumenter = instrumenter
        @logger = logger
      end

      # @param sample [String]
      # @param path [String] the file's original path
      # @return [Core::Types::ClassificationResult]
      def classify(sample, path)
        raw = instrumenter.instrument("llm.classify", path:) do
          breaker.call("classifier.classify") { fetch(sample, path) }
        end
        Core::Types::ClassificationResult.new(
          format: raw.fetch(:format),
          mode: raw.fetch(:mode),
          confidence: raw.fetch(:confidence),
          reasoning: raw.fetch(:reasoning)
        )
      rescue => e
        logger.warn("ingest classifier failed", error_class: e.class, error_message: e.message)
        Core::Types::ClassificationResult.new(
          format: "unknown", mode: nil, confidence: 0.0, reasoning: "Classification failed: #{e.message}"
        )
      end

      private attr_reader :client, :breaker, :instrumenter, :logger

      private def fetch(sample, path)
        client.call(
          contract: Contracts::ClassificationContract,
          instructions: INSTRUCTIONS,
          prompt: JSON.generate(path:, sample:)
        )
      end
    end
  end
end
