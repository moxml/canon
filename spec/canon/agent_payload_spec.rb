# frozen_string_literal: true

require "spec_helper"
require "json"
require "openssl"
require "support/ractor_worker"

# Agent-payload canonicalization conformance vectors (moxml/canon#480).
#
# Drives spec/fixtures/agent_payload/vectors.json (byte-identical to
# canon-rs tests/fixtures/agent_payload/vectors.json): RFC 8785 JCS
# vectors and refusals, RFC 7638 JWK thumbprints, synthetic
# A2A/VERNOT/x402/SCITT payload preimages, JWS signing inputs and
# deterministic CBOR claims. Expected values were computed by the
# shipped implementations and cross-verified between Ruby and canon-rs;
# see PROVENANCE.md beside the fixture.
#
# The vector groups are case-counted for the published conformance
# matrix (moxml/canon#409): `AgentPayloadGate` drives the same fixture
# the assertions below run over.
module AgentPayloadGate
  ROOT = File.expand_path("../fixtures/agent_payload/vectors.json", __dir__).freeze

  GROUPS = %w[
    jcs_vectors jcs_number_vectors jcs_number_text_vectors jcs_refusals
    jwk_thumbprints payloads jws_vectors cbor_vectors cbor_refusals
  ].freeze

  module_function

  def vectors
    @vectors ||= ::JSON.parse(File.read(ROOT))
  end

  def unhex(text)
    [text.gsub(/\s+/, "")].pack("H*")
  end

  def float_value(name)
    case name
    when "NaN" then Float::NAN
    when "Infinity" then Float::INFINITY
    when "-Infinity" then -Float::INFINITY
    else raise "unknown float literal #{name}"
    end
  end

  def outcome_jcs(entry)
    canonical = entry["canonical"]
    return :failed unless Canon::AgentPayload.jcs_preimage(entry["input"]) == canonical
    return :failed unless Canon::AgentPayload.digest(entry["input"]) == entry["sha256"]
    return :failed unless Canon::Json::JCS.canonicalize(entry["input"]) == canonical

    Canon::AgentPayload.jcs_preimage(canonical) == canonical ? :passed : :failed
  end

  def outcome_jcs_number(entry)
    value = [entry["ieee754"]].pack("H*").unpack1("G")
    expected = "[#{entry['canonical']}]"
    Canon::AgentPayload.jcs_preimage([value]) == expected ? :passed : :failed
  end

  def outcome_refusal(entry)
    input = case entry["input_type"]
            when "json_text" then entry["input"]
            when "bytes" then unhex(entry["input_hex"])
            when "float" then [float_value(entry["input"])]
            else raise "unknown input_type #{entry['input_type']}"
            end
    Canon::AgentPayload.jcs_preimage(input)
    :failed
  rescue Canon::AgentPayload::Error => e
    e.reason == entry["reason"].to_sym ? :passed : :failed
  end

  def outcome_jwk(entry)
    unless Canon::AgentPayload.jwk_thumbprint_preimage(entry["jwk"]) == entry["canonical"]
      return :failed
    end

    Canon::AgentPayload.jwk_thumbprint(entry["jwk"]) == entry["thumbprint"] ? :passed : :failed
  end

  def outcome_payload(entry)
    return :failed unless Canon::AgentPayload.jcs_preimage(entry["input"]) == entry["canonical"]

    Canon::AgentPayload.digest(entry["input"]) == entry["sha256"] ? :passed : :failed
  end

  def outcome_jws(entry)
    header = Canon::JsonParsing.parse(entry["header"])
    payload = if entry["payload_canonical"]
                Canon::JsonParsing.parse(entry["payload"])
              else
                unhex(entry["payload_hex"]).force_encoding(Encoding::UTF_8)
              end
    Canon::AgentPayload.jws_signing_input(header, payload) == entry["signing_input"] ? :passed : :failed
  end

  def outcome_cbor(entry)
    input = unhex(entry["input_hex"])
    canonical = unhex(entry["canonical_hex"])
    return :failed unless Canon::AgentPayload.cbor_canonical_form(input) == canonical

    Canon::AgentPayload.cbor_digest(input) == entry["sha256"] ? :passed : :failed
  end

  def outcome_cbor_refusal(entry)
    expected = {
      "duplicate_key" => Canon::CborDuplicateKeyError,
      "invalid_utf8" => Canon::CborParseError,
      "malformed_cbor" => Canon::CborParseError,
    }.fetch(entry["reason"])
    Canon::AgentPayload.cbor_canonical_form(unhex(entry["input_hex"]))
    :failed
  rescue Canon::CborError => e
    e.is_a?(expected) ? :passed : :failed
  end

  def outcome(group, entry)
    case group
    when "jcs_vectors" then outcome_jcs(entry)
    when "jcs_number_vectors" then outcome_jcs_number(entry)
    when "jcs_number_text_vectors"
      Canon::AgentPayload.jcs_preimage(entry["input"]) == entry["canonical"] ? :passed : :failed
    when "jcs_refusals" then outcome_refusal(entry)
    when "jwk_thumbprints" then outcome_jwk(entry)
    when "payloads" then outcome_payload(entry)
    when "jws_vectors" then outcome_jws(entry)
    when "cbor_vectors" then outcome_cbor(entry)
    when "cbor_refusals" then outcome_cbor_refusal(entry)
    else :failed
    end
  rescue StandardError
    :failed
  end

  def record_conformance
    outcomes = GROUPS.flat_map do |group|
      Array(vectors[group]).map { |entry| outcome(group, entry) }
    end
    ConformanceRegistry.record(
      suite: "agent-payload canonicalization vectors",
      lane: "agent-payload: Canon::AgentPayload",
      total: outcomes.length,
      passed: outcomes.count(:passed),
      notes: "shared canon/canon-rs vectors: RFC 8785 JCS, RFC 7638 JWK " \
             "thumbprints, JWS signing inputs and deterministic CBOR claims",
    )
  end
