# Facts

- The sidecar exposes an HTTP interface instead of the current stdio JSON-lines pipe, and SpacySidecarParser talks to it over HTTP.
- The sidecar exposes a readiness/health endpoint that Ruby waits on with a 30-second startup timeout before sending work.
- The sidecar runs spacy-llm for four tasks: raw prompt, NER, text classification, and relationship extraction.
- The LLM backend is an OpenAI-compatible REST endpoint whose base URL, API key, and model name are configurable (works with OpenRouter/Mistral-style endpoints).
- When an LLM call fails or times out, the run fails with SidecarError — no silent degradation to deterministic-only output.
- SFL::Boot resolves the model and credentials and passes them to the sidecar subprocess via environment (only SFL::Boot reads ENV).
- spacy-llm is pinned as a dependency in both bin/setup-python and sidecar/Dockerfile.
- A new Ruby Port defines the sidecar annotation surface, and the SFL::LLM engine is refactored to share task/model configuration with it.
- bundle exec rake (RSpec + RuboCop + Zeitwerk check) passes, with every changed lib/ file having a mirrored spec.
- A new cucumber feature file under features/ describes the LLM-annotated sidecar flow.
