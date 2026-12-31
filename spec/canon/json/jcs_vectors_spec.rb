# frozen_string_literal: true

require "spec_helper"

# Dual conformance vector gate for JCS: RFC 8785 and OSTERA TS 1000 v1.0
# (published 2026-12-30, obsoletes RFC 8785), plus rule-derived
# ECMA-262 number/ordering vectors and non-I-JSON refusal cases.
# The fixture is byte-identical to canon-rs's
# tests/fixtures/jcs_vectors/vectors.json; see PROVENANCE.txt alongside
# it for the source of every case.
JCS_VECTORS_FILE = File.expand_path(
  "../../fixtures/jcs_vectors/vectors.json", __dir__
).freeze
JCS_VECTORS_PROVENANCE = File.expand_path(
  "../../fixtures/jcs_vectors/PROVENANCE.txt", __dir__
).freeze

# Case-counted gate for the published conformance matrix
# (moxml/canon#409): drives the same vectors the assertions below run
# over.
module JcsVectorGate
  # The two canonical outputs whose integer-shaped literal exceeds
  # ±2^53 are valid OSTERA Annex A serializations of IEEE 754 doubles
  # but re-parse as JSON text into canon's strict I-JSON integer
  # refusal (PROVENANCE.txt).
  INTEGER_REPARSE = %w[
    exponent-threshold-1e20-fixed number-ecmascript-array
  ].freeze

  module_function

  def cases
    @cases ||= Canon::JsonParsing.parse(
      File.read(JCS_VECTORS_FILE, encoding: Encoding::UTF_8),
    ).fetch("cases")
  end

  def double_from_bits(bits)
    [bits].pack("H*").unpack1("G")
  end

  def outcome_canonicalize(entry)
    actual = Canon::Json::JCS.canonicalize(entry.fetch("input"))
    return :failed unless actual == entry.fetch("expected")
    return :failed unless actual.encoding == Encoding::UTF_8

    hex = entry["expected_hex"]
    return :failed if hex && actual.b.unpack1("H*") != hex

    if INTEGER_REPARSE.include?(entry["id"])
      refusal_outcome { Canon::Json::JCS.canonicalize(actual) }
    else
      Canon::Json::JCS.canonicalize(actual) == actual ? :passed : :failed
    end
  rescue StandardError
    :failed
  end

  def outcome_number(entry)
    value = double_from_bits(entry.fetch("bits"))
    Canon::Json::JCS.serialize(value) == entry.fetch("expected") ? :passed : :failed
  rescue StandardError
    :failed
  end

  def refusal_outcome
    yield
    :failed
  rescue Canon::Json::JCS::Error
    :passed
  end

  def outcome_bytes_refusal(entry)
    bytes = [entry.fetch("input_hex")].pack("H*")
    return :failed unless refusal_outcome { Canon::Json::JCS.canonicalize(bytes) } == :passed

    refusal_outcome do
      Canon::Json::JCS.canonicalize(bytes.dup.force_encoding(Encoding::UTF_8))
    end
  rescue StandardError
    :failed
  end

  def outcome(entry)
    case entry.fetch("kind")
    when "canonicalize" then outcome_canonicalize(entry)
    when "canonicalize_number" then outcome_number(entry)
    when "refuse_json"
      refusal_outcome { Canon::Json::JCS.canonicalize(entry.fetch("input")) }
    when "refuse_number"
      value = double_from_bits(entry.fetch("bits"))
      refusal_outcome { Canon::Json::JCS.serialize(value) }
    when "refuse_bytes" then outcome_bytes_refusal(entry)
    else :failed
    end
  end

  def record_conformance
    all = cases
    outcomes = all.map { |entry| outcome(entry) }
    kinds = all.group_by { |entry| entry["kind"] }
      .sort.map { |kind, entries| "#{entries.length} #{kind}" }.join(", ")
    ConformanceRegistry.record(
      suite: "JCS conformance vectors (RFC 8785 / OSTERA TS 1000)",
      lane: "json: Canon::Json::JCS",
      total: outcomes.length,
      passed: outcomes.count(:passed),
      notes: "RFC 8785 and OSTERA TS 1000 v1.0 vectors: #{kinds}",
    )
  end
