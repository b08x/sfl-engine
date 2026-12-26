# frozen_string_literal: true

require "pastel"

module SFL
  module CLI
    module Setup
      # Terminal presenter for the setup wizard.
      # Uses an optional SwayTheme for 24-bit truecolor styling, falls back to
      # Pastel when enabled without a theme, and emits plain text with zero ANSI
      # escape codes when disabled.
      class Presenter
        ROLE_FALLBACKS = { accent: :cyan, ok: :green, warn: :yellow, error: :red, muted: :bright_black }.freeze
        PREVIEW_ROLES = %i[accent ok warn error muted fg bg].freeze
        TABLE_HEADERS = %w[Task Provider Model Params].freeze
        SWATCH_GLYPH = "██"
        PLAIN_SWATCH = "[--]"

        attr_reader :theme

        def initialize(output: $stdout, enabled: nil, theme: nil, pastel: nil)
          @enabled = enabled.nil? ? tty?(output) : (enabled != false)
          @theme = theme
          @pastel_client = pastel
        end

        def enabled? = @enabled

        def banner(title:, subtitle: nil)
          lines = [colorize("== #{title} ==", :accent), colorize("-" * (title.to_s.length + 6), :muted)]
          lines << colorize(subtitle, :muted) if subtitle && !subtitle.to_s.empty?
          lines.join("\n")
        end

        def section(title) = colorize("▸ #{title}", :accent)
        def status(label, value, role: :ok) = "  #{label}: #{colorize(value, role)}"
        def ok(message) = colorize("✓ #{message}", :ok)
        def warn(message) = colorize("! #{message}", :warn)
        def error(message) = colorize("✗ #{message}", :error)
        def hint(message) = colorize(message, :muted)

        def secret_status(name, configured:)
          present = configured && !configured.to_s.strip.empty?
          status(name, present ? "configured" : "unset", role: present ? :ok : :muted)
        end

        def task_table(rows)
          normalized = normalize_rows(rows)
          widths = TABLE_HEADERS.each_index.map do |i|
            ([TABLE_HEADERS[i].length] + normalized.map { |row| row[i].length }).max
          end
          rule = colorize(widths.map { |width| "-" * width }.join("  "), :muted)
          [format_row(TABLE_HEADERS, widths, role: :accent), rule, *normalized.map { |row| format_row(row, widths) }]
            .join("\n")
        end

        def theme_preview(active_theme = @theme)
          name = active_theme&.palette&.name || "default (pastel)"
          scheme = active_theme&.color_scheme
          title = scheme ? "#{name} (#{scheme})" : name
          [banner(title: "Theme Preview: #{title}"), *PREVIEW_ROLES.map { |role| format_swatch(role, active_theme) }]
            .join("\n")
        end

        def colorize(text, role)
          plain = text.to_s
          return plain unless enabled?

          colorize_with_theme(plain, role, @theme) || colorize_with_pastel(plain, role)
        end

        # Altitude 2: color delegation, table shaping, and swatch rendering.

        private def colorize_with_theme(text, role, active_theme)
          return nil unless active_theme&.enabled? && active_theme.color_for(role)

          active_theme.colorize(text, role)
        end

        private def colorize_with_pastel(text, role)
          style = ROLE_FALLBACKS[role.to_sym]
          style ? pastel_client.decorate(text, style) : text
        end

        private def normalize_rows(rows)
          source = rows.is_a?(Hash) ? rows.to_a : rows
          source.map { |item| extract_row(item) }
        end

        private def extract_row(item)
          task, entry = item.is_a?(Array) ? item : [fetch_raw(item, :task), item]
          entry_hash = entry.is_a?(Hash) ? entry : {}
          [
            task.to_s.strip.empty? ? "-" : task.to_s.strip,
            fetch_field(entry_hash, :provider, "-"),
            fetch_field(entry_hash, :model, "-"),
            format_params(fetch_raw(entry_hash, :params)),
          ]
        end

        private def format_row(cells, widths, role: nil)
          padded = cells.each_with_index.map { |cell, index| cell.ljust(widths[index]) }.join("  ")
          role ? colorize(padded, role) : padded
        end

        private def format_swatch(role, active_theme)
          swatch = enabled? ? (colorize_with_theme(SWATCH_GLYPH, role, active_theme) || colorize_with_pastel(SWATCH_GLYPH, role)) : PLAIN_SWATCH
          detail = active_theme&.color_for(role) || "fallback"
          "  #{swatch} #{role.to_s.ljust(8)} #{colorize(detail, :muted)}"
        end

        # Altitude 3: leaf utilities.

        private def tty?(stream) = stream.respond_to?(:tty?) && stream.tty?
        private def pastel_client = @pastel_client ||= Pastel.new(enabled: true)
        private def fetch_raw(hash, key) = hash.key?(key) ? hash[key] : hash[key.to_s]

        private def fetch_field(hash, key, fallback)
          text = fetch_raw(hash, key).to_s.strip
          text.empty? ? fallback : text
        end

        private def format_params(params)
          return "-" if params.nil?
          return params.strip.empty? ? "-" : params.strip if params.is_a?(String)
          return "-" unless params.is_a?(Hash) && !params.empty?

          params.map { |key, value| "#{key}=#{value}" }.join(", ")
        end
      end
    end
  end
end
