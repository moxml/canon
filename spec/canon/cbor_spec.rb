# frozen_string_literal: true

require "spec_helper"
require "openssl"

# Deterministic CBOR (RFC 8949 Section 4.2.1) tests.
#
# Vector provenance: every vector in the appendix_a_* examples is taken
# verbatim from RFC 8949 Appendix A, "Examples of Encoded CBOR Data
# Items" (Table 6). The non-preferred float and indefinite-length
# normalization expectations follow RFC 8949 Section 4.2.1. The
# map-key ordering vector follows the example list in RFC 8949
# Section 4.2.1. Ported from canon-rs tests/cbor.rs (moxml/canon#445).
#
# The three Appendix A vector families are case-counted for the
# published conformance matrix (moxml/canon#409): `CborSuiteGate`
# drives the same lists the assertions below run over.
module CborSuiteGate
  # RFC 8949 Appendix A vectors that are already deterministically
  # encoded: the canonical form is the vector itself, parse_strict
  # accepts it, and re-encoding reproduces the exact bytes.
  DETERMINISTIC = %w[
    00 01 0a 17 1818 1819 1864 1903e8
    1a000f4240 1b000000e8d4a51000 1bffffffffffffffff
    c249010000000000000000 3bffffffffffffffff
    c349010000000000000000 20 29 3863 3903e7
    f90000 f98000 f93c00 fb3ff199999999999a f93e00
    f97bff fa47c35000 fa7f7fffff fb7e37e43c8800759c
    f90001 f90400 f9c400 fbc010666666666666 f97c00
    f97e00 f9fc00 f4 f5 f6 f7 f0 f8ff
    c074323031332d30332d32315432303a30343a30305a
    c11a514b67b0 c1fb41d452d9ec200000 d74401020304
    d818456449455446
    d82076687474703a2f2f7777772e6578616d706c652e636f6d
    40 4401020304 60 6161 6449455446 62225c
    62c3bc 63e6b0b4 64f0908591 80 83010203
    8301820203820405
    98190102030405060708090a0b0c0d0e0f101112131415161718181819
    a0 a201020304 a26161016162820203 826161a161626163
    a56161614161626142616361436164614461656145
  ].freeze

  # RFC 8949 Appendix A non-preferred floating-point encodings normalize
  # to the shortest form (and the canonical half-precision NaN).
  FLOAT_NORMALIZATIONS = [
    ["fa7f800000", "f97c00"], ["fa7fc00000", "f97e00"],
    ["faff800000", "f9fc00"], ["fb7ff0000000000000", "f97c00"],
    ["fb7ff8000000000000", "f97e00"], ["fbfff0000000000000", "f9fc00"],
    ["fbfff8000000000000", "f97e00"]
  ].freeze

  # RFC 8949 Appendix A indefinite-length vectors normalize to the
  # equivalent definite-length canonical form.
  INDEFINITE_NORMALIZATIONS = [
    ["5f42010243030405ff", "450102030405"],
    ["7f657374726561646d696e67ff", "6973747265616d696e67"],
    ["9fff", "80"], ["9f018202039f0405ffff", "8301820203820405"],
    ["9f01820203820405ff", "8301820203820405"],
    ["83018202039f0405ff", "8301820203820405"],
    ["83019f0203ff820405", "8301820203820405"],
    ["9f0102030405060708090a0b0c0d0e0f101112131415161718181819ff",
     "98190102030405060708090a0b0c0d0e0f101112131415161718181819"],
    ["bf61610161629f0203ffff", "a26161016162820203"],
    ["826161bf61626163ff", "826161a161626163"],
    ["bf6346756ef563416d7421ff", "a263416d74216346756ef5"]
  ].freeze

  module_function

  def outcome_deterministic(vector)
    bytes = [vector].pack("H*")
    canonical = Canon::Cbor.canonical_form(bytes)
    return :failed unless canonical.unpack1("H*") == vector

    parsed = Canon::Cbor.parse_strict(bytes)
    return :failed unless Canon::Cbor.encode_deterministic(parsed).unpack1("H*") == vector

    Canon::Cbor.parse(bytes) == parsed ? :passed : :failed
  rescue StandardError
    :failed
  end

  def outcome_normalization(input, expected)
    Canon::Cbor.canonical_form([input].pack("H*")).unpack1("H*") == expected ? :passed : :failed
  rescue StandardError
    :failed
  end

  def outcome_map_key_order
    keys = [
      Canon::Cbor::Value.unsigned(10), Canon::Cbor::Value.unsigned(100),
      Canon::Cbor::Value.negative(0), Canon::Cbor::Value.text("z"),
      Canon::Cbor::Value.text("aa"),
      Canon::Cbor::Value.array([Canon::Cbor::Value.unsigned(100)]),
      Canon::Cbor::Value.array([Canon::Cbor::Value.negative(0)]),
      Canon::Cbor::Value.boolean(false), Canon::Cbor::Value.text("☃"),
      Canon::Cbor::Value.boolean(true), Canon::Cbor::Value.null
    ]
    sorted_hex = %w[0a 1864 20 617a 626161 63e29883 811864 8120 f4 f5 f6]
    encoded = Canon::Cbor.encode_deterministic(
      Canon::Cbor::Value.map(keys.reverse.map { |key| [key, Canon::Cbor::Value.unsigned(0)] }),
    )
    expected = format("%02x", 0xa0 | keys.length) +
      sorted_hex.map { |key| "#{key}00" }.join
    Canon::Cbor.canonical_form(encoded).unpack1("H*") == expected ? :passed : :failed
  rescue StandardError
    :failed
  end

  def record_conformance
    outcomes = DETERMINISTIC.map { |vector| outcome_deterministic(vector) } +
      FLOAT_NORMALIZATIONS.map { |input, expected| outcome_normalization(input, expected) } +
      INDEFINITE_NORMALIZATIONS.map { |input, expected| outcome_normalization(input, expected) } +
      [outcome_map_key_order]
    ConformanceRegistry.record(
      suite: "CBOR deterministic encoding (RFC 8949)",
      lane: "cbor: Canon::Cbor",
      total: outcomes.length,
      passed: outcomes.count(:passed),
      notes: "RFC 8949 Appendix A: #{DETERMINISTIC.length} deterministic fixed points, " \
             "#{FLOAT_NORMALIZATIONS.length} non-preferred float normalizations, " \
             "#{INDEFINITE_NORMALIZATIONS.length} indefinite-length normalizations, " \
             "1 map-key ordering example",
    )
  end
