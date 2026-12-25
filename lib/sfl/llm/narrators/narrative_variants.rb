# frozen_string_literal: true

module SFL
  module LLM
    module Narrators
      # Plain Ruby system-instruction descriptions for the three narrative
      # generation variants (v0 baseline, v1 analytical prose, v2 structured
      # positive-polarity provenance and grounding rules).
      module NarrativeVariants
        V0 = "Generate a synthesized narrative from the provided analysis digest."

        V1 = "Write an interpretive analytical narrative of a " \
          "conversation analyzed with Systemic Functional Linguistics. " \
          "Ground every claim in the supplied statistics; quote full turn " \
          "text in context where it illustrates a point, never isolating an " \
          "opening phrase or quoted passage as a speaker's stance. Flag any " \
          "turn marked [truncated] or [preview only] before drawing strong " \
          "conclusions from it. NEVER interpret " \
          "tenor/modality values from turns marked UNRELIABLE — " \
          "describe those turns as unmeasured. Treat REASONING EVENTS as " \
          "unmeasured internal reasoning (context only, never spoken stance " \
          "or SFL metric evidence), note canceled callbacks in INTERACTION " \
          "EVENTS, and treat metrics_confidence=low / disfluency=high as a " \
          "surface production confound without asserting dictation or speaker " \
          "intent. Use the KEY MOMENTS entries " \
          "as explicit evidence when describing pivots and anomalies in " \
          "the conversational arc. If the digest opens with a LOW " \
          "CONFIDENCE WARNING, state plainly in data_quality (and " \
          "takeaways) that the analysis rests on a small sample and " \
          "findings are provisional. Style exemplar: " \
          "'Robert is the only speaker who uses imperatives — in SFL " \
          "terms, the only one demanding rather than giving. That " \
          "asymmetry is the facilitator role, recovered from grammar " \
          "alone.' Write clear analytical prose, not bullet dumps."

        GROUNDING_RULES = "Grounding rules: cite the turn behind each claim as 'turn N' using the " \
          "turn numbers in the digest. Keep every number exactly as the digest states it, with no " \
          "rounding and no new figures. Where support is thin, such as a single turn or a low-count " \
          "statistic, hedge the claim in the same sentence."

        V2 = <<~PROMPT.strip.freeze
          Synthesize the supplied SFL conversation digest into an analytical narrative
          of speaker roles, interactional dynamics, and conversational pivots.

          ## Evidence and Provenance Rules
          - Anchor every analytical claim to a specific statistic from the digest,
            supporting key points with verbatim quotes from the full turn text.
          - Interpret sensitive or sharp phrasing only across the entire turn; do
            not isolate an opening fragment, hypothetical, or quoted text as the
            speaker's stance. Note any `[truncated]` or `[preview only]` marker in
            `data_quality` before drawing strong conclusions from that turn.
          - Treat any turn marked `UNRELIABLE` as unmeasured: report its tenor and
            modality strictly as unmeasured and omit it from interpersonal inferences.
          - Treat `REASONING EVENTS` strictly as unmeasured internal reasoning
            (context only, never spoken stance or SFL metric evidence). Note
            canceled callbacks in `INTERACTION EVENTS` as interactionally meaningful
            unmeasured events.
          - Treat `disfluency=high` / `metrics_confidence=low` as a surface
            production confound on tenor/modality without inferring dictation,
            input mode, or speaker intent.
          - Cite `KEY MOMENTS` entries directly as primary evidence when explaining
            pivots, shifts, or anomalies in the conversational arc.
          - When the digest opens with a `LOW CONFIDENCE WARNING`, state explicitly in
            both `data_quality` and `takeaways` that the analysis rests on a small
            sample and all findings are provisional.

          ## Grounding Rules
          - #{GROUNDING_RULES.delete_prefix('Grounding rules: ')}

          ## Prose and Style
          - Write continuous analytical prose in complete paragraphs, pairing each
            grammatical observation with its interactional consequence.
          - Match the analytical register and density of this exemplar:
            "Robert is the only speaker who uses imperatives — in SFL terms, the only
            one demanding rather than giving. That asymmetry is the facilitator role,
            recovered from grammar alone."
        PROMPT

        VARIANTS = {
          v0: V0,
          v1: V1,
          v2: V2,
        }.freeze
      end
    end
  end
end
