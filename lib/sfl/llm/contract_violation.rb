# frozen_string_literal: true

module SFL
  module LLM
    # Raised when an LLM response fails JSON parsing or JSON Schema validation
    # against a Schematist contract. Carries structured error entries keyed by
    # JSON pointer alongside the raw content returned by the provider.
    #
    # Lives in its own file because Zeitwerk maps one constant to one file.
    class ContractViolation < Error
      ENTRY_KEYS = %i[data_pointer schema_pointer type detail].freeze

      attr_reader :errors, :raw_content

      # @param errors [Array<Hash>] entries with :data_pointer, :schema_pointer, :type, :detail
      # @param raw_content [String, Object, nil] raw provider response content
      # @param message [String, nil] optional explicit message override
      def initialize(errors:, raw_content: nil, message: nil)
        @errors = normalize_errors(errors)
        @raw_content = raw_content
        super(message || format_message)
      end

      private def normalize_errors(entries)
        Array(entries).map do |entry|
          ENTRY_KEYS.to_h { |key| [key, entry.fetch(key) { entry[key.to_s] }] }.freeze
        end.freeze
      end

      private def format_message
        return "LLM response violated contract (no details provided)" if @errors.empty?

        lines = @errors.map { |entry| format_entry(entry) }
        "LLM response violated contract: #{lines.join('; ')}"
      end

      private def format_entry(entry)
        pointer = entry[:data_pointer].to_s
        pointer = "/" if pointer.empty?

        label = entry[:type] ? "#{pointer} (#{entry[:type]})" : pointer
        detail = entry[:detail]
        (detail && !detail.to_s.empty?) ? "#{label}: #{detail}" : label
      end
    end
  end
end
