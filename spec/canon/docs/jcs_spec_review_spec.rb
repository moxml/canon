# frozen_string_literal: true

require "spec_helper"

# W6.3 review gate for docs/_references/jcs-rfc8785.adoc (the W6.1
# rider): the JCS document must match SHIPPED behavior — the law
# tokens read the implementation's own constants and methods.
JCS_DOC = File.join(__dir__, "../../../docs/_references/jcs-rfc8785.adoc").freeze

RSpec.describe "jcs-rfc8785 document review" do
  let(:doc) { File.read(JCS_DOC) }

  it "exists" do
    expect(File.exist?(JCS_DOC)).to be(true)
  end

  it "cites the implementation's methods and tables" do
    %w[canonicalize serialize escape_string es6_number ijson_integer
       utf16_code_units write_object SHORT_ESCAPES].each do |token|
      expect(doc).to include(token), "implementation token #{token} not documented"
    end
  end

  it "cites the RFC anchors" do
    expect(doc).to include("RFC 8785")
    expect(doc).to include("RFC 7493")
    expect(doc).to include("3.2.2.2")
    expect(doc).to include("UTF-16 code units")
  end

  it "records the OSTERA TS 1000 status note and anchors" do
    expect(doc).to include("OSTERA TS 1000")
    expect(doc).to include("2026-12-30")
    expect(doc).to include("obsoletes RFC 8785")
    expect(doc).to include("https://pub.ostera.org/jcs/v1.0/")
    expect(doc).to include("Annex A")
    expect(doc).to include("Appendix B")
    expect(doc).to include("Annex C")
    expect(doc).to include("Appendix 4")
    expect(doc).to include("OSTERA-TS-1000-2026-JCS-v1.0-en.pdf")
  end

  it "documents the refusal rules and the negative-zero exception" do
    expect(doc).to include("Non-I-JSON refusal rules")
    %w[duplicate_key lone_surrogate non_finite integer_out_of_range
       invalid_utf8].each do |kind|
      expect(doc).to include(kind), "refusal kind #{kind} not documented"
    end
    expect(doc).to include("-0")
    expect(doc).to include("normalizes to `0`")
    expect(doc).to include("Canon::Json::JCS::Error")
    expect(doc).to include("Error::JsonDuplicateKey")
    expect(doc).to include("Error::JsonParse")
    expect(doc).to include("Error::JcsNonFiniteNumber")
    expect(doc).to include("Error::JcsIntegerOutOfRange")
    expect(doc).to include("Strict integer-text re-parse nuance")
  end

  it "documents the dual conformance vector suite and its fixture" do
    expect(doc).to include("jcs_vectors/vectors.json")
    expect(doc).to include("PROVENANCE.txt")
    expect(doc).to include("spec/canon/json/jcs_vectors_spec.rb")
    expect(doc).to include("tests/jcs_vectors.rs")
    expect(doc).to include("80 cases")
    fixture = File.join(__dir__, "../../fixtures/jcs_vectors/vectors.json")
    expect(File.exist?(fixture)).to be(true)
    cases = Canon::JsonParsing.parse(File.read(fixture, encoding: Encoding::UTF_8))
      .fetch("cases")
    expect(cases.length).to eq(80)
    expect(doc).to include("Annex A Table I")
  end

  it "documents the shipped behavior on the RFC's sorting law" do
    # UTF-16 code-unit sorting diverges from code-point sorting at
    # the surrogate boundary: U+10000 (code units D800 DC00) sorts
    # BEFORE U+FFFD (single unit FFFD) although its code point is
    # larger. The canonical order here is a, then U+10000, then
    # U+FFFD.
    doc_hash = { "\uFFFD" => 1, "\u{10000}" => 2, "a" => 3 }
    out = Canon::Json::JCS.canonicalize(doc_hash)
    expect(Canon::Json::JCS.canonicalize(out)).to eq(out)
    keys = out.scan(/"([^"]*)":/).flatten
    expect(keys).to eq(["a", "\u{10000}", "\uFFFD"])
  end
end
