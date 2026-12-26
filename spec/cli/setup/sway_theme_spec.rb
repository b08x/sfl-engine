# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe SFL::CLI::Setup::SwayTheme do
  let(:nord_kitty) do
    <<~CONF
      # Nord sample theme
      background #2e3440
      foreground #e5e9f0

      color0 #3b4252
      color1 #bf616a
      color2 #a3be8c
      color3 #ebcb8b
      color4 #81a1c1
      color5 #b48ead
      color6 #88c0d0
      color7 #e5e9f0
      color8 #4c566a
      color9 #bf616a
      color10 #a3be8c
      color11 #ebcb8b
      color12 #81a1c1
      color13 #b48ead
      color14 #8fbcbb
      color15 #eceff4
      selection_foreground #e5e9f0
      selection_background #434c5e
      url_color #88c0d0
    CONF
  end

  def write_theme(dir, name, kitty_content:, meta_content: nil)
    theme_dir = File.join(dir, name)
    FileUtils.mkdir_p(theme_dir)
    File.write(File.join(theme_dir, "kitty-theme.conf"), kitty_content) if kitty_content
    File.write(File.join(theme_dir, "meta.env"), meta_content) if meta_content
  end

  describe ".available_themes" do
    it "lists subdirectories containing kitty-theme.conf sorted alphabetically" do
      Dir.mktmpdir do |dir|
        write_theme(dir, "zenburn", kitty_content: nord_kitty)
        write_theme(dir, "alpha", kitty_content: nord_kitty)
        FileUtils.mkdir_p(File.join(dir, "incomplete"))
        File.write(File.join(dir, "stray-file.txt"), "ignored")

        expect(described_class.available_themes(themes_dir: dir)).to eq(%w[alpha zenburn])
      end
    end

    it "returns an empty array without raising when themes_dir is missing or nil" do
      expect(described_class.available_themes(themes_dir: "/nonexistent/sway-themes-path")).to eq([])
      expect(described_class.available_themes(themes_dir: nil)).to eq([])
    end
  end

  describe "parsing and semantic role mapping" do
    it "parses hex colors, optional COLOR_SCHEME, and maps all semantic roles" do
      Dir.mktmpdir do |dir|
        write_theme(dir, "nord", kitty_content: nord_kitty, meta_content: "COLOR_SCHEME=\"prefer-dark\"\nTERM_FONT=\"JetBrains Mono\"\n")
        adapter = described_class.load("nord", themes_dir: dir)

        expect(adapter.color_scheme).to eq("prefer-dark")
        expect(adapter.palette.name).to eq("nord")
        expect(adapter.roles).to eq(
          accent: "#88c0d0",
          ok: "#a3be8c",
          warn: "#ebcb8b",
          error: "#bf616a",
          muted: "#4c566a",
          fg: "#e5e9f0",
          bg: "#2e3440"
        )
        expect(adapter.palette.colors["selection_background"]).to eq("#434c5e")
      end
    end

    it "falls back to color4 for accent when url_color is absent" do
      Dir.mktmpdir do |dir|
        kitty = <<~CONF
          background #1e1e2e
          foreground #cdd6f4
          color1 #f38ba8
          color2 #a6e3a1
          color3 #f9e2af
          color4 #89b4fa
          color8 #585b70
        CONF
        write_theme(dir, "mocha", kitty_content: kitty)

        adapter = described_class.new(themes_dir: dir, theme: "mocha")

        expect(adapter.color_scheme).to be_nil
        expect(adapter.color_for(:accent)).to eq("#89b4fa")
      end
    end

    it "gracefully ignores malformed or missing hex entries" do
      Dir.mktmpdir do |dir|
        kitty = <<~CONF
          background not-a-color
          foreground #GGGGGG
          color1 #123
          color2 #A3BE8C
          color3
          url_color #88C0D0
        CONF
        write_theme(dir, "partial", kitty_content: kitty)

        adapter = described_class.new(themes_dir: dir, theme: "partial")

        expect(adapter.color_for(:bg)).to be_nil
        expect(adapter.color_for(:fg)).to be_nil
        expect(adapter.color_for(:error)).to be_nil
        expect(adapter.color_for(:warn)).to be_nil
        expect(adapter.color_for(:ok)).to eq("#a3be8c")
        expect(adapter.color_for(:accent)).to eq("#88c0d0")
        expect(adapter.colorize("plain", :error)).to eq("plain")
        expect(adapter.colorize("ok!", :ok)).to eq("\e[38;2;163;190;140mok!\e[0m")
      end
    end

    it "supports prefer-light and unquoted COLOR_SCHEME values" do
      Dir.mktmpdir do |dir|
        write_theme(dir, "latte", kitty_content: nord_kitty, meta_content: "COLOR_SCHEME=prefer-light\n")

        adapter = described_class.new(themes_dir: dir, theme: "latte")

        expect(adapter.color_scheme).to eq("prefer-light")
      end
    end

    it "returns nil palette and empty roles for missing or traversal theme names" do
      Dir.mktmpdir do |dir|
        write_theme(dir, "nord", kitty_content: nord_kitty)

        missing = described_class.new(themes_dir: dir, theme: "does-not-exist")
        traversal = described_class.new(themes_dir: dir, theme: "../etc")

        expect(missing.palette).to be_nil
        expect(missing.roles).to eq({})
        expect(missing.colorize("hello", :accent)).to eq("hello")
        expect(traversal.palette).to be_nil
      end
    end
  end

  describe "#colorize" do
    it "wraps text in ANSI 24-bit truecolor escape sequences when enabled" do
      Dir.mktmpdir do |dir|
        write_theme(dir, "nord", kitty_content: nord_kitty)
        adapter = described_class.new(themes_dir: dir, theme: "nord", enabled: true, no_color: false)

        expect(adapter.enabled?).to be(true)
        expect(adapter.colorize("ready", :ok)).to eq("\e[38;2;163;190;140mready\e[0m")
        expect(adapter.colorize("accent", :accent)).to eq("\e[38;2;136;192;208maccent\e[0m")
      end
    end

    it "passes text through unmodified when enabled: false or no_color: true" do
      Dir.mktmpdir do |dir|
        write_theme(dir, "nord", kitty_content: nord_kitty)
        disabled = described_class.new(themes_dir: dir, theme: "nord", enabled: false)
        no_color = described_class.new(themes_dir: dir, theme: "nord", no_color: true)

        expect(disabled.enabled?).to be(false)
        expect(disabled.colorize("plain", :accent)).to eq("plain")
        expect(no_color.enabled?).to be(false)
        expect(no_color.colorize("plain", :error)).to eq("plain")
      end
    end

    it "passes text through unmodified when no theme is selected or role is unknown" do
      Dir.mktmpdir do |dir|
        write_theme(dir, "nord", kitty_content: nord_kitty)
        unselected = described_class.new(themes_dir: dir)
        selected = described_class.new(themes_dir: dir, theme: "nord")

        expect(unselected.colorize("hello", :ok)).to eq("hello")
        expect(selected.colorize("hello", :unknown)).to eq("hello")
      end
    end
  end

  describe "portability" do
    it "has no coupling to SFL::Boot, TTY::Prompt, Pastel, or ENV" do
      source = File.read(File.expand_path("../../../lib/sfl/cli/setup/sway_theme.rb", __dir__))

      expect(source).not_to match(/\brequire\b/)
      expect(source).not_to match(/SFL::Boot|TTY::Prompt|Pastel/)
      expect(source).not_to match(/\bENV\b/)
    end
  end
end
