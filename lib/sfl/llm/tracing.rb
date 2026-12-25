# frozen_string_literal: true

require "base64"
require "opentelemetry/exporter/otlp"
require "opentelemetry/sdk"

module SFL
  module LLM
    # Direct OpenTelemetry OTLP/HTTP tracing configuration targeting Langfuse's
    # /api/public/otel/v1/traces endpoint. Takes explicit credentials (zero ENV
    # reads or writes), returns an OtelInstrumenter, and exposes flush/shutdown
    # hooks with a guarded at_exit fallback.
    module Tracing
      SERVICE_NAME = "sfl-engine"
      OTLP_TRACES_PATH = "/api/public/otel/v1/traces"
      DEFAULT_TIMEOUT = 5

      # @param host [String] Langfuse base URL (e.g. "http://localhost:3000")
      # @param public_key [String] Langfuse public key
      # @param secret_key [String] Langfuse secret key
      # @param sdk [Class] injectable OpenTelemetry::SDK seam for specs
      # @param exporter_class [Class] injectable OTLP exporter seam for specs
      # @param service_name [String]
      # @param session_id [String, nil] Langfuse session ID attached to every span
      # @return [OtelInstrumenter]
      # rubocop:disable Metrics/ParameterLists -- explicit credentials, session_id, and spec DI seams
      module_function def configure(host:, public_key:, secret_key:, sdk: OpenTelemetry::SDK,
        exporter_class: OpenTelemetry::Exporter::OTLP::Exporter, service_name: SERVICE_NAME, session_id: nil
      )
        # rubocop:enable Metrics/ParameterLists
        endpoint = "#{host.to_s.chomp('/')}#{OTLP_TRACES_PATH}"
        token = Base64.strict_encode64("#{public_key}:#{secret_key}")
        exporter = exporter_class.new(
          endpoint:,
          headers: { "Authorization" => "Basic #{token}" }
        )

        sdk.configure do |config|
          config.service_name = service_name
          config.add_span_processor(OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(exporter))
        end

        @shutdown_called = false
        install_shutdown_hook!
        OtelInstrumenter.new(session_id:)
      end

      # @param timeout [Numeric] seconds
      # @return [Integer, nil]
      module_function def flush(timeout: DEFAULT_TIMEOUT)
        provider = OpenTelemetry.tracer_provider
        provider.force_flush(timeout:) if provider.respond_to?(:force_flush)
      end

      # @param timeout [Numeric] seconds
      # @return [Integer, nil]
      module_function def shutdown(timeout: DEFAULT_TIMEOUT)
        return if defined?(@shutdown_called) && @shutdown_called

        @shutdown_called = true
        provider = OpenTelemetry.tracer_provider
        provider.shutdown(timeout:) if provider.respond_to?(:shutdown)
      end

      module_function def install_shutdown_hook!
        return if defined?(@shutdown_hook_installed) && @shutdown_hook_installed

        @shutdown_hook_installed = true
        at_exit do
          shutdown
        rescue
          nil
        end
      end
      private_class_method :install_shutdown_hook!
    end
  end
end
