# frozen_string_literal: true

module SFL
  module CLI
    module Setup
      # Portable adapter that translates Sway/Kitty theme files
      # (`kitty-theme.conf` and optional `meta.env`) into semantic color roles
      # and an ANSI 24-bit truecolor formatter.
      #
      # Intentionally uses Ruby stdlib/core only with zero coupling to
      # application state, prompt libraries, or environment variables.
      class SwayTheme
        KITTY_THEME_FILE = "kitty-theme.conf"
        META_ENV_FILE = "meta.env"
        HEX_COLOR_PATTERN = /\A#([0-9a-fA-F]{6})\z/
        COLOR_SCHEME_PATTERN = /\ACOLOR_SCHEME=(?:"([^"]*)"|'([^']*)'|([^\s#]+))/
        RESET_SEQUENCE = "\e[0m"
        EMPTY_ROLES = {}.freeze

        # Maps each semantic role to ordered candidate keys in kitty-theme.conf.
        SEMANTIC_ROLE_SOURCES = {
          accent: %w[url_color color4],
          ok: %w[color2],
          warn: %w[color3],
          error: %w[color1],
          muted: %w[color8],
          fg: %w[foreground],
          bg: %w[background],
        }.freeze

        Palette = Data.define(:name, :color_scheme, :roles, :colors)

        attr_reader :themes_dir, :palette

        def self.available_themes(themes_dir:)
          new(themes_dir:).available_themes
        end

        def self.load(theme, themes_dir:, no_color: false, enabled: true)
          new(themes_dir:, theme:, no_color:, enabled:)
        end

        def initialize(themes_dir: nil, theme: nil, no_color: false, enabled: true)
          @themes_dir = themes_dir
          @no_color = no_color ? true : false
          @enabled = enabled ? true : false
          @palette = theme ? load_palette(theme.to_s) : nil
        end

        def available_themes
          return [] unless themes_dir && File.directory?(themes_dir)

          Dir.children(themes_dir).select { |entry| theme_dir?(entry) }.sort
        end

        def enabled? = @enabled && !@no_color

        def color_scheme = palette&.color_scheme

        def roles = palette ? palette.roles : EMPTY_ROLES

        def color_for(role) = palette ? roles[role.to_sym] : nil

        def colorize(text, role)
          plain = text.to_s
          return plain unless enabled?

          hex = color_for(role)
          rgb = hex_to_rgb(hex)
          return plain unless rgb

          red, green, blue = rgb
          "\e[38;2;#{red};#{green};#{blue}m#{plain}#{RESET_SEQUENCE}"
        end

        # Altitude 2: loading, parsing, and semantic mapping stages.

        private def load_palette(theme)
          return nil unless themes_dir && safe_theme_name?(theme)

          theme_path = File.join(themes_dir, theme)
          kitty_path = File.join(theme_path, KITTY_THEME_FILE)
          return nil unless File.file?(kitty_path)

          colors = parse_kitty_theme(kitty_path)
          scheme = parse_meta_env(File.join(theme_path, META_ENV_FILE))

          Palette.new(name: theme, color_scheme: scheme, roles: map_roles(colors), colors:)
        end

        private def parse_kitty_theme(path)
          colors = {}

          File.foreach(path) do |raw_line|
            line = raw_line.strip
            next if line.empty? || line.start_with?("#")

            key, value = line.split(/\s+/, 2)
            next unless key && value && valid_hex?(value)

            colors[key] = value.downcase
          end

          colors.freeze
        end

        private def parse_meta_env(path)
          return nil unless File.file?(path)

          File.foreach(path) do |raw_line|
            match = COLOR_SCHEME_PATTERN.match(raw_line.strip)
            next unless match

            value = match[1] || match[2] || match[3]
            return value unless value.nil? || value.empty?
          end

          nil
        end

        private def map_roles(colors)
          SEMANTIC_ROLE_SOURCES.each_with_object({}) do |(role, candidates), mapped|
            hex = candidates.filter_map { |key| colors[key] }.first
            mapped[role] = hex if hex
          end.freeze
        end

        # Altitude 3: validation and conversion helpers.

        private def theme_dir?(entry)
          File.file?(File.join(themes_dir, entry, KITTY_THEME_FILE))
        end

        private def safe_theme_name?(name)
          !name.empty? && name != "." && name != ".." && File.basename(name) == name
        end

        private def valid_hex?(value) = HEX_COLOR_PATTERN.match?(value)

        private def hex_to_rgb(hex)
          match = hex.is_a?(String) && HEX_COLOR_PATTERN.match(hex)
          return nil unless match

          digits = match[1]
          [digits[0, 2].to_i(16), digits[2, 2].to_i(16), digits[4, 2].to_i(16)]
        end
      end
    end
  end
end
