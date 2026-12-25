# frozen_string_literal: true

require "opentelemetry/sdk"

module SFL
  module LLM
    # Adapts OpenTelemetry::Trace::Tracer to Core::Ports::Instrumenter so Pass 2
    # and synthesis spans export directly via OpenTelemetry without coupling
    # core/ to opentelemetry-*.
    class OtelInstrumenter
      include Core::Ports::Instrumenter

      TRACER_NAME = "sfl-engine"

      # @param tracer [OpenTelemetry::Trace::Tracer, nil]
      # @param session_id [String, nil] Langfuse session ID attached to every span
      def initialize(tracer: nil, session_id: nil)
        @tracer = tracer
        @session_id = session_id.to_s unless session_id.nil? || session_id.to_s.empty?
      end

      # @param name [String] span name
      # @param payload [Hash] attributes (keys and non-primitive values stringified)
      # @yield the instrumented call
      # @return [Object] the block's return value
      def instrument(name, payload = {})
        attrs = stringify_attributes(payload)
        attrs["langfuse.session.id"] = @session_id if @session_id && !attrs.key?("langfuse.session.id")
        active_tracer.in_span(name, attributes: attrs) do |span|
          yield
        rescue => e
          span.set_attribute("sfl.error.class", e.class.name)
          span.set_attribute("sfl.error.message", e.message.to_s)
          span.set_attribute("langfuse.observation.status_message", e.message.to_s)
          raise
        end
      end

      # Enriches the active recording OTel span with Langfuse/GenAI generation
      # attributes (model, input, output, token usage, finish reason). A no-op
      # when no recording span is active.
      def self.record_generation(provider:, model:, input:, output:, **metadata)
        span = OpenTelemetry::Trace.current_span
        return unless span&.recording?

        attrs = {
          "langfuse.observation.type" => "generation",
          "gen_ai.system" => provider.to_s,
          "gen_ai.request.model" => model.to_s,
          "langfuse.observation.model.name" => model.to_s,
          "langfuse.observation.input" => input,
          "langfuse.observation.output" => output,
        }
        attrs["sfl.wire_mode"] = metadata[:wire_mode].to_s if metadata[:wire_mode]
        attrs["gen_ai.response.finish_reasons"] = [metadata[:finish_reason].to_s] if metadata[:finish_reason]
        if (tokens = metadata[:tokens])
          attrs["gen_ai.usage.input_tokens"] = tokens.input if tokens.input
          attrs["gen_ai.usage.output_tokens"] = tokens.output if tokens.output
        end
        attrs.each { |key, value| span.set_attribute(key, value) }
      end

      private def active_tracer
        @tracer || OpenTelemetry.tracer_provider.tracer(TRACER_NAME)
      end

      private def stringify_attributes(payload)
        payload.to_h { |key, value| [key.to_s, normalize_value(value)] }
      end

      private def normalize_value(value)
        case value
        when String, Numeric, true, false then value
        when Array then value.map(&:to_s)
        else value.to_s
        end
      end
    end
  end
end
