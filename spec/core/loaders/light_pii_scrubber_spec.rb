# frozen_string_literal: true

require "spec_helper"

RSpec.describe SFL::Core::Loaders::LightPiiScrubber do
  subject(:scrubber) { described_class.new }

  it "returns nil when passed nil" do
    expect(scrubber.call(nil)).to be_nil
  end

  it "leaves clean prose and ISO timestamps unchanged" do
    text = "Recorded 2026-12-05 15:42:00.123 EST; caller discussed scheduling options."

    expect(scrubber.call(text)).to eq(text)
  end

  it "redacts formatted phone numbers" do
    expect(scrubber.call("(555) 010-1234")).to eq("[PHONE]")
    expect(scrubber.call("555-010-1234")).to eq("[PHONE]")
    expect(scrubber.call("+1 555-010-1234")).to eq("[PHONE]")
    expect(scrubber.call("+1 (555) 010-1234")).to eq("[PHONE]")
    expect(scrubber.call("555.010.1234")).to eq("[PHONE]")
    expect(scrubber.call("555 010 1234")).to eq("[PHONE]")
    expect(scrubber.call("1-555-010-1234")).to eq("[PHONE]")
  end

  it "does not redact longer digit runs as phone numbers" do
    text = "Reference 555-010-12345 is not a phone number."

    expect(scrubber.call(text)).to eq(text)
  end

  it "redacts SSNs" do
    expect(scrubber.call("123-45-6789")).to eq("[SSN]")
    expect(scrubber.call("SSN 123-45-6789 on file.")).to eq("SSN [SSN] on file.")
  end

  it "redacts email addresses" do
    expect(scrubber.call("alex.example@invalid.test")).to eq("[EMAIL]")
    expect(scrubber.call("Email user+tag@sub.example.test.")).to eq("Email [EMAIL].")
  end

  it "redacts labeled MRN values while preserving the label" do
    expect(scrubber.call("MRN: 00452189")).to eq("MRN: [MRN]")
    expect(scrubber.call("MRN #00452189")).to eq("MRN #[MRN]")
    expect(scrubber.call("mrn 00452189")).to eq("mrn [MRN]")
  end

  it "redacts labeled DOB values while preserving the label" do
    expect(scrubber.call("DOB: 04/12/1978")).to eq("DOB: [DOB]")
    expect(scrubber.call("DOB: 1978-04-12")).to eq("DOB: [DOB]")
    expect(scrubber.call("DOB #04-12-1978")).to eq("DOB #[DOB]")
    expect(scrubber.call("dob 4/12/78")).to eq("dob [DOB]")
  end

  it "redacts multiple PII/PHI tokens in one sentence" do
    input = "Reach Alex at (555) 010-1234 or alex.example@invalid.test; " \
      "SSN 123-45-6789, MRN: 00452189, DOB: 04/12/1978."
    expected = "Reach Alex at [PHONE] or [EMAIL]; SSN [SSN], MRN: [MRN], DOB: [DOB]."

    expect(scrubber.call(input)).to eq(expected)
  end

  it "redacts multiple occurrences of the same PII/PHI token type" do
    input = "Phones (555) 010-1234 and 555-010-5678; " \
      "emails a@invalid.test and b@invalid.test; " \
      "SSNs 123-45-6789 and 987-65-4321; " \
      "MRN: 00112233 and MRN: 44556677; " \
      "DOB: 04/12/1978 and DOB: 05/13/1980."
    expected = "Phones [PHONE] and [PHONE]; " \
      "emails [EMAIL] and [EMAIL]; " \
      "SSNs [SSN] and [SSN]; " \
      "MRN: [MRN] and MRN: [MRN]; " \
      "DOB: [DOB] and DOB: [DOB]."

    expect(scrubber.call(input)).to eq(expected)
  end

  it "returns the original empty string unchanged" do
    expect(scrubber.call("")).to eq("")
  end
end
