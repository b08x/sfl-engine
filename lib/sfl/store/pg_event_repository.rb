# frozen_string_literal: true

require "sequel"
require "time"

module SFL
  module Store
    # Postgres repository over `reasoning_events` and `interaction_events`
    # (migration 023). Both channels are unmeasured side-channel records keyed
    # to their owning document and ordered by (parent_turn_number, chunk_index).
    class PgEventRepository
      # @param db [Sequel::Database]
      def initialize(db)
        @db = db
      end

      # Atomically replaces both unmeasured event channels for a document.
      # @param document_id [Integer]
      # @param reasoning_events [Array<Hash>]
      # @param interaction_events [Array<Hash>]
      def replace_for_document(document_id, reasoning_events: [], interaction_events: [])
        @db.transaction(savepoint: true) do
          reasoning.where(document_id:).delete
          interaction.where(document_id:).delete
          insert_reasoning(document_id, reasoning_events)
          insert_interaction(document_id, interaction_events)
        end
        nil
      end

      # @param document_id [Integer]
      # @return [Array<Hash>]
      def reasoning_events_for(document_id)
        reasoning.where(document_id:).order(:parent_turn_number, :chunk_index, :id).all
      end

      # @param document_id [Integer]
      # @return [Array<Hash>]
      def interaction_events_for(document_id)
        interaction.where(document_id:).order(:parent_turn_number, :chunk_index, :id).all
      end

      # @param document_id [Integer]
      # @return [Array<Hash>]
      def canceled_callbacks_for(document_id)
        interaction
          .where(document_id:, event_type: "task_callback", status: "canceled")
          .order(:parent_turn_number, :chunk_index, :id)
          .all
      end

      private def reasoning = @db[:reasoning_events]
      private def interaction = @db[:interaction_events]

      private def insert_reasoning(document_id, events)
        rows = Array(events).map { |event| reasoning_row(document_id, event) }
        reasoning.multi_insert(rows) unless rows.empty?
      end

      private def insert_interaction(document_id, events)
        rows = Array(events).map { |event| interaction_row(document_id, event) }
        interaction.multi_insert(rows) unless rows.empty?
      end

      private def reasoning_row(document_id, event)
        {
          document_id:,
          parent_msg_id: fetch_field(event, "parent_msg_id"),
          parent_turn_number: fetch_field(event, "parent_turn_number"),
          chunk_index: fetch_field(event, "chunk_index") || 0,
          context_id: fetch_field(event, "context_id"),
          start_time: fetch_field(event, "start_time"),
          end_time: fetch_field(event, "end_time"),
          event_timestamp: parse_timestamp(fetch_field(event, "timestamp")),
          text: fetch_field(event, "text").to_s,
          unmeasured: true,
        }
      end

      private def interaction_row(document_id, event)
        {
          document_id:,
          event_type: fetch_field(event, "event_type").to_s,
          speaker: fetch_field(event, "speaker"),
          status: fetch_field(event, "status"),
          parent_msg_id: fetch_field(event, "parent_msg_id"),
          parent_turn_number: fetch_field(event, "parent_turn_number"),
          chunk_index: fetch_field(event, "chunk_index") || 0,
          question: fetch_field(event, "question"),
          event_timestamp: parse_timestamp(fetch_field(event, "timestamp")),
          unmeasured: true,
        }
      end

      private def fetch_field(hash, key)
        hash.key?(key) ? hash[key] : hash[key.to_sym]
      end

      private def parse_timestamp(value)
        return value if value.is_a?(Time)
        return nil if value.nil? || value.to_s.strip.empty?

        Time.parse(value.to_s)
      rescue ArgumentError
        nil
      end
    end
  end
end
