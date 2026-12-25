# frozen_string_literal: true

require "spec_helper"
require "dspy"

RSpec.describe SFL::CLI do
  describe ".run" do
    it "returns 0 and dispatches to run_<command> with the parsed input/options" do
      allow(described_class).to receive(:run_context)

      status = described_class.run(["context", "does it work?"])

      expect(status).to eq(0)
      expect(described_class).to have_received(:run_context).with("does it work?", hash_including(limit: 10))
    end

    it "prints usage and returns 1 for a UsageError (bad args, caught before any run_* call)" do
      expect { expect(described_class.run(["bogus"])).to eq(1) }.to output(/Unknown subcommand/).to_stderr
    end

    it "prints a clean [ERROR] message and returns 1 for a Boot::Error" do
      allow(described_class).to receive(:run_conversation).and_raise(SFL::Boot::Error, "DATABASE_URL is not set")

      expect { expect(described_class.run(%w[conversation input.jsonl])).to eq(1) }
        .to output(/\[ERROR\] DATABASE_URL is not set/).to_stderr
    end

    it "prints a clean [ERROR] message and returns 1 for an Analysis::Error" do
      allow(described_class).to receive(:run_conversation).and_raise(SFL::Analysis::Error, "compile failed")

      expect { expect(described_class.run(%w[conversation input.jsonl])).to eq(1) }
        .to output(/\[ERROR\] compile failed/).to_stderr
    end

    it "prints a provider-error message and returns 1 for an LLM::Error, no backtrace" do
      allow(described_class).to receive(:run_context).and_raise(SFL::LLM::Error, "slow down")

      expect { expect(described_class.run(%w[context q])).to eq(1) }
        .to output(/\[ERROR\] LLM provider error/).to_stderr
    end

    it "prints a clean [ERROR] message and returns 1 for a Timeout::Error" do
      allow(described_class).to receive(:run_context).and_raise(Timeout::Error, "context_synthesis exceeded")

      expect { expect(described_class.run(%w[context q])).to eq(1) }
        .to output(/\[ERROR\] context_synthesis exceeded/).to_stderr
    end
  end

  describe ".with_run" do
    let(:run_log) { SFL::Core::Ports::Fake::RunLog.new }
    let(:sink) { SFL::CLI::PgRunProgressSink.new(run_log:, run_id: "r1", kind: "annotate", heartbeat_every: nil) }
    let(:stop_flag) { SFL::CLI::StopFlag.new }

    it "finishes as 'finished' for a 0 exit code" do
      expect(described_class.with_run(sink, stop_flag) { 0 }).to eq(0)
      expect(run_log.rows["r1"][:status]).to eq("finished")
    end

    it "finishes as 'finished' for a non-Integer return value" do
      expect(described_class.with_run(sink, stop_flag) { { dispatched: 2 } }).to eq(dispatched: 2)
      expect(run_log.rows["r1"][:status]).to eq("finished")
    end

    it "finishes as 'failed' for a non-zero Integer exit code" do
      expect(described_class.with_run(sink, stop_flag) { 1 }).to eq(1)
      expect(run_log.rows["r1"][:status]).to eq("failed")
    end

    it "finishes as 'interrupted' when stop_flag is set even if exit code is non-zero" do
      stop_flag.stop!
      expect(described_class.with_run(sink, stop_flag) { 1 }).to eq(1)
      expect(run_log.rows["r1"][:status]).to eq("interrupted")
    end

    it "finishes as 'failed' and re-raises when the block raises" do
      expect { described_class.with_run(sink, stop_flag) { raise "boom" } }.to raise_error(RuntimeError, "boom")
      expect(run_log.rows["r1"][:status]).to eq("failed")
    end

    it "flushes and shuts down LLM::Tracing in ensure" do
      allow(SFL::LLM::Tracing).to receive(:flush)
      allow(SFL::LLM::Tracing).to receive(:shutdown)

      described_class.with_run(sink, stop_flag) { 0 }

      expect(SFL::LLM::Tracing).to have_received(:flush)
      expect(SFL::LLM::Tracing).to have_received(:shutdown)
    end
  end

  describe ".build_collaborators" do
    it "returns TimingInstrumenter alone when otel_instrumenter is nil" do
      _logger, instrumenter, _breaker = described_class.build_collaborators

      expect(instrumenter).to be_a(SFL::Core::Ports::TimingInstrumenter)
    end

    it "wraps TimingInstrumenter and otel_instrumenter in CompositeInstrumenter" do
      otel = SFL::Core::Ports::Null::Instrumenter.new
      _logger, instrumenter, _breaker = described_class.build_collaborators({}, otel_instrumenter: otel)

      expect(instrumenter).to be_a(SFL::Core::Ports::CompositeInstrumenter)
      expect(instrumenter.instrumenters.first).to be_a(SFL::Core::Ports::TimingInstrumenter)
      expect(instrumenter.instrumenters.last).to eq(otel)
    end
  end
end