end

RSpec.describe "JCS conformance vectors (RFC 8785 / OSTERA TS 1000)" do
  let(:fixture) do
    Canon::JsonParsing.parse(File.read(JCS_VECTORS_FILE,
                                       encoding: Encoding::UTF_8))
  end
  let(:cases) { fixture.fetch("cases") }

  def double_from_bits(bits)
    [bits].pack("H*").unpack1("G")
  end

  it "vendors the vector set with provenance" do
    expect(fixture["schema"]).to eq("canon-jcs-vectors/1")
    expect(File.exist?(JCS_VECTORS_PROVENANCE)).to be(true)
    provenance = File.read(JCS_VECTORS_PROVENANCE)
    expect(provenance).to include("RFC 8785", "OSTERA TS 1000", "2026-12-30")
    expect(provenance).to include(
      fixture.dig("provenance", "oster_ts_1000", "pdf_sha512"),
    )
    ids = cases.map { |c| c["id"] }
    expect(ids.uniq).to eq(ids)
    expect(ids).not_to be_empty
  end

  it "records the JCS/OSTERA conformance matrix row" do
    expect(JcsVectorGate.cases.length).to eq(80)
    JcsVectorGate.record_conformance if ConformanceRegistry.enabled?
  end

  it "covers the RFC 8785 and OSTERA TS 1000 spec examples" do
    sources = cases.map { |c| c.fetch("source") }.join("\n")
    expect(sources).to include(
      "RFC 8785 §3.2.2",
      "OSTERA TS 1000 v1.0 §6.2.2",
      "Annex A Table I",
      "Appendix B Table 1",
      "Annex C",
      "Appendix 4",
    )
    ids = cases.map { |c| c["id"] }
    expect(ids).to include(
      "worked-example",
      "property-sorting",
      "annex-round-to-even",
      "annex-c-string-subtypes",
      "appendix-4-address",
    )
  end

  it "canonicalizes every JSON-text vector byte-exactly" do
    vectors = cases.select { |c| c["kind"] == "canonicalize" }
    expect(vectors).not_to be_empty
    # Canonical outputs with an integer-shaped literal beyond ±2^53 are
    # valid JCS serializations of IEEE 754 doubles (OSTERA Annex A), but
    # re-parsing them as JSON *text* hits canon's strict I-JSON
    # exact-integer refusal. Both Ruby and Rust share that documented
    # rule; these are the only non-idempotent rows (PROVENANCE.txt).
    integer_reparse = %w[exponent-threshold-1e20-fixed number-ecmascript-array]
    vectors.each do |c|
      id = c.fetch("id")
      actual = Canon::Json::JCS.canonicalize(c.fetch("input"))
      expect(actual).to eq(c.fetch("expected")), "#{id}: canonical form"
      expect(actual.encoding).to eq(Encoding::UTF_8), "#{id}: UTF-8 output"
      if (hex = c["expected_hex"])
        expect(actual.b.unpack1("H*")).to eq(hex), "#{id}: expected_hex"
      end
      if integer_reparse.include?(id)
        expect { Canon::Json::JCS.canonicalize(actual) }
          .to raise_error(Canon::Json::JCS::Error, /I-JSON/),
              "#{id}: re-parse is refused by the strict integer rule"
      else
        expect(Canon::Json::JCS.canonicalize(actual)).to eq(actual),
                                                         "#{id}: fixed point"
      end
    end
  end

  it "serializes every IEEE 754 double vector byte-exactly" do
    vectors = cases.select { |c| c["kind"] == "canonicalize_number" }
    expect(vectors.length).to be >= 30
    vectors.each do |c|
      id = c.fetch("id")
      value = double_from_bits(c.fetch("bits"))
      actual = Canon::Json::JCS.serialize(value)
      expect(actual).to eq(c.fetch("expected")), "#{id} (#{c['bits']})"
    end
  end

  it "refuses every non-I-JSON JSON-text vector with JCS::Error" do
    vectors = cases.select { |c| c["kind"] == "refuse_json" }
    expect(vectors).not_to be_empty
    vectors.each do |c|
      id = c.fetch("id")
      kind = c.fetch("error_kind")
      expect { Canon::Json::JCS.canonicalize(c.fetch("input")) }
        .to raise_error(Canon::Json::JCS::Error), "#{id} (#{kind})"
    end
  end

  it "refuses every non-finite IEEE 754 vector with JCS::Error" do
    vectors = cases.select { |c| c["kind"] == "refuse_number" }
    expect(vectors).not_to be_empty
    vectors.each do |c|
      id = c.fetch("id")
      value = double_from_bits(c.fetch("bits"))
      expect { Canon::Json::JCS.serialize(value) }
        .to raise_error(Canon::Json::JCS::Error, /finite/),
            "#{id} (#{c['bits']})"
    end
  end

  it "refuses every invalid UTF-8 byte vector with JCS::Error" do
    vectors = cases.select { |c| c["kind"] == "refuse_bytes" }
    expect(vectors).not_to be_empty
    vectors.each do |c|
      id = c.fetch("id")
      bytes = [c.fetch("input_hex")].pack("H*")
      expect { Canon::Json::JCS.canonicalize(bytes) }
        .to raise_error(Canon::Json::JCS::Error, /UTF-8|Unicode/),
            "#{id}: binary string"
      tagged = bytes.dup.force_encoding(Encoding::UTF_8)
      expect { Canon::Json::JCS.canonicalize(tagged) }
        .to raise_error(Canon::Json::JCS::Error, /UTF-8|Unicode/),
            "#{id}: UTF-8-tagged string"
    end
  end

  it "covers every documented refusal kind" do
    kinds = cases.filter_map { |c| c["error_kind"] }.uniq.sort
    expect(kinds).to eq(
      %w[duplicate_key integer_out_of_range invalid_utf8 lone_surrogate
         non_finite],
    )
  end

  it "normalizes negative zero instead of refusing it (OSTERA §8.1)" do
    expect(Canon::Json::JCS.canonicalize("[-0]")).to eq("[0]")
    expect(Canon::Json::JCS.canonicalize("[-0.0]")).to eq("[0]")
    expect(Canon::Json::JCS.canonicalize("[-0e5]")).to eq("[0]")
    expect(Canon::Json::JCS.serialize(double_from_bits("8000000000000000")))
      .to eq("0")
  end

  it "pins the OSTER Annex A round-to-even row against the ECMA-262 tie rule" do
    # 1424953923781206.25 exactly: the 17-digit tie resolves to the even
    # final digit; V8 JSON.stringify and the published table agree.
    value = double_from_bits("43143ff3c1cb0959")
    expect(Canon::Json::JCS.serialize(value)).to eq("1424953923781206.2")
  end

  it "documents the strict integer-text reparse rule for double serializations" do
    # OSTER Annex A 4430000000000000 serializes to an integer-shaped
    # decimal beyond ±2^53. As IEEE 754 bits it canonicalizes; as JSON
    # integer text the strict I-JSON exact-integer rule refuses it
    # (see PROVENANCE.txt and the refusal table in the docs).
    expect(Canon::Json::JCS.serialize(double_from_bits("4430000000000000")))
      .to eq("295147905179352830000")
    expect { Canon::Json::JCS.canonicalize("295147905179352830000") }
      .to raise_error(Canon::Json::JCS::Error, /I-JSON/)
  end
end
