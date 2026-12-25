# frozen_string_literal: true

require "yajl"
require "time"

module SFL
  module Core
    module Loaders
      # Normalizes a Mistral Le Chat export into Types::Unit turns while
      # preserving sub-turn task_callback Q&A pairs, reasoning chunks, and
      # non-text interaction events as explicit side channels.
      #
      # Adapter at the boundary: walks `contentChunks` in order so downstream
      # consumers never see Mistral's nested chunk schema. Falls back to the
      # flat `content` string when `contentChunks` is absent or empty.
      #
      # @param ref [SFL::Core::Refs::FileRef] a ref whose content is a
      #   single chat-<uuid>.json file
      # rubocop:disable Metrics/ClassLength -- boundary adapter + chunk-stream sub-turn builder
      # kept cohesive in one loader file matching Zeitwerk and mirrored spec layout.
      class MistralExportSource
        include Source

        INTERACTION_CHUNK_TYPES = %w[tool_call inline_tag compaction].freeze

        attr_reader :reasoning_events, :interaction_events

        def initialize(ref)
          @ref = ref
          @reasoning_events = []
          @interaction_events = []
        end

        def each_unit
          return to_enum(:each_unit) unless block_given?

          chat_id, turns = conversation
          return if turns.empty?

          turns.each { |turn| yield build_unit(chat_id, turn) }
        end

        private def conversation
          @reasoning_events = []
          @interaction_events = []

          messages = Yajl::Parser.parse(@ref.read, symbolize_keys: true)
          return [nil, []] if messages.empty?

          chat_id = messages.first[:chatId] || @ref.name
          turns = messages.each_with_index.flat_map do |msg, idx|
            expand_message(chat_id, msg, idx + 1)
          end
          [chat_id, turns]
        end

        private def expand_message(chat_id, msg, parent_turn_number)
          chunks = msg[:contentChunks]
          return plain_turns(msg, parent_turn_number) unless chunks.is_a?(Array) && !chunks.empty?

          has_callback = chunks.any? { |chunk| chunk.is_a?(Hash) && chunk[:type] == "task_callback" }
          expand_chunked_message(chat_id, msg, chunks, parent_turn_number, has_callback)
        end

        private def plain_turns(msg, parent_turn_number)
          text = msg[:content]
          return [] if text.nil? || text.strip.empty?

          [
turn_hash(msg, text, display_turn_id: parent_turn_number.to_s, chunk_index: 0,
  turn_origin: "message", timestamp_inherited: false),
]
        end

        private def expand_chunked_message(chat_id, msg, chunks, parent_turn_number, has_callback)
          state = { buffer: [], first_buf_idx: nil, sub_idx: 0, turns: [], has_callback: }
          chunks.each_with_index do |chunk, chunk_index|
            next unless chunk.is_a?(Hash)

            process_chunk(chat_id, msg, chunk, chunk_index, parent_turn_number, state)
          end
          flush_buffer(msg, parent_turn_number, state)
          state[:turns]
        end

        private def process_chunk(chat_id, msg, chunk, chunk_index, parent_turn_number, state)
          case chunk[:type]
          when "text"
            record_text_chunk(chat_id, msg, chunk, chunk_index, parent_turn_number, state)
          when "task_callback"
            handle_task_callback(chat_id, msg, chunk, chunk_index, parent_turn_number, state)
          when *INTERACTION_CHUNK_TYPES
            record_interaction_event(chat_id, msg, chunk, chunk_index, parent_turn_number)
          end
        end

        private def record_text_chunk(chat_id, msg, chunk, chunk_index, parent_turn_number, state)
          text = chunk[:text].to_s
          context = chunk[:_context]
          if context.is_a?(Hash) && context[:type] == "reasoning"
            @reasoning_events << reasoning_event(chat_id, msg, chunk, chunk_index, parent_turn_number)
            return
          end
          return if text.strip.empty?

          state[:first_buf_idx] ||= chunk_index
          state[:buffer] << text
        end

        private def handle_task_callback(chat_id, msg, chunk, chunk_index, parent_turn_number, state)
          question = callback_question(chunk)
          assistant_text = join_non_empty(state[:buffer] + [question])
          state[:buffer] = []
          buf_idx = state[:first_buf_idx] || chunk_index
          state[:first_buf_idx] = nil

          unless assistant_text.empty?
            emit_sub_turn(msg, assistant_text, parent_turn_number, state,
              chunk_index: buf_idx, turn_origin: "task_callback", is_user: false)
          end

          handle_callback_result(chat_id, msg, chunk_index:, parent_turn_number:,
            result: chunk[:result], question:, state:)
        end

        private def handle_callback_result(chat_id, msg, state:, **meta)
          result = meta[:result].is_a?(Hash) ? meta[:result] : {}
          status = result[:status].to_s
          reply = join_callback_value(result[:value])

          if status == "submitted" && !reply.empty?
            emit_sub_turn(msg, reply, meta[:parent_turn_number], state,
              chunk_index: meta[:chunk_index], turn_origin: "task_callback", is_user: true)
          else
            @interaction_events << canceled_callback_event(
              chat_id, msg, meta[:chunk_index], meta[:parent_turn_number], meta[:question],
              status.empty? ? "canceled" : status
            )
          end
        end

        private def flush_buffer(msg, parent_turn_number, state)
          text = join_non_empty(state[:buffer])
          state[:buffer] = []
          return if text.empty?

          chunk_index = state[:first_buf_idx] || 0
          state[:first_buf_idx] = nil
          if state[:has_callback]
            emit_sub_turn(msg, text, parent_turn_number, state,
              chunk_index:, turn_origin: "message", is_user: msg[:role] == "user")
          else
            state[:turns] << turn_hash(msg, text, display_turn_id: parent_turn_number.to_s,
              chunk_index:, turn_origin: "message", timestamp_inherited: false)
          end
        end

        private def emit_sub_turn(msg, text, parent_turn_number, state, **opts)
          state[:sub_idx] += 1
          is_user = opts.fetch(:is_user)
          display_turn_id = "#{parent_turn_number}.#{state[:sub_idx]}"
          state[:turns] << {
            name: is_user ? "User" : "Mistral",
            is_user:,
            send_date: msg[:createdAt],
            mes: text,
            display_turn_id:,
            parent_msg_id: msg[:id],
            chunk_index: opts.fetch(:chunk_index),
            turn_origin: opts.fetch(:turn_origin),
            timestamp_inherited: true,
          }
        end

        private def turn_hash(msg, text, display_turn_id:, chunk_index:, turn_origin:, timestamp_inherited:)
          is_user = msg[:role] == "user"
          {
            name: is_user ? "User" : "Mistral",
            is_user:,
            send_date: msg[:createdAt],
            mes: text,
            display_turn_id:,
            parent_msg_id: msg[:id],
            chunk_index:,
            turn_origin:,
            timestamp_inherited:,
          }
        end

        private def reasoning_event(chat_id, msg, chunk, chunk_index, parent_turn_number)
          context = chunk[:_context] || {}
          {
            "conversation_id" => chat_id,
            "parent_msg_id" => msg[:id],
            "parent_turn_number" => parent_turn_number,
            "chunk_index" => chunk_index,
            "context_id" => context[:contextId],
            "start_time" => context[:startTime],
            "end_time" => context[:endTime],
            "timestamp" => msg[:createdAt],
            "text" => chunk[:text].to_s,
            "unmeasured" => true,
          }
        end

        private def canceled_callback_event(chat_id, msg, chunk_index, parent_turn_number, question, status)
          {
            "conversation_id" => chat_id,
            "event_type" => "task_callback",
            "speaker" => "User",
            "status" => status,
            "parent_msg_id" => msg[:id],
            "parent_turn_number" => parent_turn_number,
            "chunk_index" => chunk_index,
            "question" => question,
            "timestamp" => msg[:createdAt],
            "metrics" => nil,
            "unmeasured" => true,
          }
        end

        private def record_interaction_event(chat_id, msg, chunk, chunk_index, parent_turn_number)
          @interaction_events << {
            "conversation_id" => chat_id,
            "event_type" => chunk[:type],
            "parent_msg_id" => msg[:id],
            "parent_turn_number" => parent_turn_number,
            "chunk_index" => chunk_index,
            "timestamp" => msg[:createdAt],
            "metrics" => nil,
            "unmeasured" => true,
          }
        end

        private def callback_question(chunk)
          questions = chunk.dig(:input, :questions)
          return "" unless questions.is_a?(Array)

          questions.filter_map { |item| item.is_a?(Hash) ? item[:question] : nil }.join("\n")
        end

        private def join_callback_value(value)
          case value
          when Array then join_non_empty(value.map(&:to_s))
          when String then value.strip
          else ""
          end
        end

        private def join_non_empty(parts)
          parts.map { |part| part.to_s.strip }.reject(&:empty?).join("\n\n")
        end

        private def build_unit(chat_id, turn)
          display_turn_id = turn[:display_turn_id]
          Types::Unit.new(
            section_id: "#{chat_id}#turn-#{display_turn_id}",
            text: turn[:mes],
            speaker: turn[:name],
            document_key: chat_id,
            source_path: @ref.path_hint,
            is_user: turn[:is_user],
            sent_at: parse_sent_at(turn[:send_date]),
            metadata: {
              "conversation_id" => chat_id,
              "display_turn_id" => display_turn_id,
              "parent_msg_id" => turn[:parent_msg_id],
              "chunk_index" => turn[:chunk_index],
              "turn_origin" => turn[:turn_origin],
              "timestamp_inherited" => turn[:timestamp_inherited],
            }.compact
          )
        end

        private def parse_sent_at(send_date)
          send_date ? Time.parse(send_date.to_s) : nil
        rescue ArgumentError
          nil
        end
      end
      # rubocop:enable Metrics/ClassLength
    end
  end
end
