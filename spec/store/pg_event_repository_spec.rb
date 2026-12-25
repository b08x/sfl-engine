# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Store::PgEventRepository do
  subject(:repo) { described_class.new(db) }

  let(:db) { SFL::Store::StoreTestDb.db }
  let(:collection_id) { SFL::Store::PgCollectionRepository.new(db).find_or_create("chat-test")[:id] }
  let(:document_id) do
    SFL::Store::PgDocumentRepository.new(db).upsert(
      collection_id:, document_key: "chat-xyz", source_path: "chat-xyz.json", source_type: "chat_mistral"
    )[:id]
  end

  before { SFL::Store::StoreTestDb.clean! }

  def sample_reasoning
    [
      {
        "parent_msg_id" => "m-18",
        "parent_turn_number" => 18,
        "chunk_index" => 3,
        "context_id" => "harness-reasoning-4",
        "start_time" => 100,
        "end_time" => 110,
        "timestamp" => "2026-12-25T01:58:37Z",
        "text" => "Weighing safety boundary.",
      },
      {
        "parent_msg_id" => "m-18",
        "parent_turn_number" => 18,
        "chunk_index" => 0,
        "context_id" => "harness-reasoning-0",
        "start_time" => 90,
        "end_time" => 95,
        "timestamp" => "2026-12-25T01:58:37Z",
        "text" => "Initial check.",
      },
    ]
  end

  def sample_interactions
    [
      {
        "event_type" => "task_callback",
        "speaker" => "User",
        "status" => "canceled",
        "parent_msg_id" => "m-18",
        "parent_turn_number" => 18,
        "chunk_index" => 17,
        "question" => "Which earlier source?",
        "timestamp" => "2026-12-25T01:58:37Z",
      },
      {
        "event_type" => "tool_call",
        "parent_msg_id" => "m-2",
        "parent_turn_number" => 2,
        "chunk_index" => 1,
        "timestamp" => "2026-12-25T01:35:00Z",
      },
    ]
  end

  it "replaces and returns reasoning_events ordered by parent_turn_number and chunk_index" do
    repo.replace_for_document(document_id, reasoning_events: sample_reasoning)
    repo.replace_for_document(document_id, reasoning_events: sample_reasoning)

    rows = repo.reasoning_events_for(document_id)
    expect(rows.map { |r| [r[:parent_turn_number], r[:chunk_index], r[:context_id]] }).to eq([
      [18, 0, "harness-reasoning-0"],
      [18, 3, "harness-reasoning-4"],
    ])
    expect(rows).to all(include(unmeasured: true))
  end

  it "stores interaction_events and filters canceled callbacks separately" do
    repo.replace_for_document(document_id, interaction_events: sample_interactions)

    all_rows = repo.interaction_events_for(document_id)
    canceled = repo.canceled_callbacks_for(document_id)

    expect(all_rows.map { |r| [r[:parent_turn_number], r[:event_type]] }).to eq([
      [2, "tool_call"],
      [18, "task_callback"],
    ])
    expect(canceled.map { |r| [r[:speaker], r[:status], r[:question]] })
      .to eq([["User", "canceled", "Which earlier source?"]])
  end

  it "cascades deletes when the owning document is removed" do
    repo.replace_for_document(document_id,
      reasoning_events: sample_reasoning, interaction_events: sample_interactions)
    db[:documents].where(id: document_id).delete

    expect(repo.reasoning_events_for(document_id)).to be_empty
    expect(repo.interaction_events_for(document_id)).to be_empty
  end
end
