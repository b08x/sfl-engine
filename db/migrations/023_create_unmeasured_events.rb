# frozen_string_literal: true

# Unmeasured side-channel tables for chat exports (source-chat reasoning chunks
# and non-text / canceled interaction events). Kept separate from `clauses` and
# `sections` so internal reasoning and canceled prompts never pollute SFL metrics
# while remaining queryable alongside their owning document in order.
Sequel.migration do
  change do
    create_table(:reasoning_events) do
      primary_key :id
      foreign_key :document_id, :documents, null: false, on_delete: :cascade
      String :parent_msg_id, text: true
      Integer :parent_turn_number
      Integer :chunk_index, null: false
      String :context_id, text: true
      Bignum :start_time
      Bignum :end_time
      DateTime :event_timestamp
      String :text, null: false, text: true
      TrueClass :unmeasured, null: false, default: true
      DateTime :created_at, null: false, default: Sequel::CURRENT_TIMESTAMP

      index %i[document_id parent_turn_number chunk_index], name: :idx_reasoning_events_order
      index :parent_msg_id
    end

    create_table(:interaction_events) do
      primary_key :id
      foreign_key :document_id, :documents, null: false, on_delete: :cascade
      String :event_type, null: false
      String :speaker
      String :status
      String :parent_msg_id, text: true
      Integer :parent_turn_number
      Integer :chunk_index, null: false
      String :question, text: true
      DateTime :event_timestamp
      TrueClass :unmeasured, null: false, default: true
      DateTime :created_at, null: false, default: Sequel::CURRENT_TIMESTAMP

      index %i[document_id parent_turn_number chunk_index], name: :idx_interaction_events_order
      index %i[document_id event_type status], name: :idx_interaction_events_type_status
    end
  end
end
