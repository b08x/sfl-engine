# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Core::Loaders::DialpadTranscriptSource do
  def build_ref(content, name: "call_export", extension: ".csv", path_hint: "/synthetic/call_export.csv")
    ref = SFL::Core::Refs::FileRef.new(
      name:,
      extension:,
      content_identity: "synthetic-#{content.bytesize}",
      size_bytes: content.bytesize,
      mtime: Time.new(2026, 12, 5, 12, 0, 0, "+00:00"),
      source_id: "synthetic",
      path_hint:
    )
    allow(ref).to receive(:read).and_return(content)
    ref
  end

  def csv_with_crlf(*rows)
    "#{rows.map { |row| row.map { |cell| %("#{cell}") }.join(',') }.join("\r\n")}\r\n"
  end

  let(:two_speaker_csv) do
    csv_with_crlf(
      %w[time name content],
      ["2026-12-05 15:42:00.123 EST", "Alex", "Hello, thanks for calling."],
      ["2026-12-05 15:42:04.500 EST", "Alex", "How can I help today?"],
      ["2026-12-05 15:42:10.000 EST", "Jordan", "I need to check my appointment."],
      ["2026-12-05 15:42:12.250 EST", "Jordan", "It should be next Tuesday."]
    )
  end

  it "includes Core::Ports::Loader directly" do
    expect(described_class.included_modules).to include(SFL::Core::Ports::Loader)
  end

  it "merges consecutive same-speaker CRLF rows into one turn with preserved timestamps" do
    ref = build_ref(two_speaker_csv)
    file_id = SFL::Core::Loaders::FileId.call(ref)
    units = described_class.new(ref).units
    first = units.first

    expect(units.size).to eq(2)
    expect(units).to all(be_a(SFL::Core::Types::Unit))
    expect(first.section_id).to eq("#{file_id}#turn-0")
    expect(first.speaker).to eq("Alex")
    expect(first.is_user).to be_nil
    expect(first.text).to eq("Hello, thanks for calling. How can I help today?")
    expect(first.sent_at).to eq(Time.new(2026, 12, 5, 15, 42, Rational(123, 1000), "-05:00"))
    expect(first.sent_at.utc_offset).to eq(-5 * 3600)
  end

  it "records turn metadata without copying raw row hashes" do
    ref = build_ref(two_speaker_csv)
    file_id = SFL::Core::Loaders::FileId.call(ref)
    first, second = described_class.new(ref).units

    expect(first.metadata).to eq(
      "file_id" => file_id,
      "end_at" => "2026-12-05T15:42:04-05:00",
      "row_count" => 2,
      "row_timestamps" => ["2026-12-05T15:42:00-05:00", "2026-12-05T15:42:04-05:00"]
    )
    expect(second.section_id).to eq("#{file_id}#turn-1")
    expect(second.speaker).to eq("Jordan")
    expect(second.text).to eq("I need to check my appointment. It should be next Tuesday.")
    expect(second.metadata["row_count"]).to eq(2)
    expect(second.metadata).not_to have_key("row")
  end

  it "merges a 5-row single-speaker call into one unit with 5 timestamps" do
    timestamps = %w[00 05 10 15 20].map { |sec| "2026-12-05 10:00:#{sec} UTC" }
    rows = timestamps.each_with_index.map { |ts, idx| [ts, "Taylor", "Line #{idx + 1}."] }
    units = described_class.new(build_ref(csv_with_crlf(%w[time name content], *rows))).units

    expect(units.size).to eq(1)
    expect(units.first.metadata["row_count"]).to eq(5)
    expect(units.first.metadata["row_timestamps"]).to eq(
      %w[00 05 10 15 20].map { |sec| "2026-12-05T10:00:#{sec}+00:00" }
    )
    expect(units.first.metadata["end_at"]).to eq("2026-12-05T10:00:20+00:00")
  end

  it "scrubs phone-number speaker names in voicemail transcripts" do
    csv = csv_with_crlf(
      %w[time name content],
      ["2026-12-05 11:15:00 PDT", "(555) 010-1234", "Please return my call."]
    )

    unit = described_class.new(build_ref(csv)).units.first

    expect(unit.speaker).to eq("[PHONE]")
    expect(unit.text).to eq("Please return my call.")
    expect(unit.sent_at.utc_offset).to eq(-7 * 3600)
  end

  it "scrubs PII/PHI tokens in content via LightPiiScrubber" do
    csv = csv_with_crlf(
      %w[time name content],
      [
        "2026-12-05 11:20:00 EST",
        "Alex",
        "Email alex@example.test or call 555-010-9999; SSN 123-45-6789, MRN: 001234, DOB: 01/02/1980.",
      ]
    )

    unit = described_class.new(build_ref(csv)).units.first

    expect(unit.text).to eq("Email [EMAIL] or call [PHONE]; SSN [SSN], MRN: [MRN], DOB: [DOB].")
  end

  it "strips a leading UTF-8 BOM before parsing headers" do
    bom_csv = "\xEF\xBB\xBF#{two_speaker_csv}"

    units = described_class.new(build_ref(bom_csv)).units

    expect(units.size).to eq(2)
    expect(units.first.speaker).to eq("Alex")
  end

  it "skips blank content rows without splitting consecutive same-speaker runs" do
    csv = csv_with_crlf(
      %w[time name content],
      ["2026-12-05 15:42:00 EST", "Alex", "First part."],
      ["2026-12-05 15:42:01 EST", "Jordan", "   "],
      ["2026-12-05 15:42:02 EST", "Alex", "Second part."],
      ["2026-12-05 15:42:03 EST", "Jordan", "Reply."]
    )

    units = described_class.new(build_ref(csv), file_id: "demo").units

    expect(units.map(&:section_id)).to eq(["demo#turn-0", "demo#turn-1"])
    expect(units.first.speaker).to eq("Alex")
    expect(units.first.text).to eq("First part. Second part.")
    expect(units.first.metadata["row_count"]).to eq(2)
    expect(units.last.speaker).to eq("Jordan")
    expect(units.last.text).to eq("Reply.")
  end

  it "maps blank speaker names to nil and merges consecutive nil-speaker rows" do
    csv = csv_with_crlf(
      %w[time name content],
      ["2026-12-05 15:42:00 EST", "", "Unattributed one."],
      ["2026-12-05 15:42:02 EST", "   ", "Unattributed two."]
    )

    units = described_class.new(build_ref(csv)).units

    expect(units.size).to eq(1)
    expect(units.first.speaker).to be_nil
    expect(units.first.text).to eq("Unattributed one. Unattributed two.")
    expect(units.first.metadata["row_count"]).to eq(2)
  end

  it "returns an Enumerator from #each_unit when no block is given" do
    loader = described_class.new(build_ref(two_speaker_csv))

    expect(loader.each_unit).to be_a(Enumerator)
  end

  it "falls back document_key to file_id when ref.path_hint is nil" do
    ref = build_ref(two_speaker_csv, path_hint: nil)
    file_id = SFL::Core::Loaders::FileId.call(ref)
    unit = described_class.new(ref).units.first

    expect(unit.document_key).to eq(file_id)
    expect(unit.source_path).to be_nil
  end

  it "returns nil from review_entry and {} from extra_metadata" do
    loader = described_class.new(build_ref(two_speaker_csv))

    expect(loader.review_entry(unit: nil, clauses: [])).to be_nil
    expect(loader.extra_metadata([])).to eq({})
  end

  it "parses explicit numeric timezone offsets and preserves them" do
    csv = csv_with_crlf(
      %w[time name content],
      ["2026-07-04 09:30:15.4 +05:30", "Alex", "Offset check."],
      ["2026-07-04 09:30:16.0 -0400", "Jordan", "Compact offset check."]
    )

    units = described_class.new(build_ref(csv)).units

    expect(units[0].sent_at).to eq(Time.new(2026, 7, 4, 9, 30, Rational(154, 10), "+05:30"))
    expect(units[0].sent_at.utc_offset).to eq((5 * 3600) + 1800)
    expect(units[0].metadata["end_at"]).to eq("2026-07-04T09:30:15+05:30")
    expect(units[1].sent_at.utc_offset).to eq(-4 * 3600)
    expect(units[1].metadata["end_at"]).to eq("2026-07-04T09:30:16-04:00")
  end

  it "raises Loaders::Error for a non-.csv path_hint" do
    ref = build_ref(two_speaker_csv, extension: ".txt", path_hint: "/synthetic/call.txt")

    expect { described_class.new(ref).units }.to raise_error(SFL::Core::Loaders::Error, /\.csv/)
  end

  it "falls back to ref.extension when path_hint is nil or empty" do
    nil_path_bad_ext = build_ref(two_speaker_csv, extension: ".txt", path_hint: nil)
    empty_path_bad_ext = build_ref(two_speaker_csv, extension: ".txt", path_hint: "")
    empty_path_csv = build_ref(two_speaker_csv, extension: ".csv", path_hint: "")

    expect { described_class.new(nil_path_bad_ext).units }.to raise_error(SFL::Core::Loaders::Error, /\.csv/)
    expect { described_class.new(empty_path_bad_ext).units }.to raise_error(SFL::Core::Loaders::Error, /\.csv/)
    expect(described_class.new(empty_path_csv).units).not_to be_empty
  end

  it "accepts uppercase .CSV path_hint" do
    ref = build_ref(two_speaker_csv, extension: ".CSV", path_hint: "/synthetic/call.CSV")

    expect(described_class.new(ref).units).not_to be_empty
  end

  it "raises Loaders::Error for an empty CSV" do
    expect { described_class.new(build_ref("")).units }.to raise_error(SFL::Core::Loaders::Error, /Missing required headers/)
  end

  it "raises Loaders::Error when a required header is missing" do
    csv = csv_with_crlf(
      %w[time speaker content],
      ["2026-12-05 15:42:00 EST", "Alex", "Missing name column."]
    )

    expect { described_class.new(build_ref(csv)).units }.to raise_error(SFL::Core::Loaders::Error, /name/)
  end

  it "raises Loaders::Error for malformed CSV" do
    malformed = "\"time\",\"name\",\"content\"\r\n\"2026-12-05 15:42:00 EST\",\"Alex\",\"unterminated"

    expect { described_class.new(build_ref(malformed)).units }.to raise_error(SFL::Core::Loaders::Error, /Malformed CSV/)
  end

  it "raises Loaders::Error when zero non-blank content rows remain" do
    csv = csv_with_crlf(
      %w[time name content],
      ["2026-12-05 15:42:00 EST", "Alex", "   "],
      ["2026-12-05 15:42:01 EST", "Jordan", ""]
    )

    expect { described_class.new(build_ref(csv)).units }.to raise_error(SFL::Core::Loaders::Error, /No transcript rows/)
  end

  it "raises Loaders::Error for unknown or ambiguous timezone abbreviations" do
    csv = csv_with_crlf(
      %w[time name content],
      ["2026-12-05 15:42:00 IST", "Alex", "Ambiguous timezone."]
    )

    expect { described_class.new(build_ref(csv)).units }.to raise_error(SFL::Core::Loaders::Error, /IST/)
  end

  it "raises Loaders::Error for unparseable timestamps" do
    csv = csv_with_crlf(
      %w[time name content],
      ["not-a-timestamp", "Alex", "Bad time cell."]
    )

    expect { described_class.new(build_ref(csv)).units }.to raise_error(SFL::Core::Loaders::Error, /Unparseable timestamp/)
  end

  it "raises Loaders::Error for invalid calendar dates instead of rolling over" do
    csv = csv_with_crlf(
      %w[time name content],
      ["2026-02-31 12:00:00 UTC", "Alex", "Impossible date."]
    )

    expect { described_class.new(build_ref(csv)).units }.to raise_error(SFL::Core::Loaders::Error, /invalid calendar date/)
  end

  it "raises Loaders::Error for out-of-range numeric timezone offsets" do
    csv = csv_with_crlf(
      %w[time name content],
      ["2026-12-05 15:42:00 +25:00", "Alex", "Impossible offset."]
    )

    expect { described_class.new(build_ref(csv)).units }.to raise_error(SFL::Core::Loaders::Error, /Invalid timestamp/)
  end
end
