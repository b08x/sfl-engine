# frozen_string_literal: true

module SFL
  module LLM
    # Composes a per-task Config + LMFactory into a ready-to-use Engine,
    # resolving :pass_two_annotation and :pass_two_grouped_annotation to
    # independently-configured LMs (track decision 8).
    class EngineBuilder
      def self.call(
        config:,
        lm_factory:,
        breaker: Core::Ports::Null::Breaker.new,
        instrumenter: Core::Ports::Null::Instrumenter.new,
        logger: Core::Ports::Null::Logger.new,
        supported_parameters: nil
      )
        annotation_config = config.for(:pass_two_annotation)
        Engine.new(
          clause_annotator: Annotators::ClauseAnnotator.new(
            client: lm_factory.structured_client_for(:pass_two_annotation, supported_parameters:, logger:),
            instrumenter:
          ),
          batch_clause_annotator: Annotators::BatchClauseAnnotator.new(
            client: lm_factory.structured_client_for(:pass_two_grouped_annotation, supported_parameters:, logger:),
            instrumenter:
          ),
          breaker:,
          instrumenter:,
          logger:,
          provider: annotation_config.provider,
          model: annotation_config.model
        )
      end
    end
  end
end
