# frozen_string_literal: true

# Plain Ruby reference copy of the legacy sfl-compiler narrative prompt and
# section descriptions.
module SflCompilerFixture
  # Plain-Ruby container replacing the former signature subclass.
  module NarrativeSignature
    DESCRIPTION = "Write an interpretive analytical narrative of a " \
      "conversation analyzed with Systemic Functional Linguistics. " \
      "Ground every claim in the supplied statistics; quote message " \
      "previews where they illustrate a point. NEVER interpret " \
      "tenor/modality values from turns marked UNRELIABLE — " \
      "describe those turns as unmeasured. Use the KEY MOMENTS entries " \
      "as explicit evidence when describing pivots and anomalies in " \
      "the conversational arc. If the digest opens with a LOW " \
      "CONFIDENCE WARNING, state plainly in data_quality (and " \
      "takeaways) that the analysis rests on a small sample and " \
      "findings are provisional. Style exemplar: " \
      "'Robert is the only speaker who uses imperatives — in SFL " \
      "terms, the only one demanding rather than giving. That " \
      "asymmetry is the facilitator role, recovered from grammar " \
      "alone.' Write clear analytical prose, not bullet dumps."

    INPUT_DESCRIPTIONS = {
      analysis_digest: "Statistics, speaker profiles, correlations, and " \
        "per-turn stance rows with message previews",
    }.freeze

    OUTPUT_DESCRIPTIONS = {
      overview: "What this conversation is: topic, participants, setting",
      cast_and_roles: "Each speaker's role as the grammar reveals it",
      interpersonal_dynamics: "Tenor/modality patterns and shifts between speakers",
      conversational_arc: "Phases, pivots, and how the interaction resolves",
      data_quality: "Annotation coverage caveats; which turns are unmeasured",
      takeaways: "Three to five grounded conclusions",
    }.freeze

    def self.description = DESCRIPTION
  end
end
