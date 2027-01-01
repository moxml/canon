# frozen_string_literal: true

require "spec_helper"
require "json"
require "openssl"

module A2aPayloadFixtures
  ROOT = File.expand_path("../fixtures/agent_payload", __dir__).freeze

  module_function

  def receipts
    @receipts ||= JSON.parse(
      File.read(File.join(ROOT, "a2a", "signed_receipts_vectors.json")),
    )
  end

  def delegation
    @delegation ||= JSON.parse(
      File.read(File.join(ROOT, "durga", "delegation_vectors.json")),
    )
  end

  def result_symbol(name)
    {
      "VALID" => :valid,
      "INVALID" => :invalid,
      "UNVERIFIABLE_KEY" => :unverifiable_key,
    }.fetch(name)
  end

  def reason_symbol(name)
    {
      "KEY_RESOLVED" => :key_resolved,
      "CONTENT_ID_MISMATCH" => :content_id_mismatch,
      "BAD_SIGNATURE" => :bad_signature,
      "KEY_NOT_IN_DID_DOCUMENT" => :key_not_in_did_document,
      "KEY_REVOKED" => :key_revoked,
      "DID_UNRESOLVABLE" => :did_unresolvable,
      "MALFORMED" => :malformed,
    }.fetch(name)
  end
end

