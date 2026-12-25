# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::LLM::Narrators::NarrativeVariants do
  it "exposes frozen v0, v1, and v2 descriptions" do
    expect(described_class::VARIANTS.keys).to eq(%i[v0 v1 v2])
    expect(described_class::VARIANTS).to be_frozen
    expect(described_class::VARIANTS.values).to all(be_a(String).and(be_frozen))
  end

  it "structures v2 with positive provenance, grounding, and prose rules" do
    v2 = described_class::VARIANTS[:v2]
    expect(v2).to include("## Evidence and Provenance Rules")
    expect(v2).to include("## Grounding Rules")
    expect(v2).to include("## Prose and Style")
    expect(v2).to include("Treat any turn marked `UNRELIABLE` as unmeasured")
    expect(v2).to include("continuous analytical prose in complete paragraphs")
    expect(v2).not_to include("NEVER interpret")
    expect(v2).not_to include("not bullet dumps")
  end

  it "keeps v0 baseline and v1 legacy compiler prompts populated" do
    expect(described_class::VARIANTS[:v0]).to eq("Generate a synthesized narrative from the provided analysis digest.")
    expect(described_class::VARIANTS[:v1]).to include("Systemic Functional Linguistics", "UNRELIABLE", "KEY MOMENTS")
  end
end
