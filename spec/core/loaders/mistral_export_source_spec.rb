# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "json"

RSpec.describe SFL::Core::Loaders::MistralExportSource do
  it "is a Loaders::Source" do
    expect(described_class.new(file_ref("spec/fixtures/loaders/mistral/chat-aaa.json"))).to be_a(SFL::Core::Loaders::Source)
  end

  it "reads a single chat file directly" do
    units = described_class.new(file_ref("spec/fixtures/loaders/mistral/chat-aaa.json")).units

    expect(units.size).to eq(2)
    expect(units.first.text).to eq("Roast my Ansible playbooks.")
  end

  def chunked_fixture_messages
    [
      {
        "id" => "msg-1",
        "chatId" => "chat-xyz",
        "role" => "user",
        "createdAt" => "2026-12-25T01:58:37Z",
        "content" => "Initial claim.",
        "contentChunks" => [{ "type" => "inline_tag" }, { "type" => "text", "text" => "Initial claim." }],
      },
      {
        "id" => "msg-2",
        "chatId" => "chat-xyz",
        "role" => "assistant",
        "createdAt" => "2026-12-25T01:58:38Z",
        "content" => "flattened text ignored",
        "contentChunks" => assistant_chunks_fixture,
      },
    ]
  end

  def assistant_chunks_fixture
    [
      { "type" => "text", "text" => "Internal thought.", "_context" => { "type" => "reasoning", "contextId" => "r-0" } },
      { "type" => "text", "text" => "Visible lead-in." },
      {
        "type" => "task_callback",
        "input" => { "questions" => [{ "question" => "Clarify?" }] },
        "result" => { "status" => "submitted", "value" => ["Literal answer."] },
      },
      { "type" => "tool_call" },
      { "type" => "text", "text" => "Follow-up." },
      {
        "type" => "task_callback",
        "input" => { "questions" => [{ "question" => "Next step?" }] },
        "result" => { "status" => "canceled" },
      },
      { "type" => "text", "text" => "Trailing note." },
    ]
  end

  it "splits contentChunks task_callback pairs, separates reasoning, and logs canceled/tool events" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "chat-xyz.json")
      File.write(path, JSON.dump(chunked_fixture_messages))
      loader = described_class.new(file_ref(path))
      units = loader.units

      expect(units.map { |u| u.metadata["display_turn_id"] }).to eq(%w[1 2.1 2.2 2.3 2.4])
      expect(units.map(&:speaker)).to eq(%w[User Mistral User Mistral Mistral])
      expect(units[1].text).to eq("Visible lead-in.\n\nClarify?")
      expect(units[2].text).to eq("Literal answer.")
      expect(units[2].metadata.slice("timestamp_inherited", "turn_origin"))
        .to eq("timestamp_inherited" => true, "turn_origin" => "task_callback")
      expect(units[4].text).to eq("Trailing note.")
      expect(loader.reasoning_events.map { |e| [e["context_id"], e["text"]] })
        .to eq([["r-0", "Internal thought."]])
      expect(loader.interaction_events.map { |e| [e["event_type"], e["status"]] })
        .to eq([["inline_tag", nil], ["tool_call", nil], %w[task_callback canceled]])
    end
  end
end
