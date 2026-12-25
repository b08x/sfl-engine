# frozen_string_literal: true

module SFL
  module Core
    module Ports
      # Fans #instrument out across multiple Core::Ports::Instrumenter adapters
      # by nesting their blocks around a single execution of the caller's block.
      # Keeps core/ free of any direct OpenTelemetry dependency.
      class CompositeInstrumenter
        include Ports::Instrumenter

        attr_reader :instrumenters

        # @param instrumenters [Array<Core::Ports::Instrumenter>]
        def initialize(*instrumenters)
          @instrumenters = instrumenters.flatten.compact.freeze
        end

        # @param name [String]
        # @param payload [Hash]
        # @yield the instrumented call (executed exactly once)
        # @return [Object] the block's return value
        def instrument(name, payload = {}, &)
          wrap(0, name, payload, &)
        end

        private def wrap(index, name, payload, &)
          return yield if index >= @instrumenters.size

          @instrumenters[index].instrument(name, payload) do
            wrap(index + 1, name, payload, &)
          end
        end
      end
    end
  end
end