end

RSpec.describe Canon::AgentPayload do
  include RactorWorkerSupport

  let(:vectors) do
    JSON.parse(File.read(File.expand_path("../fixtures/agent_payload/vectors.json", __dir__)))
  end

  def hex(bytes)
    bytes.unpack1("H*")
  end

  def unhex(text)
    [text.gsub(/\s+/, "")].pack("H*")
  end

  def sha256_hex(bytes)
    OpenSSL::Digest::SHA256.hexdigest(bytes)
  end

  def base64url(bytes)
    [bytes].pack("m0").tr("+/", "-_").delete("=")
  end

  def float_value(name)
    case name
    when "NaN" then Float::NAN
    when "Infinity" then Float::INFINITY
    when "-Infinity" then -Float::INFINITY
    else raise "unknown float literal #{name}"
    end
  end

  def capture_error
    yield
    raise "expected Canon::AgentPayload::Error"
  rescue Canon::AgentPayload::Error => e
    e
  end

  describe "the shared vector fixture" do
    it "carries the agent-payload schema and a provenance document" do
      expect(vectors["schema"]).to eq("canon-agent-payload-vectors/1")
      expect(vectors["provenance"]).to eq("PROVENANCE.md")
      provenance = File.read(
        File.expand_path("../fixtures/agent_payload/PROVENANCE.md", __dir__),
      )
      expect(provenance).to include("moxml/canon#480")
      expect(provenance).to include("canon-rs")
    end
  end

  it "records the agent-payload conformance matrix row" do
    expect(AgentPayloadGate::GROUPS.sum do |group|
      Array(AgentPayloadGate.vectors[group]).length
    end).to eq(75)
    AgentPayloadGate.record_conformance if ConformanceRegistry.enabled?
  end

  describe "RFC 8785 JCS vectors" do
    it "canonicalizes every vector from JSON text and from a parsed graph" do
      vectors["jcs_vectors"].each do |entry|
        id = entry["id"]
        input = entry["input"]
        canonical = entry["canonical"]
        expect(described_class.jcs_preimage(input)).to eq(canonical), id
        expect(Canon::Json::JCS.canonicalize(input)).to eq(canonical), id
        parsed = Canon::JsonParsing.parse(input)
        expect(described_class.jcs_preimage(parsed)).to eq(canonical), id
        expect(described_class.jcs_preimage(canonical)).to eq(canonical), id
        expect(described_class.digest(input)).to eq(entry["sha256"]), id
        expect(described_class.digest(parsed)).to eq(entry["sha256"]), id
        expect(sha256_hex(canonical)).to eq(entry["sha256"]), id
        if entry["canonical_hex"]
          expect(hex(canonical)).to eq(entry["canonical_hex"]), id
        end
      end
    end

    it "matches every RFC 8785 Appendix B number sample" do
      vectors["jcs_number_vectors"].each do |entry|
        value = [entry["ieee754"]].pack("H*").unpack1("G")
        expected = "[#{entry['canonical']}]"
        expect(described_class.jcs_preimage([value])).to eq(expected), entry["id"]
        expect(Canon::Json::JCS.canonicalize([value])).to eq(expected), entry["id"]
      end
    end

    it "normalizes the ECMA-262 number boundaries from JSON text" do
      vectors["jcs_number_text_vectors"].each do |entry|
        expect(described_class.jcs_preimage(entry["input"]))
          .to eq(entry["canonical"]), entry["id"]
      end
    end
  end

  describe "non-I-JSON refusals" do
    it "refuses every vector with the documented reason" do
      vectors["jcs_refusals"].each do |entry|
        error = case entry["input_type"]
                when "json_text"
                  capture_error { described_class.jcs_preimage(entry["input"]) }
                when "bytes"
                  capture_error do
                    described_class.jcs_preimage(unhex(entry["input_hex"]))
                  end
                when "float"
                  capture_error do
                    described_class.jcs_preimage([float_value(entry["input"])])
                  end
                else
                  raise "unknown input_type #{entry['input_type']}"
                end
        expect(error.reason).to eq(entry["reason"].to_sym), entry["id"]
        expect(error.message).not_to be_empty
      end
    end

    it "refuses invalid UTF-8 in object graph strings and keys" do
      bad = "\xFF".b
      expect(capture_error { described_class.jcs_preimage({ "k" => bad }) }.reason)
        .to eq(:invalid_utf8)
      expect(capture_error { described_class.jcs_preimage({ bad => 1 }) }.reason)
        .to eq(:invalid_utf8)
      utf16_key = "key".encode(Encoding::UTF_16LE)
      expect(capture_error { described_class.jcs_preimage({ utf16_key => 1 }) }.reason)
        .to eq(:invalid_utf8)
    end

    it "refuses duplicate normalized keys in a Ruby Hash" do
      error = capture_error { described_class.jcs_preimage({ "a" => 1, :a => 2 }) }
      expect(error.reason).to eq(:duplicate_key)
    end

    it "refuses non-JSON values and non-string/symbol keys" do
      [
        -> { described_class.jcs_preimage({ "a" => Object.new }) },
        -> { described_class.jcs_preimage({ 1 => "a" }) },
        -> { described_class.jcs_preimage(Object.new) },
      ].each do |call|
        expect(capture_error(&call).reason).to eq(:invalid_input)
      end
    end

    it "does not mistake an escaped backslash for a surrogate escape" do
      input = '{"k":"\\\\ud800"}'
      expect(described_class.jcs_preimage(input)).to eq(input)
    end

    it "accepts a paired surrogate escape as one astral code point" do
      expect(described_class.jcs_preimage('{"k":"\ud83d\ude00"}'))
        .to eq("{\"k\":\"\u{1F600}\"}")
    end
  end

  describe "RFC 7638 JWK thumbprints" do
    it "computes every vector's preimage, thumbprint and digest" do
      vectors["jwk_thumbprints"].each do |entry|
        id = entry["id"]
        jwk = entry["jwk"]
        expect(described_class.jwk_thumbprint_preimage(jwk))
          .to eq(entry["canonical"]), id
        expect(described_class.jwk_thumbprint(jwk)).to eq(entry["thumbprint"]), id
        expect(described_class.jwk_thumbprint(jwk, digest: :sha256))
          .to eq(entry["thumbprint"]), id
        expect(sha256_hex(entry["canonical"])).to eq(entry["sha256"]), id
        expect(base64url(OpenSSL::Digest.digest("sha256", entry["canonical"])))
          .to eq(entry["thumbprint"]), id
        symbolized = jwk.transform_keys(&:to_sym)
        expect(described_class.jwk_thumbprint(symbolized))
          .to eq(entry["thumbprint"]), "#{id} (symbol keys)"
      end
    end

    it "pins the RFC 7638 §3.1 RSA thumbprint" do
      expect(described_class.jwk_thumbprint(vectors["jwk_thumbprints"].first["jwk"]))
        .to eq("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
    end

    it "supports another digest algorithm" do
      jwk = vectors["jwk_thumbprints"].first["jwk"]
      canonical = described_class.jwk_thumbprint_preimage(jwk)
      expected = base64url(OpenSSL::Digest.digest("sha384", canonical))
      expect(described_class.jwk_thumbprint(jwk, digest: :sha384))
        .to eq(expected)
    end

    it "refuses malformed JWKs" do
      [
        {},
        { "kty" => "RSA", "n" => "AQAB" },
        { "kty" => "WEIRD", "x" => "AQAB" },
        { "kty" => "oct", "k" => "" },
        { "kty" => "oct", "k" => 1 },
        "not-a-hash",
      ].each do |jwk|
        expect { described_class.jwk_thumbprint(jwk) }
          .to raise_error(Canon::AgentPayload::Error)
        expect { described_class.jwk_thumbprint_preimage(jwk) }
          .to raise_error(Canon::AgentPayload::Error)
      end
    end
  end

  describe "synthetic agent payloads" do
    it "produces the canonical preimage and SHA-256 digest for every payload" do
      vectors["payloads"].each do |entry|
        id = entry["id"]
        input = entry["input"]
        canonical = entry["canonical"]
        expect(described_class.jcs_preimage(input)).to eq(canonical), id
        parsed = Canon::JsonParsing.parse(input)
        expect(described_class.jcs_preimage(parsed)).to eq(canonical), id
        expect(described_class.digest(input)).to eq(entry["sha256"]), id
        expect(described_class.digest(parsed)).to eq(entry["sha256"]), id
        expect(Canon::Json::JCS.canonicalize(input)).to eq(canonical), id
        expect(sha256_hex(canonical)).to eq(entry["sha256"]), id
        expect(described_class.jcs_preimage(canonical)).to eq(canonical), id
      end
    end

    it "covers the A2A, VERNOT, x402 and SCITT payload kinds" do
      expect(vectors["payloads"].map { |payload| payload["kind"] })
        .to eq(%w[a2a_agent_card vernot_envelope x402_receipt scitt_statement])
      vectors["payloads"].each { |payload| expect(payload["synthetic"]).to be(true) }
    end
  end

  describe "JWS signing inputs" do
    it "matches every vector from parsed objects and symbol-keyed headers" do
      vectors["jws_vectors"].each do |entry|
        id = entry["id"]
        header = Canon::JsonParsing.parse(entry["header"])
        expect(described_class.jcs_preimage(header)).to eq(entry["header_canonical"]), id
        if entry["payload_canonical"]
          payload = Canon::JsonParsing.parse(entry["payload"])
          expect(described_class.jcs_preimage(payload))
            .to eq(entry["payload_canonical"]), id
          expect(described_class.jws_signing_input(header, payload))
            .to eq(entry["signing_input"]), id
          expect(described_class.jws_signing_input(header, entry["payload_canonical"]))
            .to eq(entry["signing_input"]), "#{id} (raw payload octets)"
          symbolized_header = header.transform_keys(&:to_sym)
          symbolized_payload = payload.transform_keys(&:to_sym)
          expect(described_class.jws_signing_input(symbolized_header, symbolized_payload))
            .to eq(entry["signing_input"]), "#{id} (symbol keys)"
        else
          bytes = unhex(entry["payload_hex"]).force_encoding(Encoding::UTF_8)
          expect(bytes).to eq(entry["payload_text"])
          expect(described_class.jws_signing_input(header, bytes))
            .to eq(entry["signing_input"]), id
        end
      end
    end

    it "refuses a non-Hash header and a non-payload" do
      expect { described_class.jws_signing_input(["alg"], "x") }
        .to raise_error(Canon::AgentPayload::Error)
      expect { described_class.jws_signing_input({ "alg" => "ES256" }, 42) }
        .to raise_error(Canon::AgentPayload::Error)
    end

    it "refuses non-I-JSON headers and payloads with reasons" do
      finite_error = capture_error do
        described_class.jws_signing_input({ "alg" => Float::NAN }, "x")
      end
      expect(finite_error.reason).to eq(:non_finite)
      duplicate_error = capture_error do
        described_class.jws_signing_input({ "a" => 1, :a => 2 }, "x")
      end
      expect(duplicate_error.reason).to eq(:duplicate_key)
      header_utf8_error = capture_error do
        described_class.jws_signing_input({ "alg" => "\xFF".b }, "x")
      end
      expect(header_utf8_error.reason).to eq(:invalid_utf8)
      payload_utf8_error = capture_error do
        described_class.jws_signing_input({ "alg" => "ES256" }, { "k" => "\xFF".b })
      end
      expect(payload_utf8_error.reason).to eq(:invalid_utf8)
    end
  end

  describe "deterministic CBOR claims" do
    it "matches every CBOR vector's canonical bytes and digest" do
      vectors["cbor_vectors"].each do |entry|
        id = entry["id"]
        input = unhex(entry["input_hex"])
        canonical = unhex(entry["canonical_hex"])
        expect(described_class.cbor_canonical_form(input)).to eq(canonical), id
        expect(Canon::Cbor.canonical_form(input)).to eq(canonical), id
        expect(described_class.cbor_digest(input)).to eq(entry["sha256"]), id
        expect(Canon::Cbor.canonical_digest(input)).to eq(entry["sha256"]), id
        expect(sha256_hex(canonical)).to eq(entry["sha256"]), id
        expect(described_class.cbor_digest(canonical)).to eq(entry["sha256"]), id
        expect { Canon::Cbor.parse_strict(canonical) }.not_to raise_error
      end
    end

    it "refuses malformed and duplicate-key CBOR with the Cbor error classes" do
      expected_classes = {
        "duplicate_key" => Canon::CborDuplicateKeyError,
        "invalid_utf8" => Canon::CborParseError,
        "malformed_cbor" => Canon::CborParseError,
      }
      vectors["cbor_refusals"].each do |entry|
        input = unhex(entry["input_hex"])
        expected = expected_classes.fetch(entry["reason"])
        expect { described_class.cbor_canonical_form(input) }
          .to raise_error(expected), entry["id"]
        expect { described_class.cbor_digest(input) }
          .to raise_error(expected), entry["id"]
        expect { Canon::Cbor.canonical_form(input) }
          .to raise_error(expected), entry["id"]
      end
    end

    it "refuses non-String CBOR input" do
      expect { described_class.cbor_digest(42) }
        .to raise_error(Canon::AgentPayload::Error)
      expect { described_class.cbor_canonical_form(42) }
        .to raise_error(Canon::AgentPayload::Error)
    end
  end

  if defined?(Canon::Xmldsig)
    describe "Canon::Xmldsig delegation" do
      it "uses the XMLDSig toolkit's JWS and JWK helpers" do
        header = { "alg" => "ES256", "typ" => "JOSE" }
        payload = { "b" => 1, "a" => 2 }
        expect(described_class.jws_signing_input(header, payload))
          .to eq(Canon::Xmldsig.jcs_signing_input(header, payload))
        jwk = vectors["jwk_thumbprints"].first["jwk"]
        expect(described_class.jwk_thumbprint(jwk))
          .to eq(Canon::Xmldsig.jwk_thumbprint(jwk))
      end
    end
  end

  describe "from a worker Ractor" do
    it "canonicalizes and digests agent payloads with no unshareable state" do
      script = <<~'RUBY'
        Canon::AgentPayload
        Canon::Json::JCS
        Canon::Cbor
        if defined?(Canon::Xmldsig)
          Canon::Xmldsig
          Canon::Xmldsig::Jws
          Canon::Xmldsig::Hashing
        end
        expected = [
          Canon::AgentPayload.jcs_preimage({ "b" => 1, "a" => 2 }),
          Canon::AgentPayload.digest({ "b" => 1, "a" => 2 }),
          Canon::AgentPayload.jws_signing_input({ "alg" => "ES256" }, { "b" => 1, "a" => 2 }),
          Canon::AgentPayload.jwk_thumbprint({ "kty" => "oct", "k" => "AQAB" }),
          Canon::AgentPayload.cbor_digest(["a2012603706170706c69636174696f6e2f6a736f6e"].pack("H*")),
        ]
        got = worker_value(Ractor.new do
          [
            Canon::AgentPayload.jcs_preimage({ "b" => 1, "a" => 2 }),
            Canon::AgentPayload.digest({ "b" => 1, "a" => 2 }),
            Canon::AgentPayload.jws_signing_input({ "alg" => "ES256" }, { "b" => 1, "a" => 2 }),
            Canon::AgentPayload.jwk_thumbprint({ "kty" => "oct", "k" => "AQAB" }),
            Canon::AgentPayload.cbor_digest(["a2012603706170706c69636174696f6e2f6a736f6e"].pack("H*")),
          ]
        end)
        raise "worker disagrees: #{got.inspect}" unless got == expected
        puts "RACTOR_OK"
      RUBY
      out, status = run_worker_script(script)
      expect_worker_ok(out, status)
    end
  end
end
