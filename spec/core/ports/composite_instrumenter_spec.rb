# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Core::Ports::CompositeInstrumenter do
  def recording_instrumenter(tag, seen)
    Class.new do
      define_method(:instrument) do |name, payload = {}, &blk|
        seen << [:"#{tag}_in", name, payload]
        blk.call.tap { seen << [:"#{tag}_out", name] }
      end
    end.new
  end

  it "executes the block exactly once and forwards span name and payload to every instrumenter" do
    calls = 0
    seen = []
    composite = described_class.new(recording_instrumenter(:first, seen), recording_instrumenter(:second, seen))

    result = composite.instrument("pass_two.batch", size: 3) { (calls += 1) && :ok }

    expect([result, calls]).to eq([:ok, 1])
    expect(seen).to eq([
      [:first_in, "pass_two.batch", { size: 3 }],
      [:second_in, "pass_two.batch", { size: 3 }],
      [:second_out, "pass_two.batch"],
      [:first_out, "pass_two.batch"],
    ])
  end

  it "preserves TimingInstrumenter spans alongside another instrumenter" do
    timing = SFL::Core::Ports::TimingInstrumenter.new
    composite = described_class.new(timing, SFL::Core::Ports::Null::Instrumenter.new)

    result = composite.instrument("pass_two.clause", clause_id: "c-1") { 42 }

    expect(result).to eq(42)
    expect(timing.report[:clauses].map { |s| s[:clause_id] }).to eq(["c-1"])
  end

  it "yields directly when constructed with no instrumenters" do
    expect(described_class.new.instrument("noop") { :value }).to eq(:value)
  end
end
