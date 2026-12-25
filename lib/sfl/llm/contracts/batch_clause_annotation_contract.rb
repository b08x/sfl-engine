# frozen_string_literal: true

require "schematist"

module SFL
  module LLM
    module Contracts
      # Strict Draft 2020-12 JSON Schema contract for batched Pass 2 annotation.
      # Callers provide read-only `context_clauses` separately from indexed
      # `target_clauses`; the model must return exactly one annotation per
      # entry in `target_clauses` with its matching `index`.
      class BatchClauseAnnotationContract < Schematist::Schema
        description(
          "Analyze each indexed entry in target_clauses using read-only context_clauses for discourse " \
            "reference only. Emit exactly one annotation per target clause with matching index; do not " \
            "annotate context_clauses."
        )
        additional_properties false

        # Single indexed annotation matching one target clause.
        class IndexedAnnotation < Schematist::Schema
          description "Annotation for one indexed entry in target_clauses."
          additional_properties false

          integer :index, minimum: 0, description: "Matches the input target_clauses index"
          string :mood,
            enum: Core::ClassificationRegistry.canonical_values(:mood),
            description: "Mood classification (#{Core::ClassificationRegistry.signature_description(:mood)})"
          number :modality_weight,
            minimum: 0.0, maximum: 1.0,
            description: "Certainty 0.0-1.0 (0=weak/hedged, 1=strong/certain; unmodalized assertions are 0.8-1.0. " \
              "Only hedges/modals like might, perhaps, I think, or seems lower certainty; polarity like 'not' and " \
              "contrastive connectives like 'however'/'but' do not)"
          number :tenor,
            minimum: 0.0, maximum: 1.0,
            description: "Formality 0.0-1.0 (0=informal, 1=formal)"
          string :speaker_attitude,
            description: "Speaker attitude, e.g. neutral, positive, negative, skeptical, assertive. " \
              "Reflect explicit evaluative lexis, Attributes, or Epithets (e.g. 'unfortunate' -> negative); " \
              "use neutral only when no evaluative stance is present"
          string :topical_theme,
            description: "Main starting point (Subject, fronted element, or Predicator)"
          optional :textual_theme,
            description: "Conjunctions/connectives (e.g. however, therefore, and, but, so) or structural relative " \
              "pronouns (which, who, that, where) at start. A relative pronoun can be conflated with topical_theme; " \
              "populate both fields when it serves both roles. Example: 'But of course this is...' -> " \
              "textual_theme='But', interpersonal_theme='of course', topical_theme='this'" do
            string
          end
          optional :interpersonal_theme,
            description: "Modal adjuncts/discourse markers at start (e.g. surely, perhaps, well)" do
            string
          end
          optional :rheme, description: "Everything after the Theme" do
            string
          end
          optional :theme_type,
            description: "Theme type (#{Core::ClassificationRegistry.signature_description(:theme_type)})" do
            string enum: Core::ClassificationRegistry.canonical_values(:theme_type)
          end
          string :reasoning, description: "Step-by-step reasoning for the classification"
          array :premises, of: ClauseAnnotationContract::Premise,
            description: "Specific tokens/POS/deps/etc. that support this annotation"
          string :inference_rule,
            description: "Named SFL rule mapping premises to the conclusion, e.g. 'tenor_high_formal_register'"
          number :confidence,
            minimum: 0.0, maximum: 1.0,
            description: "Confidence in this annotation, 0.0-1.0"
        end

        array :annotations, of: IndexedAnnotation,
          description: "Exactly one annotation per entry in target_clauses, with matching index"
      end
    end
  end
end
