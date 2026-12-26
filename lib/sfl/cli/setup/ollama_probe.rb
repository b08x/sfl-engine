# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module SFL
  module CLI
    module Setup
      # Adapter wrapping Net::HTTP behind an injectable `http_get:` seam to
      # probe an Ollama server's `/api/tags` endpoint without raising or
      # blocking wizard completion.
      class OllamaProbe
        DEFAULT_TIMEOUT = 2
        TAGS_PATH = "/api/tags"
        ALLOWED_SCHEMES = %w[http https].freeze

        Result = Data.define(:ok, :models, :error, :url) do
          def ok? = ok

          def failure? = !ok
        end

        attr_reader :timeout

        def initialize(http_get: nil, timeout: DEFAULT_TIMEOUT)
          @timeout = timeout
          @http_get = http_get || method(:default_http_get)
        end

        def probe(base_url)
          tags_uri = build_tags_uri(base_url)
          return tags_uri if tags_uri.is_a?(Result)

          response = fetch_tags(tags_uri)
          return response if response.is_a?(Result)

          parse_response(response, tags_uri)
        end

        # Altitude 2: URI validation, HTTP fetch, and JSON parsing stages.

        private def build_tags_uri(base_url)
          raw = base_url.to_s.strip
          return failure("Ollama URL is blank", url: raw) if raw.empty?

          uri = parse_uri(raw)
          return uri if uri.is_a?(Result)

          return failure("Unsupported Ollama URL scheme: #{uri.scheme.inspect}", url: raw) unless valid_http_uri?(uri)

          append_tags_path(uri)
        end

        private def parse_uri(raw)
          URI.parse(raw)
        rescue URI::InvalidURIError => e
          failure("Invalid Ollama URL: #{e.message}", url: raw)
        end

        private def fetch_tags(tags_uri)
          @http_get.call(tags_uri, timeout: @timeout)
        rescue => e
          failure("Ollama request failed: #{e.class}: #{e.message}", url: tags_uri.to_s)
        end

        private def parse_response(response, tags_uri)
          status = response.code.to_i
          return failure("Ollama returned HTTP #{status}", url: tags_uri.to_s) unless status == 200

          payload = parse_json(response.body, tags_uri)
          return payload if payload.is_a?(Result)

          extract_models(payload, tags_uri)
        end

        # Altitude 3: validation, path composition, and model extraction helpers.

        private def valid_http_uri?(uri)
          ALLOWED_SCHEMES.include?(uri.scheme&.downcase) && !uri.host.nil? && !uri.host.empty?
        end

        private def append_tags_path(uri)
          tagged = uri.dup
          base_path = tagged.path.to_s.sub(%r{/+\z}, "")
          tagged.path = "#{base_path}#{TAGS_PATH}"
          tagged
        end

        private def parse_json(body, tags_uri)
          JSON.parse(body.to_s)
        rescue JSON::ParserError => e
          failure("Invalid JSON from Ollama: #{e.message}", url: tags_uri.to_s)
        end

        private def extract_models(payload, tags_uri)
          entries = payload.is_a?(Hash) ? payload["models"] : nil
          return failure("Unexpected Ollama response: missing models list", url: tags_uri.to_s) unless entries.is_a?(Array)

          models = entries.filter_map { |entry| model_name(entry) }.sort
          Result.new(ok: true, models:, error: nil, url: tags_uri.to_s)
        end

        private def model_name(entry)
          return nil unless entry.is_a?(Hash)

          name = entry["name"]
          (name.is_a?(String) && !name.empty?) ? name : nil
        end

        private def default_http_get(uri, timeout:)
          Net::HTTP.start(
            uri.host,
            uri.port,
            use_ssl: uri.scheme.downcase == "https",
            open_timeout: timeout,
            read_timeout: timeout
          ) do |http|
            http.request(Net::HTTP::Get.new(uri.request_uri))
          end
        end

        private def failure(error, url:)
          Result.new(ok: false, models: [], error:, url:)
        end
      end
    end
  end
end
