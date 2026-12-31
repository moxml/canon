# frozen_string_literal: true

require "spec_helper"
require "openssl"

# Review gate for docs/_references/cbor-canonical-form.adoc: the law
# tokens asserted here read the implementation's own constants and
# methods, so a CBOR-lane change without a doc update fails.
RSpec.describe "cbor-canonical-form document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/cbor-canonical-form.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists and cites the RFC anchors" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("RFC 8949")
    expect(doc).to include("Section 4.2.1")
    expect(doc).to include("Appendix A")
    expect(doc).to include("Table 6")
    expect(doc).to include("f9 7e00")
    expect(doc).to include("-0.0")
  end

  it "cites the module entry points and the top-level wrappers" do
    %w[
      Canon::Cbor.canonical_form Canon::Cbor.canonical_digest
      Canon::Cbor.equivalent? Canon::Cbor.diff Canon::Cbor.parse
      Canon::Cbor.parse_strict Canon::Cbor.encode_deterministic
      Canon.cbor_canonical_form Canon.cbor_canonical_digest
      Canon.cbor_equivalent? Canon.cbor_diff
    ].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
  end

  it "cites the default algorithm and hazard limits from the implementation" do
    expect(doc).to include(Canon::Cbor::DEFAULT_ALGORITHM)
    expect(Canon::Cbor::DEFAULT_ALGORITHM).to eq("sha256")
    expect(doc).to include("Canon::Cbor::MAX_DEPTH")
    expect(doc).to include("Canon::Cbor::MAX_NODES")
    expect(doc).to include(Canon::Cbor::MAX_DEPTH.to_s)
    expect(doc).to include("1,000,000")
    expect(Canon::Cbor::MAX_DEPTH).to eq(128)
    expect(Canon::Cbor::MAX_NODES).to eq(1_000_000)
  end

  it "cites the error classes and the limit kinds" do
    %w[
      Canon::CborError Canon::CborParseError Canon::CborDuplicateKeyError
      Canon::CborNotDeterministicError Canon::CborEncodeError
      Canon::SizeLimitExceededError :cbor_depth :cbor_nodes
    ].each do |token|
      expect(doc).to include(token), "error token #{token} not documented"
    end
  end

  it "cites the data model and diff surface" do
    %w[
      Canon::Cbor::Value UnsignedValue NegativeValue BytesValue TextValue
      ArrayValue MapValue TagValue BoolValue NullValue UndefinedValue
      SimpleValue FloatValue Value.unsigned Value.negative Value.bytes
      Value.text Value.array Value.map Value.tag Value.boolean Value.null
      Value.undefined Value.simple Value.float DiffResult Difference
      equivalent? differences value_a value_b :missing_node :extra_node
      :type_mismatch :value_mismatch
    ].each do |token|
      expect(doc).to include(token), "model token #{token} not documented"
    end
  end

  it "exercises the canonical form and digest the doc states" do
    input = ["bf6346756ef563416d7421ff"].pack("H*")
    canonical = Canon.cbor_canonical_form(input)
    expect(canonical.unpack1("H*")).to eq("a263416d74216346756ef5")
    expect(doc).to include("a263416d74216346756ef5")
    expect(Canon.cbor_canonical_form(canonical)).to eq(canonical)
    expect(Canon::Cbor.parse_strict(canonical)).to be_a(Canon::Cbor::Value)
    expect { Canon::Cbor.parse_strict(input) }
      .to raise_error(Canon::CborNotDeterministicError)
    expect(Canon.cbor_canonical_digest(input))
      .to eq(OpenSSL::Digest::SHA256.hexdigest(canonical))
    expect(Canon.cbor_equivalent?(input, canonical)).to be(true)
  end

  it "exercises the equivalence, diff and limit laws the doc states" do
    expect(Canon.cbor_equivalent?(["a2616101616202"].pack("H*"),
                                  ["a2616202616101"].pack("H*"))).to be(true)
    expect(Canon.cbor_equivalent?(["01"].pack("H*"), ["f93c00"].pack("H*")))
      .to be(false)
    result = Canon.cbor_diff(["a26161820102616203"].pack("H*"),
                             ["a26161830104056163f5"].pack("H*"))
    expect(result.differences.map(&:kind).uniq)
      .to eq(%i[value_mismatch extra_node missing_node])
    expect(result.differences.first.path).to eq("/a/1")
    expect(result.differences.first.value_a).to eq("2")
    too_deep = ("\x81".b * (Canon::Cbor::MAX_DEPTH + 1)) + "\x00".b
    expect { Canon::Cbor.parse(too_deep) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:cbor_depth)
      }
  end
end
