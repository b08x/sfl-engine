# frozen_string_literal: true

module SFL
  module Analysis
    # Pure, deterministic, cause-neutral surface disfluency scorer.
    #
    # Counts filled pauses and truncated word cutoffs without inferring their
    # cause (e.g., lexical search, spontaneous speech, cognitive load, or raw
    # dictation). A zero count likewise never proves typed input, because
    # upstream post-processors may strip fillers.
    #
    # High disfluency flags a potential measurement confound for surface
    # tenor/modality estimates without mutating those scores.
    module DisfluencyScorer
      FILLED_PAUSE_PATTERN = /\b(?:uh|um|er|erm)\b/i
      CUTOFF_PATTERN = /\b[a-z]+-\s/i
      WORD_PATTERN = /\b[\w'-]+\b/

      HIGH_RATE_THRESHOLD = 0.03
      MIN_MARKERS_FOR_FLAG = 2

      module_function def call(text)
        source = text.to_s
        filled_pauses = source.scan(FILLED_PAUSE_PATTERN).size
        cutoffs = source.scan(CUTOFF_PATTERN).size
        words = source.scan(WORD_PATTERN).size
        markers = filled_pauses + cutoffs
        rate = words.positive? ? (markers.to_f / words).round(4) : 0.0
        high = markers >= MIN_MARKERS_FOR_FLAG && rate >= HIGH_RATE_THRESHOLD

        {
          filled_pauses:,
          cutoffs:,
          words:,
          rate:,
          flag: high ? "high" : "normal",
          metrics_confidence: high ? "low" : "normal",
        }
      end
    end
  end
end
