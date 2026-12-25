# frozen_string_literal: true

require "opentelemetry/trace"

module SFL
  module LLM
    # Adapts OpenTelemetry::Trace::Tracer to Core::Ports::Instrumenter so Pass 2
    # and synthesis spans export directly via OpenTelemetry without coupling
    # core/ to opentelemetry-*.
    class OtelInstrumenter
      include Core::Ports::Instrumenter

      TRACER_NAME = "sfl-engine"

      # @param tracer [OpenTelemetry::Trace::Tracer, nil]
      def initialize(tracer: nil)
        @tracer = tracer
      end

      # @param name [String] span name
      # @param payload [Hash] attributes (keys and non-primitive values stringified)
      # @yield the instrumented call
      # @return [Object] the block's return value
      def instrument(name, payload = {}, &)
        active_tracer.in_span(name, attributes: stringify_attributes(payload), &)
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