RSpec.describe "A2A and agentic payload helpers (moxml/canon#524)" do
  describe Canon::AgentPayload::SignedReceipt do
    it "matches every core conformance vector" do
      vectors = A2aPayloadFixtures.receipts
      expect(vectors.fetch("cases").length).to eq(17)

      vectors.fetch("cases").each do |test_case|
        result = described_class.verify(
          test_case.fetch("receipt"),
          did_documents: test_case.fetch("did_documents"),
        )
        expect(result.code).to eq(test_case.fetch("expected")),
                               "case #{test_case['id']}"
        expect(result.reason).to eq(
          A2aPayloadFixtures.reason_symbol(test_case.fetch("reason_code")),
        ), "reason for #{test_case['id']}"
      end
    end

    it "matches every ML-DSA-65 interop vector" do
      vectors = A2aPayloadFixtures.receipts
      vectors.fetch("interop").fetch("cases").each do |test_case|
        result = described_class.verify(
          test_case.fetch("receipt"),
          trusted_public_keys: test_case.fetch("trusted_public_keys"),
        )
        expect(result.code).to eq(test_case.fetch("expected")),
                               "case #{test_case['id']}"
      end
    end

    it "computes content_id and signature preimage from the canonical bytes" do
      test_case = A2aPayloadFixtures.receipts.fetch("cases").first
      receipt = test_case.fetch("receipt")
      expect(described_class.content_id(receipt))
        .to eq(receipt.fetch("content_id"))
      expect(described_class.signature_preimage(receipt))
        .to be_a(String)
      expect(receipt.fetch("signature").fetch("sig")).to match(/\A[0-9a-f]{128}\z/)
    end

    it "seals a receipt that reproduces the published Ed25519 vector" do
      vectors = A2aPayloadFixtures.receipts
      test_case = vectors.fetch("cases").first
      body = test_case.fetch("receipt")
        .except("content_id", "signature")
      seed = [vectors.dig("test_keys", "issuer", "ed25519_seed_hex")].pack("H*")
      sealed = described_class.sign(
        body,
        private_key: seed,
        kid: vectors.dig("test_keys", "issuer", "kid"),
      )
      expect(sealed).to eq(test_case.fetch("receipt"))
      expect(described_class.verify(
        sealed, did_documents: test_case.fetch("did_documents")
      ).result).to eq(:valid)
    end

    it "seals and verifies an ML-DSA-65 receipt" do
      key = OpenSSL::PKey.generate_key("ML-DSA-65")
      public_key = key.public_to_der
      prefix = Canon::DataIntegrity::Crypto::ALGORITHMS[:mldsa65][:public_prefix]
      raw_public = public_key.byteslice(prefix.length / 2, 1952)
      encoded_public = [raw_public].pack("m0")
      sealed = described_class.sign(
        {
          "schema" => "a2a.signed-receipt/0.1",
          "issuer" => "did:web:issuer.example",
          "subject_card" => "https://issuer.example/.well-known/agent-card.json",
          "task_id" => "task-ml",
          "claims" => [],
          "issued_at" => "2026-09-28T00:00:00Z",
        },
        private_key: key,
        kid: "did:web:issuer.example#receipt-1",
        alg: "ML-DSA-65",
      )
      expect(described_class.verify(
        sealed, trusted_public_keys: [encoded_public]
      ).result).to eq(:valid)
      expect(described_class.verify(
        sealed, trusted_public_keys: []
      ).result).to eq(:unverifiable_key)
    end

    it "resolves DID documents through an explicit resolver" do
      test_case = A2aPayloadFixtures.receipts.fetch("cases").first
      resolver = ->(did) { test_case.fetch("did_documents")[did] }
      expect(described_class.verify(
        test_case.fetch("receipt"), resolver: resolver
      ).result).to eq(:valid)
      expect(described_class.verify(
        test_case.fetch("receipt"), resolver: ->(_did) {}
      ).result).to eq(:unverifiable_key)
    end

    it "rejects malformed JSON and tampered receipts" do
      expect(described_class.verify("{not json").result).to eq(:invalid)
      test_case = A2aPayloadFixtures.receipts.fetch("cases").first
      tampered = Marshal.load(Marshal.dump(test_case.fetch("receipt")))
      tampered["task_id"] = "task-tampered"
      expect(described_class.verify(
        tampered, did_documents: test_case.fetch("did_documents")
      ).reason).to eq(:content_id_mismatch)
    end
  end

  describe Canon::AgentPayload::Jws do
    let(:payload) { { "b" => 1, "a" => [true, nil] } }
    let(:header) { { "alg" => "EdDSA", "typ" => "JOSE", "kid" => "key-1" } }

    it "builds compact and detached signing inputs identical to the JCS helper" do
      expected = Canon::AgentPayload.jws_signing_input(header, payload)
      expect(described_class.compact_signing_input(header, payload))
        .to eq(expected)
      expect(described_class.detached_signing_input(header, payload))
        .to eq(expected)
      encoded_header = described_class.encode_protected_header(header)
      expect(described_class.decode_protected_header(encoded_header))
        .to eq(header)
      expect(described_class.signing_input(encoded_header, payload))
        .to eq(expected)
    end

    {
      "EdDSA" => -> { OpenSSL::PKey.generate_key("ED25519") },
      "ES256" => -> { OpenSSL::PKey::EC.generate("prime256v1") },
      "ES384" => -> { OpenSSL::PKey::EC.generate("secp384r1") },
      "RS256" => -> { OpenSSL::PKey::RSA.generate(2048) },
      "PS256" => -> { OpenSSL::PKey::RSA.generate(2048) },
    }.each do |alg, key_factory|
      it "signs and verifies #{alg} tokens and rejects tampering" do
        key = key_factory.call
        public_key = OpenSSL::PKey.read(key.public_to_der)
        protected_header = { "alg" => alg, "typ" => "JOSE", "kid" => "k" }
        signed = described_class.sign(
          protected_header, payload, private_key: key
        )
        expect(signed.keys).to contain_exactly("protected", "signature")
        expect(described_class.verify(
                 signed["protected"], payload, signed["signature"],
                 public_key: public_key
               )).to be(true)
        expect(described_class.verify(
                 signed["protected"], payload.merge("a" => [false]),
                 signed["signature"], public_key: public_key
               )).to be(false)
        tampered = signed["signature"].dup
        tampered[0] = tampered[0] == "A" ? "B" : "A"
        expect(described_class.verify(
                 signed["protected"], payload, tampered,
                 public_key: public_key
               )).to be(false)
      end
    end

    it "rejects unsupported and missing algorithms" do
      expect do
        described_class.sign({ "alg" => "none" }, payload, private_key: "x")
      end.to raise_error(Canon::AgentPayload::Error) { |error|
        expect(error.reason).to eq(:unsupported_jws_algorithm)
      }
      expect do
        described_class.verify({ "alg" => "none" }, payload, "AQ",
                               public_key: "x")
      end.to raise_error(Canon::AgentPayload::Error) { |error|
        expect(error.reason).to eq(:unsupported_jws_algorithm)
      }
    end
  end

  describe Canon::AgentPayload::AgentCard do
    let(:card) do
      {
        "name" => "Example Agent",
        "description" => "Route planner",
        "version" => "1.0.0",
        "skills" => [{ "id" => "route", "name" => "Route" }],
      }
    end

    it "canonicalizes the card without its signatures member" do
      with_signatures = card.merge(
        "signatures" => [{ "protected" => "x", "signature" => "y" }],
      )
      expect(described_class.canonical_payload(with_signatures))
        .to eq(described_class.canonical_payload(card))
      expect(described_class.canonical_payload(card)).to eq(
        Canon::AgentPayload.jcs_preimage(card),
      )
    end

    it "signs and verifies AgentCard EdDSA signatures" do
      key = OpenSSL::PKey.generate_key("ED25519")
      public_key = OpenSSL::PKey.read(key.public_to_der)
      header = {
        "alg" => "EdDSA",
        "typ" => "JOSE",
        "kid" => "did:web:issuer.example#key-1",
        "jku" => "https://issuer.example/agent/jwks.json",
      }
      signature = described_class.sign(
        card, header, private_key: key,
                      unprotected_header: { "kid" => "unprotected-kid" }
      )
      expect(signature.keys).to include("protected", "signature", "header")
      expect(described_class.verify(card, signature, public_key: public_key))
        .to be(true)

      resolver = ->(decoded_header) do
        expect(decoded_header["kid"]).to eq(header["kid"])
        public_key
      end
      expect(described_class.verify(card, signature, key_resolver: resolver))
        .to be(true)

      tampered_card = card.merge("description" => "Changed")
      expect(described_class.verify(tampered_card, signature,
                                    public_key: public_key)).to be(false)

      decoded = JSON.parse(
        Canon::DataIntegrity::Multibase.base64url_decode(
          signature["protected"],
        ),
      )
      decoded["kid"] = "did:web:issuer.example#key-2"
      tampered_header = signature.merge(
        "protected" =>
          Canon::DataIntegrity::Multibase.base64url_encode(
            JSON.generate(decoded),
          ),
      )
      expect(described_class.verify(card, tampered_header,
                                    public_key: public_key)).to be(false)
    end

    it "signs and verifies an ES256 AgentCard" do
      key = OpenSSL::PKey::EC.generate("prime256v1")
      public_key = OpenSSL::PKey.read(key.public_to_der)
      signature = described_class.sign(
        card, { "alg" => "ES256", "typ" => "JOSE", "kid" => "k" },
        private_key: key
      )
      expect(described_class.verify(card, signature, public_key: public_key))
        .to be(true)
      expect(described_class.verify(card.merge("name" => "Other"), signature,
                                    public_key: public_key)).to be(false)
    end

    it "requires alg and kid in the protected header" do
      key = OpenSSL::PKey.generate_key("ED25519")
      expect do
        described_class.sign(card, { "kid" => "k" }, private_key: key)
      end.to raise_error(Canon::AgentPayload::Error) { |error|
        expect(error.reason).to eq(:invalid_jws_header)
      }
      expect do
        described_class.sign(card, { "alg" => "EdDSA" }, private_key: key)
      end.to raise_error(Canon::AgentPayload::Error) { |error|
        expect(error.reason).to eq(:invalid_jws_header)
      }
    end
  end

  describe Canon::AgentPayload::PqDelegation do
    it "computes SHAKE256 per FIPS 202" do
      expect(Canon::AgentPayload::Sha3.shake256("abc", 32).unpack1("H*"))
        .to eq("483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739")
    end

    it "matches every draft-02 vector preimage, kid and result" do
      vectors = A2aPayloadFixtures.delegation
      expect(vectors.fetch("cases").length).to eq(12)
      vectors.fetch("cases").each do |test_case|
        envelope = test_case.fetch("envelope")
        key = vectors.fetch("keys").fetch(test_case.fetch("keys"))
        intermediate = test_case.fetch("intermediate")

        expect(described_class.canonical_bytes(envelope))
          .to eq(intermediate.fetch("jcs_without_signatures")),
              "JCS for #{test_case['id']}"
        expect(described_class.preimage_hex(envelope))
          .to eq(intermediate.fetch("preimage_hex")),
              "preimage for #{test_case['id']}"
        expect(described_class.composite_kid(
                 ed25519_public_key: key.fetch("ed25519_public_key_hex"),
                 ml_dsa_65_public_key: key.fetch("ml_dsa_65_public_key_hex"),
               )).to eq(key.fetch("composite_kid")), "kid for #{test_case['id']}"

        result = described_class.verify(
          envelope,
          ed25519_public_key: key.fetch("ed25519_public_key_hex"),
          ml_dsa_65_public_key: key.fetch("ml_dsa_65_public_key_hex"),
          verification_time: test_case.fetch("verification_time_unix"),
        )
        expect(result).to eq(
          test_case.fetch("expected").downcase.to_sym,
        ), "result for #{test_case['id']}"
      end
    end

    it "signs an envelope and verifies it with the vector keys" do
      vectors = A2aPayloadFixtures.delegation
      test_case = vectors.fetch("cases").find { |c| c["id"] == "pos-01" }
      key = vectors.fetch("keys").fetch(test_case.fetch("keys"))
      body = test_case.fetch("envelope").except("signatures")
      sealed = described_class.sign(
        body,
        ed25519_private_key: key.fetch("ed25519_seed_hex"),
        ml_dsa_65_private_key: key.fetch("ml_dsa_65_keygen_seed_hex"),
      )
      expect(sealed.dig("signatures", "ed25519"))
        .to eq(test_case.dig("envelope", "signatures", "ed25519"))
      expect(sealed.dig("signatures", "ml_dsa_65"))
        .to match(/\A[A-Za-z0-9_-]{4412}\z/)
      expect(described_class.verify(
               sealed,
               ed25519_public_key: key.fetch("ed25519_public_key_hex"),
               ml_dsa_65_public_key: key.fetch("ml_dsa_65_public_key_hex"),
               verification_time: test_case.fetch("verification_time_unix"),
             )).to eq(:valid)
    end

    it "accepts an envelope as JSON text and rejects duplicate keys" do
      vectors = A2aPayloadFixtures.delegation
      test_case = vectors.fetch("cases").find { |c| c["id"] == "pos-01" }
      key = vectors.fetch("keys").fetch(test_case.fetch("keys"))
      text = JSON.generate(test_case.fetch("envelope"))
      expect(described_class.verify(
               text,
               ed25519_public_key: key.fetch("ed25519_public_key_hex"),
               ml_dsa_65_public_key: key.fetch("ml_dsa_65_public_key_hex"),
               verification_time: test_case.fetch("verification_time_unix"),
             )).to eq(:valid)

      duplicate = text.sub(
        '"pq_profile":"durga-pquip-agentic-v1"',
        '"pq_profile":"durga-pquip-agentic-v1","pq_profile":"x"',
      )
      expect(described_class.verify(
               duplicate,
               ed25519_public_key: key.fetch("ed25519_public_key_hex"),
               ml_dsa_65_public_key: key.fetch("ml_dsa_65_public_key_hex"),
               verification_time: test_case.fetch("verification_time_unix"),
             )).to eq(:malformed)
    end

    it "treats legacy signature members and timestamp skew as invalid" do
      vectors = A2aPayloadFixtures.delegation
      test_case = vectors.fetch("cases").find { |c| c["id"] == "pos-01" }
      key = vectors.fetch("keys").fetch(test_case.fetch("keys"))
      envelope = test_case.fetch("envelope")
      legacy = envelope.merge("sig" => envelope.dig("signatures", "ed25519"))
      expect(described_class.verify(
               legacy,
               ed25519_public_key: key.fetch("ed25519_public_key_hex"),
               ml_dsa_65_public_key: key.fetch("ml_dsa_65_public_key_hex"),
               verification_time: test_case.fetch("verification_time_unix"),
             )).to eq(:malformed)
      expect(described_class.verify(
               envelope,
               ed25519_public_key: key.fetch("ed25519_public_key_hex"),
               ml_dsa_65_public_key: key.fetch("ml_dsa_65_public_key_hex"),
               verification_time: envelope.fetch("exp") + 61,
             )).to eq(:expired)
    end
  end
end
