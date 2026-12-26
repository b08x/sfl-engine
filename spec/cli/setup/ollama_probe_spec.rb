# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::CLI::Setup::OllamaProbe do
  let(:response_class) { Data.define(:code, :body) }

  describe "#probe" do
    it "returns sorted model names from a valid /api/tags JSON response" do
      captured = {}
      body = JSON.generate(models: [{ name: "qwen3:14b" }, { name: "llama3.2:3b" }, { name: "nomic-embed-text:latest" }])
      http_get = lambda do |uri, timeout:|
        captured[:uri] = uri
        captured[:timeout] = timeout
        response_class.new(code: "200", body:)
      end

      result = described_class.new(http_get:, timeout: 5).probe("http://localhost:11434/")

      expect(captured).to eq(uri: URI.parse("http://localhost:11434/api/tags"), timeout: 5)
      expect(result.ok?).to be(true)
      expect(result.failure?).to be(false)
      expect(result.error).to be_nil
      expect(result.url).to eq("http://localhost:11434/api/tags")
      expect(result.models).to eq(%w[llama3.2:3b nomic-embed-text:latest qwen3:14b])
    end

    it "preserves a base path prefix when appending /api/tags" do
      captured_uri = nil
      http_get = lambda do |uri, timeout:|
        _ = timeout
        captured_uri = uri
        response_class.new(code: "200", body: JSON.generate(models: []))
      end

      result = described_class.new(http_get:).probe("https://ollama.internal:8443/proxy/")

      expect(captured_uri.to_s).to eq("https://ollama.internal:8443/proxy/api/tags")
      expect(result.ok?).to be(true)
      expect(result.models).to eq([])
    end

    it "rejects blank or nil URLs without calling http_get" do
      called = false
      http_get = -> (_uri, timeout:) { called = timeout }
      probe = described_class.new(http_get:)

      [nil, "", "   "].each do |blank|
        result = probe.probe(blank)

        expect(result.ok?).to be(false)
        expect(result.failure?).to be(true)
        expect(result.models).to eq([])
        expect(result.error).to include("blank")
      end
      expect(called).to be(false)
    end

    it "catches URI::InvalidURIError and returns a failure result" do
      called = false
      http_get = -> (_uri, timeout:) { called = timeout }

      result = described_class.new(http_get:).probe("http://bad host with spaces:11434")

      expect(result.ok?).to be(false)
      expect(result.models).to eq([])
      expect(result.error).to include("Invalid Ollama URL")
      expect(called).to be(false)
    end

    it "rejects non-http/https schemes and hostless URLs without calling http_get" do
      called = false
      http_get = -> (_uri, timeout:) { called = timeout }
      probe = described_class.new(http_get:)

      ["file:///etc/passwd", "ftp://localhost:21", "javascript:alert(1)", "localhost:11434"].each do |bad_url|
        result = probe.probe(bad_url)

        expect(result.ok?).to be(false)
        expect(result.models).to eq([])
        expect(result.error).to include("Unsupported Ollama URL scheme")
      end
      expect(called).to be(false)
    end

    it "returns a failure result for non-200 HTTP status codes" do
      http_get = -> (_uri, timeout:) { response_class.new(code: "503", body: "unavailable") if timeout }

      result = described_class.new(http_get:).probe("http://localhost:11434")

      expect(result.ok?).to be(false)
      expect(result.models).to eq([])
      expect(result.error).to include("503")
    end

    it "returns a failure result on connection errors and timeouts without raising" do
      refused = -> (_uri, timeout:) { raise Errno::ECONNREFUSED, "refused (#{timeout}s)" }
      timed_out = -> (_uri, timeout:) { raise Net::ReadTimeout, "timed out after #{timeout}s" }

      refused_result = described_class.new(http_get: refused).probe("http://localhost:11434")
      timeout_result = described_class.new(http_get: timed_out).probe("http://localhost:11434")

      expect(refused_result.ok?).to be(false)
      expect(refused_result.error).to include("ECONNREFUSED")
      expect(timeout_result.ok?).to be(false)
      expect(timeout_result.error).to include("ReadTimeout")
    end

    it "returns a failure result for malformed JSON responses" do
      http_get = -> (_uri, timeout:) { response_class.new(code: "200", body: "{not json") if timeout }

      result = described_class.new(http_get:).probe("http://localhost:11434")

      expect(result.ok?).to be(false)
      expect(result.models).to eq([])
      expect(result.error).to include("Invalid JSON")
    end

    it "returns a failure result when JSON lacks a models array" do
      http_get = -> (_uri, timeout:) { response_class.new(code: "200", body: JSON.generate(status: "ok")) if timeout }

      result = described_class.new(http_get:).probe("http://localhost:11434")

      expect(result.ok?).to be(false)
      expect(result.models).to eq([])
      expect(result.error).to include("missing models list")
    end
  end

  describe "config isolation" do
    it "defaults timeout to 2 seconds and does not read ENV" do
      source = File.read(File.expand_path("../../../lib/sfl/cli/setup/ollama_probe.rb", __dir__))

      expect(described_class.new.timeout).to eq(2)
      expect(source).not_to match(/\bENV\b/)
    end
  end
end
