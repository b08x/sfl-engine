# frozen_string_literal: true

require "csv"
require "time"

module SFL
  module Core
    module Loaders
      # Parses Dialpad transcript CSV exports ("time","name","content") into
      # Types::Unit turns. Consecutive non-blank rows sharing the same
      # normalized speaker merge into a single turn (#turn-<index>), while
      # preserving per-row timestamps and applying the injected PII scrubber.
      class DialpadTranscriptSource # rubocop:disable Metrics/ClassLength -- includes 11-entry TIMEZONE_OFFSETS literal
        include Core::Ports::Loader

        REQUIRED_HEADERS = %w[time name content].freeze
        UTF8_BOM = "\xEF\xBB\xBF"
        DEFAULT_SCRUBBER = LightPiiScrubber.new.freeze

        TIMEZONE_OFFSETS = {
          "UTC" => "+00:00",
          "GMT" => "+00:00",
          "Z" => "+00:00",
          "EST" => "-05:00",
          "EDT" => "-04:00",
          "CST" => "-06:00",
          "CDT" => "-05:00",
          "MST" => "-07:00",
          "MDT" => "-06:00",
          "PST" => "-08:00",
          "PDT" => "-07:00",
        }.freeze

        TIMESTAMP_PATTERN = /\A(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?\s+(Z|[A-Z]+|[+-]\d{2}:?\d{2})\z/
        OFFSET_PATTERN = /\A([+-])(\d{2}):?(\d{2})\z/

        Row = Data.define(:time, :speaker, :text)

        # @param ref [SFL::Core::Refs::FileRef] a .csv ref holding a Dialpad transcript
        # @param file_id [String, nil] section id prefix; defaults to FileId.call(ref)
        # @param scrubber [#call] callable applied to speaker names and row content
        def initialize(ref, file_id: nil, scrubber: DEFAULT_SCRUBBER)
          @ref = ref
          @file_id = file_id || FileId.call(ref)
          @scrubber = scrubber
        end

        # @yield [Types::Unit] one merged turn per consecutive same-speaker run
        # @return [Enumerator] when no block is given
        def each_unit
          return to_enum(:each_unit) unless block_given?

          validate_extension!
          rows = parse_rows
          raise Loaders::Error, "No transcript rows in #{file_label}" if rows.empty?

          merge_runs(rows).each_with_index { |run, index| yield build_unit(run, index) }
        end

        # Optional Analysis::Engine hooks.
        def review_entry(unit:, clauses:) = nil # rubocop:disable Lint/UnusedMethodArgument -- shared loader contract
        def extra_metadata(_turns) = {}

        private def validate_extension!
          path_hint = @ref.path_hint
          ext = (path_hint.nil? || path_hint.empty?) ? @ref.extension.to_s : File.extname(path_hint)
          return if ext.casecmp(".csv").zero?

          raise Loaders::Error, "Unsupported Dialpad transcript format #{file_label}: expected a .csv file"
        end

        private def parse_rows
          table = parse_csv
          validate_headers!(table)
          table.filter_map { |row| build_row(row) }
        end

        private def merge_runs(rows) = rows.chunk_while { |prev, curr| prev.speaker == curr.speaker }.to_a

        private def build_unit(run, index)
          first = run.first
          timestamps = run.map { |row| row.time.iso8601 }
          Types::Unit.new(
            section_id: "#{@file_id}#turn-#{index}",
            document_key: @ref.path_hint || @file_id,
            source_path: @ref.path_hint,
            text: run.map(&:text).join(" "),
            speaker: first.speaker,
            is_user: nil,
            sent_at: first.time,
            metadata: {
              "file_id" => @file_id,
              "end_at" => timestamps.last,
              "row_count" => run.size,
              "row_timestamps" => timestamps,
            }
          )
        end

        private def parse_csv
          content = @ref.read.delete_prefix(UTF8_BOM)
          ::CSV.parse(content, headers: true)
        rescue ::CSV::MalformedCSVError => e
          raise Loaders::Error, "Malformed CSV in #{file_label}: #{e.message}"
        end

        private def validate_headers!(table)
          missing = REQUIRED_HEADERS - Array(table.headers).compact
          return if missing.empty?

          raise Loaders::Error, "Missing required headers (#{missing.join(', ')}) in #{file_label}"
        end

        private def build_row(row)
          content = row["content"].to_s.strip
          return nil if content.empty?

          Row.new(
            time: parse_timestamp(row["time"]),
            speaker: normalize_speaker(row["name"]),
            text: @scrubber.call(content)
          )
        end

        private def normalize_speaker(raw)
          name = raw.to_s.strip
          name.empty? ? nil : @scrubber.call(name)
        end

        private def parse_timestamp(raw)
          match = TIMESTAMP_PATTERN.match(raw.to_s.strip)
          raise Loaders::Error, "Unparseable timestamp #{raw.inspect} in #{file_label}" unless match

          year, month, day, hour, min, sec, frac, zone = match.captures
          seconds = frac ? sec.to_i + Rational(frac.to_i, 10 ** frac.length) : sec.to_i
          time = Time.new(year.to_i, month.to_i, day.to_i, hour.to_i, min.to_i, seconds, resolve_offset(zone, raw))
          unless time.year == year.to_i && time.month == month.to_i && time.day == day.to_i
            raise Loaders::Error, "Invalid timestamp #{raw.inspect} in #{file_label}: invalid calendar date"
          end

          time
        rescue ArgumentError => e
          raise Loaders::Error, "Invalid timestamp #{raw.inspect} in #{file_label}: #{e.message}"
        end

        private def resolve_offset(zone, raw)
          if (offset_match = OFFSET_PATTERN.match(zone))
            sign, hours, minutes = offset_match.captures
            return "#{sign}#{hours}:#{minutes}"
          end

          TIMEZONE_OFFSETS.fetch(zone) do
            raise Loaders::Error, "Unknown or ambiguous timezone #{zone.inspect} in timestamp #{raw.inspect} (#{file_label})"
          end
        end

        private def file_label = @ref.path_hint || "#{@ref.name}#{@ref.extension}"
      end
    end
  end
end