end

RSpec.describe Canon::Cbor do
  def hex(text)
    clean = text.gsub(/\s+/, "")
    raise "hex length is even: #{text}" unless clean.length.even?

    [clean].pack("H*")
  end

  def to_hex(bytes)
    bytes.unpack1("H*")
  end

  def canonical_hex(input)
    to_hex(described_class.canonical_form(hex(input)))
  end

  def double_from_bits(bits)
    [bits].pack("Q>").unpack1("G")
  end

  def cbv
    Canon::Cbor::Value
  end

  # RFC 8949 Appendix A vectors that are already deterministically
  # encoded: the canonical form is the vector itself, parse_strict
  # accepts it, and re-encoding reproduces the exact bytes.
  it "keeps the Appendix A deterministic vectors as fixed points" do
    vectors = CborSuiteGate::DETERMINISTIC
    vectors.each do |vector|
      bytes = hex(vector)
      expect(to_hex(described_class.canonical_form(bytes))).to eq(vector)
      parsed = described_class.parse_strict(bytes)
      expect(to_hex(described_class.encode_deterministic(parsed))).to eq(vector)
      expect(described_class.parse(bytes)).to eq(parsed)
    end
    CborSuiteGate.record_conformance if ConformanceRegistry.enabled?
  end

  # RFC 8949 Appendix A non-preferred floating-point encodings normalize
  # to the shortest form (and the canonical half-precision NaN).
  it "normalizes Appendix A non-preferred floats to the shortest form" do
    cases = CborSuiteGate::FLOAT_NORMALIZATIONS
    cases.each do |input, expected|
      expect(canonical_hex(input)).to eq(expected), "normalizing #{input}"
    end
  end

  # RFC 8949 Appendix A indefinite-length vectors normalize to the
  # equivalent definite-length canonical form.
  it "normalizes Appendix A indefinite-length vectors to definite lengths" do
    cases = CborSuiteGate::INDEFINITE_NORMALIZATIONS
    cases.each do |input, expected|
      expect(canonical_hex(input)).to eq(expected), "normalizing #{input}"
      canonical = hex(expected)
      expect(described_class.parse_strict(canonical)).to be_a(Canon::Cbor::Value)
      expect(described_class.canonical_form(canonical)).to eq(canonical)
    end
  end

  # RFC 8949 Section 4.2.1 map-key ordering example: keys are sorted in
  # the bytewise lexicographic order of their deterministic encodings.
  it "sorts RFC 8949 Section 4.2.1 map keys bytewise-lexicographically" do
    keys = [
      cbv.unsigned(10), cbv.unsigned(100), cbv.negative(0), cbv.text("z"),
      cbv.text("aa"), cbv.array([cbv.unsigned(100)]),
      cbv.array([cbv.negative(0)]), cbv.boolean(false), cbv.text("☃"),
      cbv.boolean(true), cbv.null
    ]
    sorted_hex = %w[0a 1864 20 617a 626161 63e29883 811864 8120 f4 f5 f6]
    entries = keys.reverse.map { |key| [key, cbv.unsigned(0)] }
    encoded = described_class.encode_deterministic(cbv.map(entries))
    expected = format("%02x", 0xa0 | keys.length) +
      sorted_hex.map { |key| "#{key}00" }.join
    expect(to_hex(encoded)).to eq(expected)
    expect(described_class.parse_strict(encoded)).to be_a(Canon::Cbor::Value)

    input = [0xa0 | keys.length].pack("C") +
      keys.map { |key| described_class.encode_deterministic(key) + "\x00".b }.join
    expect(described_class.canonical_form(input)).to eq(encoded)
  end

  # RFC 8949 Section 4.2.1 orders map keys bytewise-lexicographically, not
  # length-first: 100 (0x1864) sorts before -1 (0x20) although -1 encodes
  # shorter.
  it "orders map keys bytewise, not length-first" do
    expect(canonical_hex("a22001186402")).to eq("a21864022001")
  end

  it "encodes floats in the shortest form that preserves the value" do
    cases = [
      [0.0, "f90000"], [-0.0, "f98000"], [1.0, "f93c00"],
      [1.5, "f93e00"], [-4.0, "f9c400"], [65504.0, "f97bff"],
      [5.960464477539063e-8, "f90001"], [0.00006103515625, "f90400"],
      [Float::INFINITY, "f97c00"], [-Float::INFINITY, "f9fc00"],
      [100_000.0, "fa47c35000"], [3.4028234663852886e+38, "fa7f7fffff"],
      [1_000_000.5, "fa49742408"], [65505.0, "fa477fe100"],
      [2.9802322387695312e-8, "fa33000000"],
      [[1].pack("N").unpack1("g"), "fa00000001"],
      [1.1, "fb3ff199999999999a"], [-4.1, "fbc010666666666666"],
      [1.0e300, "fb7e37e43c8800759c"]
    ]
    cases.each do |value, expected|
      encoded = described_class.encode_deterministic(cbv.float(value))
      expect(to_hex(encoded)).to eq(expected), "encoding #{value.inspect}"
      expect(canonical_hex(expected)).to eq(expected)
    end
  end

  it "canonicalizes every NaN payload to the half-precision quiet NaN" do
    nans = [
      Float::NAN, -Float::NAN,
      double_from_bits(0x7ff8_0000_0000_0001),
      double_from_bits(0x7ff0_0000_0000_0001),
      double_from_bits(0xfff8_0000_0000_0000)
    ]
    nans.each do |nan|
      expect(to_hex(described_class.encode_deterministic(cbv.float(nan)))).to eq("f97e00")
    end
  end

  # Exhaustive over all 65,536 half-precision bit patterns: a half
  # encoding canonicalizes to itself (except NaNs, which become
  # 0xf97e00), and no valid half value is encoded in a wider form.
  it "round-trips every half-precision bit pattern" do
    nan_bytes = [0xf9, 0x7e, 0x00].pack("C3")
    (0..0xffff).each do |bits|
      input = [0xf9, bits >> 8, bits & 0xff].pack("C3")
      canonical = described_class.canonical_form(input)
      nan = bits.allbits?(0x7c00) && bits.anybits?(0x03ff)
      expected = nan ? nan_bytes : input
      expect(canonical).to eq(expected), format("half bits %04x", bits)
    end
  end

  it "keeps negative zero and positive zero distinct" do
    expect(canonical_hex("f90000")).not_to eq(canonical_hex("f98000"))
    expect(described_class.equivalent?(hex("f90000"), hex("f98000"))).to be(false)
    diff = described_class.diff(hex("f90000"), hex("f98000"))
    expect(diff.equivalent?).to be(false)
    expect(diff.differences.length).to eq(1)
    expect(diff.differences[0].kind).to eq(:value_mismatch)
    # Both zeros are distinct map keys and sort 0.0 (f90000) before
    # -0.0 (f98000): { -0.0: 2, 0.0: 1 }.
    expect(canonical_hex("a2f9800002f9000001")).to eq("a2f9000001f9800002")
  end

  it "treats every NaN encoding as one canonical NaN" do
    variants = [
      "f97e00", "f97e01", "f9fe00", "fa7fc00000", "faffc00001",
      "fb7ff8000000000000", "fbfff8000000000000"
    ]
    variants.each do |variant|
      expect(canonical_hex(variant)).to eq("f97e00")
    end
    variants.product(variants).each do |left, right|
      expect(described_class.equivalent?(hex(left), hex(right))).to be(true)
    end
  end

  it "rejects two NaN map keys with different original encodings" do
    duplicate = [0xa2, 0xf9, 0x7e, 0x00, 0x01, 0xfa, 0x7f, 0xc0, 0x00, 0x00, 0x02]
    expect { described_class.parse(duplicate.pack("C*")) }
      .to raise_error(Canon::CborDuplicateKeyError)
  end

  it "handles the integer extremes and collapses non-preferred lengths" do
    expect(canonical_hex("3bffffffffffffffff")).to eq("3bffffffffffffffff")
    value = described_class.parse(hex("3bffffffffffffffff"))
    expect(value).to eq(cbv.negative(Canon::Cbor::UINT64_MAX))
    expect(value.to_s).to eq("-18446744073709551616")
    expect(described_class.parse(hex("1bffffffffffffffff")))
      .to eq(cbv.unsigned(Canon::Cbor::UINT64_MAX))
    expect(canonical_hex("1a00000017")).to eq("17")
    expect(canonical_hex("1b00000000000000ff")).to eq("18ff")
    expect(canonical_hex("1900ff")).to eq("18ff")
    expect(canonical_hex("3a00000017")).to eq("37")
  end

  it "preserves tags with the shortest tag-number encoding" do
    expect(canonical_hex("d90018456449455446")).to eq("d818456449455446")
    text = "d82076687474703a2f2f7777772e6578616d706c652e636f6d"
    expect(canonical_hex(text)).to eq(text)
    expect(canonical_hex("c1c000")).to eq("c1c000")
    value = described_class.parse(hex("c1c000"))
    expect(value).to eq(cbv.tag(1, cbv.tag(0, cbv.unsigned(0))))
    expect(value.to_s).to eq("1(0(0))")
    expect(described_class.equivalent?(hex("c100"), hex("c200"))).to be(false)
  end

  it "models simple values and refuses the reserved range" do
    expect(described_class.parse(hex("f0"))).to eq(cbv.simple(16))
    expect(described_class.parse(hex("f4"))).to eq(cbv.boolean(false))
    expect(described_class.parse(hex("f5"))).to eq(cbv.boolean(true))
    expect(described_class.parse(hex("f6"))).to eq(cbv.null)
    expect(described_class.parse(hex("f7"))).to eq(cbv.undefined)
    expect(described_class.parse(hex("f8ff"))).to eq(cbv.simple(255))
    expect(described_class.parse(hex("f820"))).to eq(cbv.simple(32))
    (0..19).each do |value|
      bytes = [0xe0 | value].pack("C")
      expect(described_class.parse(bytes)).to eq(cbv.simple(value))
      expect(described_class.canonical_form(bytes)).to eq(bytes)
    end
    (32..255).each do |value|
      bytes = [0xf8, value].pack("C2")
      expect(described_class.parse(bytes)).to eq(cbv.simple(value))
      expect(described_class.canonical_form(bytes)).to eq(bytes)
    end
    (24..31).each do |value|
      expect { described_class.parse([0xf8, value].pack("C2")) }
        .to raise_error(Canon::CborParseError), "0xf8 #{value} must be refused"
    end
    expect { described_class.encode_deterministic(cbv.simple(24)) }
      .to raise_error(Canon::CborEncodeError)
    expect { described_class.encode_deterministic(cbv.simple(31)) }
      .to raise_error(Canon::CborEncodeError)
  end

  it "accepts valid UTF-8 text strings and refuses invalid ones" do
    expect(canonical_hex("62c3bc")).to eq("62c3bc")
    ["6180", "61ff", "62c080", "62c3", "63eda080"].each do |input|
      expect { described_class.parse(hex(input)) }
        .to raise_error(Canon::CborParseError), "#{input} must be refused"
    end
  end

  it "validates indefinite-length forms" do
    expect(canonical_hex("5fff")).to eq("40")
    expect(canonical_hex("7fff")).to eq("60")
    expect(canonical_hex("5f40ff")).to eq("40")
    expect(canonical_hex("7f60ff")).to eq("60")
    expect(canonical_hex("9f80ff")).to eq("8180")
    expect(canonical_hex("bf616101ff")).to eq("a1616101")
  end

  it "refuses malformed indefinite-length forms" do
    [
      "5f", "7f", "9f", "bf", "bf6161", "bf6161ff", "5f6161ff",
      "7f4101ff", "5f5fffff", "7f7fffff", "5f4101", "ff", "81ff",
      "a1ff", "a16161ff"
    ].each do |input|
      expect { described_class.parse(hex(input)) }
        .to raise_error(Canon::CborParseError), "#{input} must be refused"
    end
    # Text chunks are each validated as UTF-8: a character split across
    # chunks is refused even though the concatenation would be valid.
    expect { described_class.parse(hex("7f61c361bcff")) }
      .to raise_error(Canon::CborParseError)
  end

  it "rejects malformed inputs" do
    [
      "", "18", "1901", "1a0001", "1b00000000000001", "1c", "1d", "1e",
      "3c", "5c", "7c", "9c", "bc", "dc", "fc", "1f", "3f", "df",
      "436162", "63e6b0", "6261", "8301", "a101", "c0", "fb3ff000",
      "f93c", "0000", "00ff", "5bffffffffffffffff", "9a00010000"
    ].each do |input|
      expect { described_class.parse(hex(input)) }
        .to raise_error(Canon::CborParseError), "#{input} must be refused as malformed"
    end
  end

  it "rejects duplicate map keys" do
    ["a201010102", "a20101180102", "bf616101616102ff", "a2810101810102"].each do |input|
      expect { described_class.parse(hex(input)) }
        .to raise_error(Canon::CborDuplicateKeyError), "#{input} must be refused"
    end
    # Map keys and values are both allowed to repeat across different keys.
    expect(described_class.parse(hex("a201010201"))).to be_a(Canon::Cbor::MapValue)
    model = cbv.map([[cbv.unsigned(1), cbv.unsigned(1)],
                     [cbv.unsigned(1), cbv.unsigned(2)]])
    expect { described_class.encode_deterministic(model) }
      .to raise_error(Canon::CborDuplicateKeyError)
  end

  it "accepts only deterministic encodings in parse_strict" do
    [
      "00", "f93e00", "fa47c35000", "fb3ff199999999999a", "f97e00",
      "a21864022001", "d818456449455446", "826161a161626163"
    ].each do |input|
      bytes = hex(input)
      value = described_class.parse_strict(bytes)
      expect(to_hex(described_class.encode_deterministic(value))).to eq(input)
      expect(described_class.canonical_form(bytes)).to eq(bytes)
    end
  end

  it "refuses non-deterministic encodings in parse_strict" do
    [
      "1800", "190018", "1a00000017", "1b0000000000000001", "3800",
      "5800", "7800", "9800", "b800", "d90018", "d9001845", "5fff",
      "7fff", "9fff", "bfff", "fa3f800000", "fb3ff0000000000000",
      "fa7fc00000", "fb7ff8000000000000", "f97e01", "f9fe00",
      "a201000000", "a1180100"
    ].each do |input|
      expect { described_class.parse_strict(hex(input)) }
        .to raise_error(Canon::CborNotDeterministicError), "#{input} must be refused"
    end
    # Trailing bytes are malformed, not merely non-deterministic.
    expect { described_class.parse_strict(hex("0000")) }
      .to raise_error(Canon::CborParseError)
  end

  it "enforces the nesting depth limit" do
    ok = ([0x81] * described_class::MAX_DEPTH) + [0x00]
    value = described_class.parse(ok.pack("C*"))
    expect(described_class.encode_deterministic(value)).to eq(ok.pack("C*"))

    too_deep = (([0x81] * (described_class::MAX_DEPTH + 1)) + [0x00]).pack("C*")
    expect { described_class.parse(too_deep) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:cbor_depth)
        expect(error.actual).to eq(described_class::MAX_DEPTH + 1)
      }

    model = cbv.unsigned(0)
    (described_class::MAX_DEPTH + 1).times { model = cbv.array([model]) }
    expect { described_class.encode_deterministic(model) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:cbor_depth)
      }

    nested_tags = (([0xc0] * (described_class::MAX_DEPTH + 1)) + [0x00]).pack("C*")
    expect { described_class.parse(nested_tags) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:cbor_depth)
      }
  end

  it "enforces the node count limit" do
    count = described_class::MAX_NODES + 1
    header = [0x9a, count].pack("CN")
    input = header + ("\x00".b * count)
    expect { described_class.parse(input) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:cbor_nodes)
        expect(error.limit).to eq(described_class::MAX_NODES)
      }
  end

  it "is idempotent on a mixed corpus" do
    inputs = [
      "\x00".b, hex("a26161016162820203"), hex("bf6346756ef563416d7421ff"),
      hex("5f42010243030405ff"), hex("fb3ff199999999999a"),
      hex("fa7fc00000"), hex("c1fb41d452d9ec200000"), hex("a2f9800002f9000001")
    ]
    inputs.each do |input|
      canonical = described_class.canonical_form(input)
      expect(described_class.canonical_form(canonical)).to eq(canonical)
      expect(described_class.parse_strict(canonical)).to be_a(Canon::Cbor::Value)
      parsed = described_class.parse(canonical)
      expect(described_class.encode_deterministic(parsed)).to eq(canonical)
    end
  end

  it "digests the canonical bytes with SHA-256 by default" do
    input = hex("bf6346756ef563416d7421ff")
    canonical = described_class.canonical_form(input)
    expected = OpenSSL::Digest::SHA256.hexdigest(canonical)
    expect(described_class.canonical_digest(input)).to eq(expected)
    reordered = hex("a263416d74216346756ef5")
    expect(described_class.canonical_digest(reordered)).to eq(expected)
    expect(expected).to match(/\A[0-9a-f]{64}\z/)

    sha512 = described_class.canonical_digest(input, algorithm: "sha512")
    expect(sha512).to eq(OpenSSL::Digest::SHA512.hexdigest(canonical))
    expect(sha512).not_to eq(expected)
  end

  it "defines equivalence as data-model equality" do
    expect(described_class.equivalent?(hex("a2616101616202"), hex("a2616202616101"))).to be(true)
    expect(described_class.equivalent?(hex("a2616101616202"), hex("bf616101616202ff"))).to be(true)
    expect(described_class.equivalent?(hex("1864"), hex("190064"))).to be(true)
    expect(described_class.equivalent?(hex("fa3f800000"), hex("f93c00"))).to be(true)
    expect(described_class.equivalent?(hex("5f42010243030405ff"), hex("450102030405"))).to be(true)
    expect(described_class.equivalent?(hex("7f657374726561646d696e67ff"),
                                       hex("6973747265616d696e67"))).to be(true)
    # Different types are not equivalent.
    expect(described_class.equivalent?(hex("01"), hex("f93c00"))).to be(false)
    expect(described_class.equivalent?(hex("01"), hex("f6"))).to be(false)
    # Array order matters; different tags are not equivalent.
    expect(described_class.equivalent?(hex("820102"), hex("820201"))).to be(false)
    expect(described_class.equivalent?(hex("c100"), hex("c200"))).to be(false)
    # Malformed input is an error, not false.
    expect { described_class.equivalent?(hex("ff"), hex("00")) }
      .to raise_error(Canon::CborParseError)
  end

  it "reports structured differences with paths and diagnostic values" do
    # First:  {"a": [1, 2], "b": 3}
    first = hex("a26161820102616203")
    # Second: {"a": [1, 4, 5], "c": true}
    second = hex("a26161830104056163f5")
    result = described_class.diff(first, second)
    expect(result.equivalent?).to be(false)
    summary = result.differences.map { |difference| [difference.path, difference.kind] }
    expect(summary).to eq([
                            ["/a/1", :value_mismatch],
                            ["/a/2", :extra_node],
                            ["/b", :missing_node],
                            ["/c", :extra_node],
                          ])
    expect(result.differences[0].value_a).to eq("2")
    expect(result.differences[0].value_b).to eq("4")
    expect(result.differences[1].value_b).to eq("5")
    expect(result.differences[2].value_a).to eq("3")
    expect(result.differences[3].value_b).to eq("true")
  end

  it "reports no difference for equivalent encodings" do
    reordered = hex("bf616101616202ff")
    result = described_class.diff(hex("a2616101616202"), reordered)
    expect(result.equivalent?).to be(true)
    expect(result.differences).to be_empty
  end

  it "reports type, tag and map-key mismatches" do
    mismatch = described_class.diff(hex("01"), hex("f93c00"))
    expect(mismatch.differences.length).to eq(1)
    expect(mismatch.differences[0].kind).to eq(:type_mismatch)
    expect(mismatch.differences[0].message).to include("unsigned integer")
    expect(mismatch.differences[0].message).to include("floating-point number")

    key_diff = described_class.diff(hex("a1016161"), hex("a1016162"))
    expect(key_diff.differences[0].path).to eq("/1")
    escaped = described_class.diff(hex("a163612f6201"), hex("a163612f6202"))
    expect(escaped.differences[0].path).to eq("/a~1b")

    tag_diff = described_class.diff(hex("c101"), hex("c201"))
    expect(tag_diff.differences[0].kind).to eq(:value_mismatch)
    expect(tag_diff.differences[0].message).to include("tag")
    tag_inner = described_class.diff(hex("c101"), hex("c102"))
    expect(tag_inner.differences.length).to eq(1)
    expect(tag_inner.differences[0].kind).to eq(:value_mismatch)
    expect(described_class.diff(hex("c101"), hex("c101")).equivalent?).to be(true)
  end

  it "round-trips a model containing every variant" do
    value = cbv.map([
                      [cbv.text("u"), cbv.unsigned(Canon::Cbor::UINT64_MAX)],
                      [cbv.text("n"), cbv.negative(Canon::Cbor::UINT64_MAX)],
                      [cbv.text("b"), cbv.bytes("\x00\x01\x02\xff".b)],
                      [cbv.text("a"), cbv.array([
                                                  cbv.boolean(true), cbv.boolean(false), cbv.null, cbv.undefined,
                                                  cbv.simple(16), cbv.simple(255), cbv.float(-0.0), cbv.float(Float::NAN),
                                                  cbv.tag(1, cbv.float(1_363_896_240.5))
                                                ])],
                      [cbv.negative(9), cbv.map([[cbv.unsigned(2), cbv.text("x")]])],
                    ])
    encoded = described_class.encode_deterministic(value)
    decoded = described_class.parse(encoded)
    expect(decoded).to eq(value)
    expect(described_class.parse_strict(encoded)).to eq(value)
    expect(described_class.encode_deterministic(decoded)).to eq(encoded)
    # Equality is semantic: a map built in a different key order is equal.
    reordered = cbv.map(value.entries.reverse)
    expect(decoded).to eq(reordered)
  end

  it "keeps the Rust-compatible error diagnostics" do
    expect { described_class.parse(hex("1c")) }
      .to raise_error(Canon::CborParseError, /CBOR parse error:.*reserved additional information 28.*at byte 0/)
    strict = nil
    begin
      described_class.parse_strict(hex("1800"))
    rescue Canon::CborNotDeterministicError => e
      strict = e
    end
    expect(strict.message).to include("not deterministically encoded")
    expect(strict.message).to include("non-preferred argument")
    duplicate = nil
    begin
      described_class.parse(hex("a201010102"))
    rescue Canon::CborDuplicateKeyError => e
      duplicate = e
    end
    expect(duplicate.message).to include("duplicate")
    expect(duplicate.message).to include("at byte 3")
    expect { described_class.parse(hex("")) }
      .to raise_error(Canon::CborParseError, /unexpected end of input at byte 0/)
  end

  it "keeps the canonical bytes binary and the input untouched" do
    source = hex("bf6346756ef563416d7421ff")
    source_copy = source.dup
    canonical = described_class.canonical_form(source)
    expect(canonical.encoding).to eq(Encoding::BINARY)
    expect(source).to eq(source_copy)
    expect(source.encoding).to eq(Encoding::BINARY)

    # Byte strings hold arbitrary bytes (NUL, 0xff, invalid UTF-8).
    bytes = "\x00\xff\xfe".b
    value = cbv.bytes(bytes)
    encoded = described_class.encode_deterministic(value)
    expect(encoded).to eq("\x43\x00\xff\xfe".b)
    expect(described_class.parse(encoded)).to eq(value)
    expect(described_class.parse(encoded).bytes).to eq(bytes)
    expect(value.to_s).to eq("h'00fffe'")
  end

  it "exposes the top-level Canon.cbor_* wrappers" do
    input = hex("bf6346756ef563416d7421ff")
    canonical = Canon.cbor_canonical_form(input)
    expect(canonical).to eq(described_class.canonical_form(input))
    expect(Canon.cbor_canonical_digest(input)).to eq(described_class.canonical_digest(input))
    expect(Canon.cbor_canonical_digest(input, algorithm: "sha512"))
      .to eq(described_class.canonical_digest(input, algorithm: "sha512"))
    expect(Canon.cbor_equivalent?(input, canonical)).to be(true)
    expect(Canon.cbor_diff(input, canonical).equivalent?).to be(true)
  end

  it "validates model arguments" do
    expect { cbv.unsigned(-1) }.to raise_error(ArgumentError)
    expect { cbv.unsigned(Canon::Cbor::UINT64_MAX + 1) }.to raise_error(ArgumentError)
    expect { cbv.negative(-1) }.to raise_error(ArgumentError)
    expect { cbv.text("\xff".b) }.to raise_error(ArgumentError)
    expect { cbv.float(1) }.to raise_error(ArgumentError)
    expect { cbv.simple(256) }.to raise_error(ArgumentError)
    expect { cbv.boolean(nil) }.to raise_error(ArgumentError)
    expect { cbv.array([1]) }.to raise_error(ArgumentError)
    expect { cbv.map([[cbv.unsigned(1)]]) }.to raise_error(ArgumentError)
    expect { cbv.tag(-1, cbv.null) }.to raise_error(ArgumentError)
    expect { described_class.encode_deterministic("not a value") }
      .to raise_error(Canon::CborEncodeError)
  end

  it "renders RFC 8949 Section 8 diagnostic notation" do
    expect(cbv.bytes("\x01\x02".b).to_s).to eq("h'0102'")
    expect(cbv.text("a\"\\\n\x01ü").to_s).to eq('"a\\"\\\\\\n\\u0001ü"')
    expect(cbv.array([cbv.unsigned(1), cbv.text("a")]).to_s).to eq('[1, "a"]')
    expect(cbv.map([[cbv.text("a"), cbv.unsigned(1)]]).to_s).to eq('{"a": 1}')
    expect(cbv.float(-0.0).to_s).to eq("-0.0")
    expect(cbv.float(0.0).to_s).to eq("0.0")
    expect(cbv.float(Float::NAN).to_s).to eq("NaN")
    expect(cbv.float(Float::INFINITY).to_s).to eq("Infinity")
    expect(cbv.float(-Float::INFINITY).to_s).to eq("-Infinity")
    expect(cbv.float(1.5).to_s).to eq("1.5")
    expect(cbv.simple(16).to_s).to eq("simple(16)")
    expect(cbv.null.to_s).to eq("null")
    expect(cbv.undefined.to_s).to eq("undefined")
  end

  describe "native engine fast path (moxml/canon#482)" do
    before do
      skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?
    end

    def diff_shape(result)
      result.differences.map do |difference|
        [difference.path, difference.kind, difference.message,
         difference.value_a, difference.value_b]
      end
    end

    vectors = %w[
      00 17 1818 1903e8 1a000f4240 1bffffffffffffffff 20 3863 f90000
      f98000 f97e00 fa47c35000 fb3ff199999999999a f4 f5 f6 f7 40
      4401020304 60 6161 62c3bc 80 83010203 a0 a201020304
      a26161016162820203 9fff bf61610161629f0203ffff a22001186402
    ].freeze

    vectors.each do |vector|
      it "matches the pure-Ruby lane on the RFC 8949 vector #{vector}" do
        input = hex(vector)
        pure = described_class.canonical_form(input, native: false)
        forced = described_class.canonical_form(input, native: true)
        expect(forced).to eq(pure)
        expect(described_class.canonical_form(input)).to eq(pure)
        expect(described_class.canonical_digest(input, native: true))
          .to eq(described_class.canonical_digest(input, native: false))
        expect(described_class.equivalent?(input, pure, native: true))
          .to be(true)
        expect(described_class.equivalent?(input, pure, native: false))
          .to be(true)
      end
    end

    it "produces the same structured diff from both lanes" do
      cases = [
        ["a2616101616202", "a2616103616202"],
        ["a2616101616202", "a2616202616101"],
        ["01", "f93c00"],
        ["8101", "80"],
        ["80", "8101"],
        ["a2616101616202", "a2616101616302"],
        ["c101", "c201"],
        ["c101", "c102"],
        ["820102", "83010203"],
        ["f90000", "f98000"],
      ]
      cases.each do |left_hex, right_hex|
        left = hex(left_hex)
        right = hex(right_hex)
        forced = described_class.diff(left, right, native: true)
        pure = described_class.diff(left, right, native: false)
        expect(diff_shape(forced)).to eq(diff_shape(pure))
        expect(forced.equivalent?).to eq(pure.equivalent?)
        expect(described_class.diff(left, right).equivalent?)
          .to eq(pure.equivalent?)
      end
    end

    it "keeps the pure-Ruby exception classes and messages for malformed CBOR" do
      malformed = ["", "1c", "0000", "61", "f818", "ff", "5f4100", "a201000101"]
      malformed.each do |input_hex|
        input = hex(input_hex)
        begin
          described_class.canonical_form(input, native: false)
          raise "expected pure-Ruby refusal for #{input_hex}"
        rescue StandardError => e
          expect { described_class.canonical_form(input) }
            .to raise_error(e.class, e.message)
          expect { described_class.canonical_digest(input) }
            .to raise_error(e.class, e.message)
        end
      end
    end

    it "accepts other OpenSSL digest algorithms on the native lane" do
      input = hex("bf6346756ef563416d7421ff")
      expect(described_class.canonical_digest(input, algorithm: "sha512"))
        .to eq(OpenSSL::Digest.new("sha512")
          .hexdigest(described_class.canonical_form(input, native: false)))
    end

    it "keeps the pure-Ruby ArgumentError for a non-String input" do
      expect { described_class.canonical_form(123) }
        .to raise_error(ArgumentError, /must be a String of bytes/)
    end

    it "matches the pure-Ruby lane on deterministic pseudo-random byte strings" do
      rng = Random.new(20_261_231)
      samples = Array.new(150) { rng.bytes(rng.rand(0..10)) }
      samples.each do |input|
        pure = begin
          [:ok, described_class.canonical_form(input, native: false)]
        rescue StandardError => e
          [:err, e.class, e.message]
        end
        auto = begin
          [:ok, described_class.canonical_form(input)]
        rescue StandardError => e
          [:err, e.class, e.message]
        end
        expect(auto).to eq(pure), "input #{input.unpack1('H*')}"
      end
    end

    it "validates the native option and reports the absent extension" do
      expect { described_class.canonical_form("\x00".b, native: :nope) }
        .to raise_error(Canon::Error, /Unsupported native option/)
    end
  end
end
