# frozen_string_literal: true

module SFL
  module CLI
    module Setup
      # Line-preserving adapter for reading and updating .env files.
      # Preserves comments, blank lines, and unmanaged variables verbatim.
      # Writes directly via File.write (no Tempfile+rename, no .bak backups).
      class EnvFile
        LEGACY_PREFIX = /\ASFL_TASK_/
        ASSIGNMENT_PATTERN = /\A(?<prefix>\s*(?:export\s+)?)(?<key>[A-Za-z_][A-Za-z0-9_]*)\s*=(?<raw>.*)\z/
        DOUBLE_ESCAPE_MAP = { "\\\"" => "\"", "\\\\" => "\\", "\\n" => "\n", "\\r" => "\r", "\\t" => "\t" }.freeze
        DOUBLE_ESCAPE_PATTERN = /\\["\\nrt]/
        NEEDS_QUOTING_PATTERN = /[\s#"'\\$]/

        MANAGED_KEYS = [
          "DATABASE_URL",
          *SFL::Boot::REQUIRED_KEY_ENV_BY_PROVIDER.values,
          "OLLAMA_BASE_URL",
          "SPACY_MODEL",
          "SFL_MODELS_CONFIG",
          "SFL_LOG_TARGET",
          "SFL_LOG_LEVEL",
          "LANGFUSE_HOST",
          "LANGFUSE_PUBLIC_KEY",
          "LANGFUSE_SECRET_KEY",
        ].freeze

        attr_reader :path

        def initialize(path)
          @path = path.to_s
        end

        def exists? = File.exist?(@path)

        # Returns a Hash of managed keys present in the file mapped to their unquoted values.
        def values
          read_lines.each_with_object({}) do |line, parsed|
            match = parse_assignment(line)
            parsed[match[:key]] = unquote(match[:raw]) if match && MANAGED_KEYS.include?(match[:key])
          end
        end

        # Returns unique variable names matching LEGACY_PREFIX, in file order.
        def legacy_keys
          read_lines.filter_map { |line| parse_assignment(line)&.[](:key) }.grep(LEGACY_PREFIX).uniq
        end

        # Returns raw assignment lines (without trailing newline) matching LEGACY_PREFIX.
        def legacy_lines
          read_lines.filter_map { |line| line.chomp if parse_assignment(line)&.[](:key)&.match?(LEGACY_PREFIX) }
        end

        # Merges updates into the .env file in place and appends new keys.
        # Returns true when the file was created or modified, false when unchanged.
        # rubocop:disable-next Naming/PredicateMethod -- write performs persistence and reports whether it wrote
        def write(updates, remove_legacy: false)
          normalized = normalize_updates(updates)
          existing_content = exists? ? File.read(@path) : nil
          new_content = render_updated_content(existing_content, normalized, remove_legacy:)
          return false if existing_content == new_content

          persist(new_content, creating: existing_content.nil?)
          true
        end

        # Altitude 2: file reading, update rendering, and persistence stages
        private def read_lines = exists? ? File.read(@path).lines : []

        private def render_updated_content(existing_content, updates, remove_legacy:)
          lines = existing_content ? existing_content.lines : []
          updated_lines, seen_keys = transform_lines(lines, updates, remove_legacy:)
          append_missing_keys!(updated_lines, updates, seen_keys)
          updated_lines.join
        end

        private def persist(content, creating:)
          File.write(@path, content)
          File.chmod(0o600, @path) if creating
        end

        # Altitude 3: line transformation, appending, and update normalization
        private def transform_lines(lines, updates, remove_legacy:)
          seen_keys = []
          transformed = lines.filter_map do |line|
            match = parse_assignment(line)
            next line unless match

            key = match[:key]
            next nil if remove_legacy && key.match?(LEGACY_PREFIX)
            next line unless updates.key?(key)

            seen_keys << key
            format_line(match[:prefix], key, updates.fetch(key), line_ending(line))
          end
          [transformed, seen_keys]
        end

        private def append_missing_keys!(lines, updates, seen_keys)
          pending = updates.except(*seen_keys)
          return if pending.empty?

          ensure_trailing_newline!(lines)
          pending.each { |key, value| lines << format_line("", key, value, "\n") }
        end

        private def normalize_updates(updates)
          updates.each_with_object({}) { |(key, value), acc| acc[key.to_s] = value.to_s unless value.nil? }
        end

        # Altitude 4: leaf parsing and formatting helpers
        private def parse_assignment(line)
          content = line.chomp
          content.lstrip.start_with?("#") ? nil : ASSIGNMENT_PATTERN.match(content)
        end

        private def unquote(raw)
          value = raw.strip
          if quoted_with?(value, '"')
            value[1..-2].gsub(DOUBLE_ESCAPE_PATTERN, DOUBLE_ESCAPE_MAP)
          elsif quoted_with?(value, "'")
            value[1..-2]
          else
            value.sub(/\s+#.*\z/, "").strip
          end
        end

        private def quoted_with?(value, quote) = value.length >= 2 && value.start_with?(quote) && value.end_with?(quote)

        private def format_line(prefix, key, value, ending) = "#{prefix}#{key}=#{format_value(value)}#{ending}"

        private def format_value(value)
          return "" if value.empty?
          return value unless value.match?(NEEDS_QUOTING_PATTERN)

          escaped = value.gsub("\\", "\\\\").gsub('"', '\"').gsub("\n", "\\n").gsub("\r", "\\r")
          %("#{escaped}")
        end

        private def line_ending(line) = line.end_with?("\r\n") ? "\r\n" : "\n"

        private def ensure_trailing_newline!(lines)
          lines[-1] = "#{lines.last}\n" unless lines.empty? || lines.last.end_with?("\n")
        end
      end
    end
  end
end
