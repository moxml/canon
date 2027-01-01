# frozen_string_literal: true

require "spec_helper"
require "json"
require "openssl"

# Review gate for
# docs/_references/agent-payload-canonicalization.adoc: the document
# must match shipped behavior (the review-gate pattern used by
# jcs_spec_review_spec.rb and cbor_canonical_form_spec.rb). The values
# asserted here are recomputed from the shipped implementation and the
# shared vector file.
RSpec.describe "agent-payload-canonicalization document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/agent-payload-canonicalization.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:doc_compact) { doc.gsub(/\s+/, "") }
  let(:doc_normalized) { doc.gsub(/\s+/, " ") }
  let(:vectors) do
    JSON.parse(
      File.read(File.expand_path("../../fixtures/agent_payload/vectors.json", __dir__)),
    )
  end

  def unhex(text)
    [text.gsub(/\s+/, "")].pack("H*")
  end

  it "exists and cites the RFC and specification anchors" do
    expect(File.exist?(doc_path)).to be(true)
    [
      "RFC 8785", "RFC 7493", "RFC 7638", "RFC 7515", "RFC 8949",
      "RFC 9052", "C2PA 2.2", "Section 4.2.1", "moxml/canon#480",
      "moxml/canon#448", "ECMA-262", "UTF-16 code units"
    ].each do |anchor|
      expect(doc).to include(anchor), "missing spec anchor #{anchor}"
    end
  end

  it "cites the Ruby and Rust entry points" do
    %w[
      Canon::AgentPayload.jcs_preimage
      Canon::AgentPayload.digest
      Canon::AgentPayload.cbor_canonical_form
      Canon::AgentPayload.cbor_digest
      Canon::AgentPayload.jws_signing_input
      Canon::AgentPayload.jwk_thumbprint
      Canon::AgentPayload.jwk_thumbprint_preimage
      Canon::AgentPayload::Error
      Canon::Xmldsig
      Canon::Cbor
      canon_rs::agent_payload
      jcs_preimage_bytes
      jws_signing_input_bytes
      base64url
      DEFAULT_DIGEST_ALGORITHM
    ].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
  end

  it "cites the refusal reasons and error classes" do
    %w[
      duplicate_key lone_surrogate invalid_utf8 non_finite
      integer_out_of_range malformed_json
      Canon::CborDuplicateKeyError Canon::CborParseError
      Error::JsonDuplicateKey Error::JcsNonFiniteNumber
      Error::JcsIntegerOutOfRange
    ].each do |token|
      expect(doc).to include(token), "refusal token #{token} not documented"
    end
  end

  it "documents all five agent-payload recipes and the CLI boundary" do
    [
      "A2A Agent Card", "MCP", "VERNOT", "SCITT", "x402", "C2PA",
      "canon digest", "No new CLI format is required"
    ].each do |token|
      expect(doc).to include(token), "recipe token #{token} not documented"
    end
  end

  it "cites the vendored vectors, provenance and follow-up" do
    %w[
      spec/fixtures/agent_payload/vectors.json
      tests/fixtures/agent_payload/vectors.json
      PROVENANCE.md
      canon-agent-payload-vectors/1
      conformance.json
    ].each do |token|
      expect(doc).to include(token), "vector token #{token} not documented"
    end
    %w[
      a2a-agent-card vernot-signed-message-envelope x402-payment-receipt
      scitt-signed-statement raw-octet-payload-signing-input
      cose-protected-header-es256 cose-protected-header-eddsa-kid
      cose-sig-structure-es256 c2pa-claim-synthetic
    ].each do |id|
      expect(doc).to include(id), "vector id #{id} not documented"
    end
  end

  it "states and exercises the RFC 8785 tie-break, -0 and UTF-16 laws" do
    tie = [0x43143ff3c1cb0959].pack("Q>").unpack1("G")
    expect(tie).to eq(1424953923781206.25)
    expect(Canon::AgentPayload.jcs_preimage([tie]))
      .to eq("[1424953923781206.2]")
    expect(doc).to include("1424953923781206.2")
    expect(doc_normalized).to include("round to the closest even value")

    expect(Canon::AgentPayload.jcs_preimage([-0.0])).to eq("[0]")
    expect(doc).to include("-0.0")

    utf16 = vectors["jcs_vectors"].find do |entry|
      entry["id"] == "utf16-order-supplementary-vs-bmp"
    end
    keys = JSON.parse(utf16["canonical"]).keys
    expect(keys.index("\u{10000}")).to be < keys.index("\u{1F600}")
    expect(keys.index("\u{1F600}")).to be < keys.index("\uE000")
    expect(keys.index("\uE000")).to be < keys.index("\uFFFD")
    expect(doc).to include("U+10000")
    expect(doc).to include("U+FFFD")
  end

  it "exercises the documented RFC 8785 worked-example and JWK values" do
    worked = vectors["jcs_vectors"].find do |entry|
      entry["id"].include?("worked-example")
    end
    expect(Canon::AgentPayload.digest(worked["input"])).to eq(worked["sha256"])
    expect(worked["sha256"])
      .to eq("2d5e01a318d0f0879ab568c4be289c8b1f64ef8921a53c6277d5e069978baacb")
    expect(doc).to include(worked["sha256"])

    rsa = vectors["jwk_thumbprints"].find do |entry|
      entry["id"] == "rfc7638-3.1-rsa"
    end
    expect(Canon::AgentPayload.jwk_thumbprint(rsa["jwk"]))
      .to eq("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
    expect(doc).to include("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
  end

  it "exercises every documented payload digest and JWS signing input" do
    vectors["payloads"].each do |entry|
      expect(Canon::AgentPayload.digest(entry["input"]))
        .to eq(entry["sha256"]), entry["id"]
      expect(doc).to include(entry["sha256"]), "digest for #{entry['id']}"
    end
    raw = vectors["jws_vectors"].find do |entry|
      entry["id"] == "raw-octet-payload-signing-input"
    end
    header = Canon::JsonParsing.parse(raw["header"])
    bytes = unhex(raw["payload_hex"])
    expect(Canon::AgentPayload.jws_signing_input(header, bytes))
      .to eq(raw["signing_input"])
    expect(doc).to include(raw["signing_input"])
  end

  it "exercises every documented CBOR canonical form and digest" do
    vectors["cbor_vectors"].each do |entry|
      canonical = Canon::AgentPayload.cbor_canonical_form(unhex(entry["input_hex"]))
      expect(canonical.unpack1("H*")).to eq(entry["canonical_hex"]), entry["id"]
      expect(OpenSSL::Digest::SHA256.hexdigest(canonical)).to eq(entry["sha256"])
      expect(doc_compact)
        .to include(entry["canonical_hex"]), "canonical hex for #{entry['id']}"
      expect(doc).to include(entry["sha256"]), "digest for #{entry['id']}"
    end
  end

  it "documents the A2A receipt, JWS, Agent Card and PQ delegation API" do
    %w[
      Canon::AgentPayload::SignedReceipt
      Canon::AgentPayload::AgentCard
      Canon::AgentPayload::Jws
      Canon::AgentPayload::PqDelegation
      Canon::AgentPayload::Sha3
      signed_receipts_vectors.json
      delegation_vectors.json
      PQ-AGENTIC-DELEGATION-V1
      UNVERIFIABLE_KEY
      shake256:
      AgentCardSignature
      ML-DSA-65
      PS512
      moxml/canon#524
    ].each do |token|
      expect(doc).to include(token), "new entry point #{token} not documented"
    end
  end
end
