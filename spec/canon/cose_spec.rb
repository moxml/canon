# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- RFC 9162 names the consistency
# proof fields tree_size_1 and tree_size_2

require "spec_helper"
require "json"

# A real Ed25519 COSE backend used to prove the pluggable backend seam.
class CoseRecordingBackend
  attr_reader :sign_calls, :verify_calls

  def initialize
    @sign_calls = 0
    @verify_calls = 0
  end

  def sign(algorithm_id, data, private_key)
    raise "unexpected algorithm #{algorithm_id}" unless algorithm_id == -8

    @sign_calls += 1
    private_key.sign(nil, data)
  end

  def verify(algorithm_id, data, signature, public_key)
    raise "unexpected algorithm #{algorithm_id}" unless algorithm_id == -8

    @verify_calls += 1
    public_key.verify(nil, signature, data)
  end
end

RSpec.describe Canon::Cose do
  let(:fixture_dir) { File.expand_path("../fixtures/cose", __dir__) }
  let(:eddsa_vector) { load_vector("eddsa-sig-01.json") }
  let(:ecdsa_vector) { load_vector("ecdsa-sig-01.json") }
  let(:c21_vector) { load_vector("rfc8152-appendix-c-2-1.json") }
  let(:eddsa_private) { Canon::Cose::Key.from_jwk(eddsa_jwk) }
  let(:eddsa_public) { Canon::Cose::Key.public_key(eddsa_private) }
  let(:ecdsa_private) { Canon::Cose::Key.from_jwk(ecdsa_jwk) }
  let(:ecdsa_public) { Canon::Cose::Key.public_key(ecdsa_private) }
  let(:kid) { "key-1".b }
  let(:issuer) { "https://issuer.example" }
  let(:subject_name) { "https://subject.example" }
  let(:root) { "\x01".b * 32 }

  def load_vector(name)
    JSON.parse(File.read(File.join(fixture_dir, name)))
  end

  def eddsa_jwk
    eddsa_vector["input"]["sign0"]["key"]
  end

  def ecdsa_jwk
    ecdsa_vector["input"]["sign0"]["key"]
  end

  def vector_protected(alg)
    { Canon::Cose::HEADER_ALG => alg, Canon::Cose::HEADER_CONTENT_TYPE => 0 }
  end

  def signed_array(protected_header:, unprotected_header: {}, payload: nil,
                   signature: "x".b * 64)
    protected_bytes = Canon::Cose::Sign1.encode_protected_header(protected_header)
    array = Canon::Cbor::Value.array([
                                       Canon::Cbor::Value.bytes(protected_bytes),
                                       Canon::Cose.header_map(unprotected_header),
                                       payload.nil? ? Canon::Cbor::Value.null : Canon::Cbor::Value.bytes(payload),
                                       Canon::Cbor::Value.bytes(signature),
                                     ])
    Canon::Cbor.encode_deterministic(
      Canon::Cbor::Value.tag(Canon::Cose::TAG_COSE_SIGN1, array),
    )
  end

  def with_payload(message, payload)
    Canon::Cose::Sign1::Message.new(
      protected_bytes: message.protected_bytes,
      protected_header: message.protected_header,
      unprotected_header: message.unprotected_header,
      payload: payload,
      signature: message.signature,
      tagged: message.tagged?,
    )
  end

  def with_unprotected(message, unprotected_header)
    Canon::Cose::Sign1::Message.new(
      protected_bytes: message.protected_bytes,
      protected_header: message.protected_header,
      unprotected_header: unprotected_header,
      payload: message.payload,
      signature: message.signature,
      tagged: message.tagged?,
    )
  end

  describe "algorithm registry" do
    it "exposes the supported COSE algorithm identifiers" do
      expect(described_class.supported_algorithms).to include(-7, -8, -35, -36,
                                                              -37, -38, -39,
                                                              -257, -258, -259)
      expect(described_class.algorithm_name(-8)).to eq("EdDSA")
      expect(described_class.algorithm_info(-7)).to include(
        name: "ES256", jws: "ES256", kind: :ecdsa, id: -7,
      )
    end

    it "raises for an unsupported algorithm" do
      expect { described_class.algorithm_info(-999) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:unsupported_algorithm)
        }
    end
  end

  describe Canon::Cose::Key do
    it "imports an Ed25519 private key from hex JWK members" do
      expect(eddsa_public.public_to_der.unpack1("H*")).to end_with(
        eddsa_jwk["x_hex"],
      )
      signature = Canon::Cose::Backend.sign(-8, "key test".b, eddsa_private)
      expect(signature.bytesize).to eq(64)
      expect(Canon::Cose::Backend.verify(-8, "key test".b, signature,
                                         eddsa_public)).to be(true)
    end

    it "imports an Ed25519 public key from a base64url x member" do
      x = Canon::DataIntegrity::Multibase.base64url_encode(
        [eddsa_jwk["x_hex"]].pack("H*"),
      )
      public_key = described_class.from_jwk(
        "kty" => "OKP", "crv" => "Ed25519", "x" => x,
      )
      expect(public_key.public_to_der.unpack1("H*")).to end_with(
        eddsa_jwk["x_hex"],
      )
      expect { Canon::Cose::Backend.sign(-8, "key test".b, public_key) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:crypto_error)
        }
    end

    it "imports EC private and public keys from base64url JWK members" do
      expect(ecdsa_private.private?).to be(true)
      data = "cose test".b
      signature = Canon::Cose::Backend.sign(-7, data, ecdsa_private)
      expect(Canon::Cose::Backend.verify(-7, data, signature, ecdsa_public))
        .to be(true)
    end

    it "imports EC keys from hex coordinate members" do
      x_hex = Canon::DataIntegrity::Multibase.base64url_decode(
        ecdsa_jwk["x"],
      ).unpack1("H*")
      y_hex = Canon::DataIntegrity::Multibase.base64url_decode(
        ecdsa_jwk["y"],
      ).unpack1("H*")
      d_hex = Canon::DataIntegrity::Multibase.base64url_decode(
        ecdsa_jwk["d"],
      ).unpack1("H*")
      key = described_class.from_jwk(
        "kty" => "EC", "crv" => "P-256",
        "x_hex" => x_hex, "y_hex" => y_hex, "d_hex" => d_hex
      )
      expect(key.private?).to be(true)
      data = "hex key".b
      signature = Canon::Cose::Backend.sign(-7, data, key)
      expect(Canon::Cose::Backend.verify(-7, data, signature,
                                         described_class.public_key(key)))
        .to be(true)
    end

    it "rejects unsupported keys and non-key input" do
      expect { described_class.from_jwk("kty" => "RSA") }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:unsupported_key)
        }
      expect { described_class.from_jwk("kty" => "OKP", "crv" => "X25519") }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:unsupported_key)
        }
      expect { described_class.public_key("not a key") }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:invalid_key)
        }
    end
  end

  describe Canon::Cose::Sign1 do
    it "matches the COSE WG EdDSA vector preimage and output bytes" do
      message = described_class.build(
        payload: eddsa_vector["input"]["plaintext"],
        protected_header: vector_protected(-8),
        unprotected_header: { 4 => "11".b },
        private_key: eddsa_private,
      )
      expect(message.sig_structure.unpack1("H*")).to eq(
        eddsa_vector["intermediates"]["ToBeSign_hex"].downcase,
      )
      expect(message.to_cbor(tagged: true).unpack1("H*")).to eq(
        eddsa_vector["output"]["cbor"].downcase,
      )
      result = described_class.verify(
        message.to_cbor(tagged: true), public_key: eddsa_public
      )
      expect(result.valid?).to be(true)
      expect(result.reason).to be_nil
      expect(result.message.tagged?).to be(true)
    end

    it "verifies the ES256 and RFC 8152 Appendix C.2.1 vectors" do
      [ecdsa_vector, c21_vector].each do |vector|
        bytes = [vector["output"]["cbor"]].pack("H*")
        message = described_class.decode(bytes)
        expect(message.sig_structure.unpack1("H*")).to eq(
          vector["intermediates"]["ToBeSign_hex"].downcase,
        )
        expect(message.protected_header[1]).to eq(-7)
        expect(message.unprotected_header[4]).to eq("11".b)
        expect(described_class.verify(bytes, public_key: ecdsa_public).valid?)
          .to be(true)

        tampered = bytes.dup
        tampered.setbyte(tampered.bytesize - 1, tampered.getbyte(-1) ^ 0x01)
        result = described_class.verify(tampered, public_key: ecdsa_public)
        expect(result.valid?).to be(false)
        expect(result.reason).to eq(:invalid_signature)
      end
    end

    it "round-trips decode and deterministic encode" do
      bytes = [eddsa_vector["output"]["cbor"]].pack("H*")
      message = described_class.decode(bytes)
      expect(message.tagged?).to be(true)
      expect(message.detached?).to be(false)
      expect(message.to_cbor(tagged: true)).to eq(bytes)
      expect(described_class.decode(message.to_cbor).protected_header)
        .to eq({ 1 => -8, 3 => 0 })
      expect(described_class.decode(message.to_cbor).unprotected_header)
        .to eq({ 4 => "11".b })
    end

    it "supports untagged COSE_Sign1 and re-wrapping with tag 18" do
      bytes = described_class.create(
        payload: "untagged payload",
        protected_header: { 1 => -8 },
        private_key: eddsa_private,
        tagged: false,
      )
      expect(Canon::Cbor.parse(bytes)).to be_a(Canon::Cbor::ArrayValue)
      message = described_class.decode(bytes)
      expect(message.tagged?).to be(false)
      expect(described_class.verify(message, public_key: eddsa_public).valid?)
        .to be(true)
      tagged_bytes = message.to_cbor(tagged: true)
      expect(Canon::Cbor.parse(tagged_bytes)).to be_a(Canon::Cbor::TagValue)
      expect(described_class.verify(tagged_bytes, public_key: eddsa_public).valid?)
        .to be(true)
    end

    it "requires and verifies detached payloads" do
      bytes = described_class.create(
        payload: "detached payload",
        protected_header: { 1 => -8 },
        private_key: eddsa_private,
        detached: true,
      )
      message = described_class.decode(bytes)
      expect(message.detached?).to be(true)
      expect(message.payload).to be_nil
      expect(described_class.verify(bytes, public_key: eddsa_public).reason)
        .to eq(:missing_payload)
      result = described_class.verify(bytes, public_key: eddsa_public,
                                             payload: "detached payload")
      expect(result.valid?).to be(true)
      expect(result.reason).to be_nil
      expect(described_class.verify(bytes, public_key: eddsa_public,
                                           payload: "different").reason)
        .to eq(:invalid_signature)
    end

    it "rejects a supplied payload that conflicts with the carried payload" do
      bytes = described_class.create(
        payload: "attached payload",
        protected_header: { 1 => -8 },
        private_key: eddsa_private,
      )
      result = described_class.verify(bytes, public_key: eddsa_public,
                                             payload: "other payload")
      expect(result.valid?).to be(false)
      expect(result.reason).to eq(:payload_mismatch)
    end

    it "rejects a tampered carried payload" do
      bytes = [eddsa_vector["output"]["cbor"]].pack("H*")
      message = described_class.decode(bytes)
      tampered = with_payload(message, "This is the tampered content.")
      result = described_class.verify(tampered, public_key: eddsa_public)
      expect(result.valid?).to be(false)
      expect(result.reason).to eq(:invalid_signature)
    end

    it "binds external_aad into the signature" do
      bytes = described_class.create(
        payload: "aad payload",
        protected_header: { 1 => -8 },
        private_key: eddsa_private,
        external_aad: "external".b,
      )
      expect(described_class.verify(bytes, public_key: eddsa_public,
                                           external_aad: "external".b).valid?)
        .to be(true)
      expect(described_class.verify(bytes, public_key: eddsa_public).reason)
        .to eq(:invalid_signature)
      expect(described_class.verify(bytes, public_key: eddsa_public,
                                           external_aad: "other".b).reason)
        .to eq(:invalid_signature)
    end

    it "resolves verification keys through key_resolver" do
      bytes = described_class.create(
        payload: "resolver payload",
        protected_header: { 1 => -8, 4 => "k1".b },
        private_key: eddsa_private,
      )
      resolver = lambda do |message|
        message.protected_header[4] == "k1".b ? eddsa_public : nil
      end
      expect(described_class.verify(bytes, key_resolver: resolver).valid?)
        .to be(true)
      missing = described_class.verify(
        bytes, key_resolver: ->(_message) {}
      )
      expect(missing.valid?).to be(false)
      expect(missing.reason).to eq(:missing_key)
    end

    it "round-trips a protected header map" do
      header = { 1 => -8, 4 => "k1".b, "custom" => [1, true, "x"] }
      bytes = described_class.encode_protected_header(header)
      decoded = described_class.decode_protected_header(bytes)
      expect(decoded).to eq(header)
      expect(described_class.encode_protected_header({})).to eq("".b)
      expect(described_class.decode_protected_header("".b)).to eq({})
    end

    it "rejects missing, unsupported, mismatched and malformed algorithms" do
      expect do
        described_class.build(payload: "x", protected_header: { 3 => 0 },
                              private_key: eddsa_private)
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:missing_algorithm)
      }
      expect do
        described_class.build(payload: "x", protected_header: { 1 => -999 },
                              private_key: eddsa_private)
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:unsupported_algorithm)
      }
      expect do
        described_class.build(payload: "x", protected_header: { 1 => "EdDSA" },
                              private_key: eddsa_private)
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_algorithm)
      }
      bytes = described_class.create(
        payload: "alg", protected_header: { 1 => -8 },
        private_key: eddsa_private
      )
      result = described_class.verify(bytes, public_key: eddsa_public, alg: -7)
      expect(result.valid?).to be(false)
      expect(result.reason).to eq(:alg_mismatch)
    end

    it "rejects malformed messages, bad tags and invalid header labels" do
      expect { described_class.decode("\xff".b) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:malformed_cbor)
        }
      short = Canon::Cbor.encode_deterministic(
        Canon::Cbor::Value.array([]),
      )
      expect { described_class.decode(short) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:malformed_structure)
        }
      protected_bytes = described_class.encode_protected_header({ 1 => -8 })
      wrong_tag = Canon::Cbor.encode_deterministic(
        Canon::Cbor::Value.tag(999, Canon::Cbor::Value.array([
                                                               Canon::Cbor::Value.bytes(protected_bytes),
                                                               Canon::Cbor::Value.map([]),
                                                               Canon::Cbor::Value.null,
                                                               Canon::Cbor::Value.bytes("x".b * 64),
                                                             ])),
      )
      expect { described_class.decode(wrong_tag) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:invalid_tag)
        }
    end

    it "rejects duplicate buckets and invalid header labels" do
      expect do
        described_class.build(payload: "x", protected_header: { 1 => -8 },
                              unprotected_header: { 1 => -8 },
                              private_key: eddsa_private)
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:duplicate_header_label)
      }
      expect do
        described_class.build(payload: "x",
                              protected_header: { "\x01".b => -8 },
                              private_key: eddsa_private)
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_header_label)
      }
      bad_label = Canon::Cbor.encode_deterministic(
        Canon::Cbor::Value.tag(18, Canon::Cbor::Value.array([
                                                              Canon::Cbor::Value.bytes(
                                                                Canon::Cbor.encode_deterministic(
                                                                  Canon::Cbor::Value.map([[Canon::Cbor::Value.bytes("\x01".b), Canon::Cbor::Value.unsigned(0)]]),
                                                                ),
                                                              ),
                                                              Canon::Cbor::Value.map([]),
                                                              Canon::Cbor::Value.null,
                                                              Canon::Cbor::Value.bytes("x".b * 64),
                                                            ])),
      )
      expect { described_class.decode(bad_label) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:invalid_header_label)
        }
    end

    it "returns invalid results for unsupported algorithms in a message" do
      bytes = signed_array(protected_header: { 1 => -999 })
      result = described_class.verify(bytes, public_key: eddsa_public)
      expect(result.valid?).to be(false)
      expect(result.reason).to eq(:unsupported_algorithm)
    end

    it "uses a pluggable backend for signing and verification" do
      backend = CoseRecordingBackend.new
      bytes = described_class.create(
        payload: "backend payload",
        protected_header: { 1 => -8 },
        private_key: eddsa_private,
        backend: backend,
      )
      result = described_class.verify(bytes, public_key: eddsa_public,
                                             backend: backend)
      expect(result.valid?).to be(true)
      expect(backend.sign_calls).to eq(1)
      expect(backend.verify_calls).to eq(1)
      plain = described_class.verify(bytes, public_key: eddsa_public)
      expect(plain.valid?).to be(true)
    end
  end

  describe Canon::Cose::Scitt do
    let(:statement_header) { { 1 => -8, 4 => kid } }

    it "creates and verifies a SCITT Signed Statement" do
      bytes = described_class.signed_statement(
        payload: "statement payload",
        issuer: issuer,
        subject: subject_name,
        protected_header: statement_header,
        private_key: eddsa_private,
      )
      message = Canon::Cose::Sign1.decode(bytes)
      expect(message.tagged?).to be(true)
      expect(message.protected_header).to eq(
        1 => -8,
        4 => kid,
        15 => { 1 => issuer, 2 => subject_name },
      )
      expect(described_class.verify_signed_statement(
        bytes, public_key: eddsa_public
      ).valid?).to be(true)
      preimage = described_class.signed_statement_sig_structure(
        payload: "statement payload",
        issuer: issuer,
        subject: subject_name,
        protected_header: statement_header,
      )
      expect(preimage).to eq(message.sig_structure)
    end

    it "merges additional CWT claims and supports detached payloads" do
      bytes = described_class.signed_statement(
        payload: "detached statement",
        issuer: issuer,
        subject: subject_name,
        protected_header: statement_header,
        private_key: eddsa_private,
        cwt_claims: { 6 => 1_700_000_000 },
        detached: true,
      )
      message = Canon::Cose::Sign1.decode(bytes)
      expect(message.detached?).to be(true)
      expect(message.protected_header[15][6]).to eq(1_700_000_000)
      expect(described_class.verify_signed_statement(
        bytes, public_key: eddsa_public
      ).reason).to eq(:missing_payload)
      expect(described_class.verify_signed_statement(
        bytes, public_key: eddsa_public,
               payload: "detached statement"
      ).valid?).to be(true)
    end

    it "rejects invalid SCITT protected headers" do
      expect do
        described_class.signed_statement(
          payload: "x", issuer: "a" * 8193, subject: subject_name,
          protected_header: statement_header, private_key: eddsa_private
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_issuer_length)
      }
      expect do
        described_class.signed_statement(
          payload: "x", issuer: issuer, subject: subject_name,
          protected_header: { 1 => -8 }, private_key: eddsa_private
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:missing_key_identifier)
      }
      expect do
        described_class.signed_statement(
          payload: "x", issuer: issuer, subject: subject_name,
          protected_header: { 1 => -8, 4 => kid, 15 => { 1 => "x", 2 => "y" } },
          private_key: eddsa_private
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:duplicate_header_label)
      }
      expect do
        described_class.signed_statement(
          payload: "x", issuer: issuer, subject: subject_name,
          protected_header: statement_header, private_key: eddsa_private,
          cwt_claims: { 1 => "different" }
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_cwt_claims)
      }
      expect do
        described_class.signed_statement(
          payload: "x", issuer: "bad".b, subject: subject_name,
          protected_header: statement_header, private_key: eddsa_private
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_cwt_claims)
      }
    end

    it "accepts x5chain in place of a key identifier" do
      bytes = described_class.signed_statement(
        payload: "cert statement", issuer: issuer, subject: subject_name,
        protected_header: { 1 => -8, 33 => "certificate".b },
        private_key: eddsa_private
      )
      expect(described_class.verify_signed_statement(
        bytes, public_key: eddsa_public
      ).valid?).to be(true)
    end

    it "rejects statements without valid SCITT headers" do
      no_claims = Canon::Cose::Sign1.create(
        payload: "x", protected_header: { 1 => -8, 4 => kid },
        private_key: eddsa_private
      )
      result = described_class.verify_signed_statement(
        no_claims, public_key: eddsa_public
      )
      expect(result.valid?).to be(false)
      expect(result.reason).to eq(:missing_cwt_claims)

      binary_issuer = Canon::Cose::Sign1.create(
        payload: "x",
        protected_header: { 1 => -8, 4 => kid,
                            15 => { 1 => issuer.b, 2 => subject_name } },
        private_key: eddsa_private,
      )
      expect(described_class.verify_signed_statement(
        binary_issuer, public_key: eddsa_public
      ).reason).to eq(:invalid_cwt_claims)
    end

    it "rejects a tampered Signed Statement payload" do
      bytes = described_class.signed_statement(
        payload: "original", issuer: issuer, subject: subject_name,
        protected_header: statement_header, private_key: eddsa_private
      )
      tampered = with_payload(Canon::Cose::Sign1.decode(bytes), "tampered")
      result = described_class.verify_signed_statement(
        tampered, public_key: eddsa_public
      )
      expect(result.valid?).to be(false)
      expect(result.reason).to eq(:invalid_signature)
    end

    it "encodes RFC 9162 inclusion and consistency proof content" do
      path = ["\x02".b * 32, "\x03".b * 32]
      inclusion = described_class.inclusion_proof_content(
        tree_size: 8, leaf_index: 7, inclusion_path: path,
      )
      expect(inclusion.unpack1("H*")).to start_with("83080782")
      expect(Canon::Cbor.parse(inclusion).items.map(&:class)).to eq(
        [Canon::Cbor::UnsignedValue, Canon::Cbor::UnsignedValue,
         Canon::Cbor::ArrayValue],
      )
      consistency = described_class.consistency_proof_content(
        tree_size_1: 4, tree_size_2: 8, consistency_path: [path[0]],
      )
      expect(Canon::Cbor.parse(consistency).items[0].argument).to eq(4)
      expect(Canon::Cbor.parse(consistency).items[1].argument).to eq(8)
    end

    it "rejects invalid proof content" do
      expect do
        described_class.inclusion_proof_content(
          tree_size: 0, leaf_index: 0, inclusion_path: [],
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_proof)
      }
      expect do
        described_class.inclusion_proof_content(
          tree_size: 4, leaf_index: 4, inclusion_path: [],
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_proof)
      }
      expect do
        described_class.inclusion_proof_content(
          tree_size: 4, leaf_index: 1, inclusion_path: ["short".b],
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_proof)
      }
      expect do
        described_class.consistency_proof_content(
          tree_size_1: 8, tree_size_2: 4, consistency_path: [],
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_proof)
      }
    end

    it "creates and verifies an RFC 9162 inclusion receipt" do
      path = ["\x02".b * 32, "\x03".b * 32]
      bytes = described_class.inclusion_receipt(
        root: root, issuer: issuer, subject: subject_name,
        protected_header: statement_header, private_key: eddsa_private,
        tree_size: 8, leaf_index: 7, inclusion_path: path
      )
      message = Canon::Cose::Sign1.decode(bytes)
      expect(message.tagged?).to be(true)
      expect(message.detached?).to be(true)
      expect(message.protected_header[1]).to eq(-8)
      expect(message.protected_header[395]).to eq(1)
      expect(message.protected_header[15]).to eq(
        1 => issuer, 2 => subject_name,
      )
      proof = message.unprotected_header[396][-1]
      expect(proof).to eq(
        [described_class.inclusion_proof_content(
          tree_size: 8, leaf_index: 7, inclusion_path: path,
        )],
      )
      expect(described_class.verify_receipt(
        bytes, public_key: eddsa_public, root: root
      ).valid?).to be(true)
      wrong_root = described_class.verify_receipt(
        bytes, public_key: eddsa_public, root: "\x09".b * 32
      )
      expect(wrong_root.valid?).to be(false)
      expect(wrong_root.reason).to eq(:invalid_signature)
      expect(described_class.verify_receipt(
        bytes, public_key: eddsa_public
      ).reason).to eq(:missing_payload)
      preimage = described_class.inclusion_receipt_sig_structure(
        root: root, issuer: issuer, subject: subject_name,
        protected_header: statement_header, tree_size: 8, leaf_index: 7,
        inclusion_path: path
      )
      expect(preimage).to eq(message.sig_structure(payload: root))
    end

    it "supports attached inclusion receipt payloads" do
      bytes = described_class.inclusion_receipt(
        root: root, issuer: issuer, subject: subject_name,
        protected_header: statement_header, private_key: eddsa_private,
        tree_size: 2, leaf_index: 1,
        inclusion_path: ["\x02".b * 32], detached: false
      )
      message = Canon::Cose::Sign1.decode(bytes)
      expect(message.detached?).to be(false)
      expect(message.payload).to eq(root)
      expect(described_class.verify_receipt(
        bytes, public_key: eddsa_public
      ).valid?).to be(true)
      expect(described_class.verify_receipt(
        bytes, public_key: eddsa_public, root: root
      ).valid?).to be(true)
      expect(described_class.verify_receipt(
        bytes, public_key: eddsa_public, root: "\x09".b * 32
      ).reason).to eq(:payload_mismatch)
    end

    it "creates and verifies an RFC 9162 consistency receipt" do
      path = ["\x04".b * 32, "\x05".b * 32]
      bytes = described_class.consistency_receipt(
        newer_root: root, issuer: issuer, subject: subject_name,
        protected_header: statement_header, private_key: eddsa_private,
        tree_size_1: 4, tree_size_2: 8, consistency_path: path
      )
      message = Canon::Cose::Sign1.decode(bytes)
      expect(message.tagged?).to be(true)
      expect(message.detached?).to be(true)
      expect(message.protected_header[395]).to eq(1)
      proof = message.unprotected_header[396][-2]
      expect(proof).to eq(
        [described_class.consistency_proof_content(
          tree_size_1: 4, tree_size_2: 8, consistency_path: path,
        )],
      )
      expect(described_class.verify_receipt(
        bytes, public_key: eddsa_public, root: root
      ).valid?).to be(true)
      expect(described_class.verify_receipt(
        bytes, public_key: eddsa_public, root: "\x09".b * 32
      ).reason).to eq(:invalid_signature)
      preimage = described_class.consistency_receipt_sig_structure(
        newer_root: root, issuer: issuer, subject: subject_name,
        protected_header: statement_header, tree_size_1: 4, tree_size_2: 8,
        consistency_path: path
      )
      expect(preimage).to eq(message.sig_structure(payload: root))
    end

    it "rejects receipts with invalid vds and proof structures" do
      bytes = described_class.inclusion_receipt(
        root: root, issuer: issuer, subject: subject_name,
        protected_header: statement_header, private_key: eddsa_private,
        tree_size: 2, leaf_index: 1, inclusion_path: ["\x02".b * 32]
      )
      message = Canon::Cose::Sign1.decode(bytes)

      missing_vdp = with_unprotected(message, {})
      expect(described_class.verify_receipt(
        missing_vdp, public_key: eddsa_public, root: root
      ).reason).to eq(:missing_vdp)

      bad_proof = with_unprotected(message, { 396 => { -1 => ["bad".b] } })
      expect(described_class.verify_receipt(
        bad_proof, public_key: eddsa_public, root: root
      ).reason).to eq(:invalid_proof)

      empty_proofs = with_unprotected(message, { 396 => { -1 => [] } })
      expect(described_class.verify_receipt(
        empty_proofs, public_key: eddsa_public, root: root
      ).reason).to eq(:invalid_vdp)

      both = with_unprotected(
        message,
        { 396 => { -1 => message.unprotected_header[396][-1],
                   -2 => [described_class.consistency_proof_content(
                     tree_size_1: 1, tree_size_2: 2, consistency_path: [],
                   )] } },
      )
      expect(described_class.verify_receipt(
        both, public_key: eddsa_public, root: root
      ).reason).to eq(:invalid_vdp)

      bad_vds = Canon::Cose::Sign1.create(
        payload: root,
        protected_header: { 1 => -8, 4 => kid, 395 => 2,
                            15 => { 1 => issuer, 2 => subject_name } },
        unprotected_header: message.unprotected_header,
        private_key: eddsa_private,
        detached: true,
      )
      expect(described_class.verify_receipt(
        bad_vds, public_key: eddsa_public, root: root
      ).reason).to eq(:unsupported_vds)
    end

    it "attaches receipts into a Transparent Statement" do
      statement = described_class.signed_statement(
        payload: "statement payload", issuer: issuer,
        subject: subject_name, protected_header: statement_header,
        private_key: eddsa_private
      )
      receipt = described_class.inclusion_receipt(
        root: root, issuer: issuer, subject: subject_name,
        protected_header: statement_header, private_key: eddsa_private,
        tree_size: 2, leaf_index: 1, inclusion_path: ["\x02".b * 32]
      )
      transparent = described_class.attach_receipts(statement, receipt)
      expect(described_class.receipts(transparent)).to eq([receipt])
      expect(described_class.receipts(statement)).to eq([])
      expect(described_class.verify_signed_statement(
        transparent, public_key: eddsa_public
      ).valid?).to be(true)
      expect(described_class.verify_signed_statement(
        statement, public_key: eddsa_public
      ).valid?).to be(true)
      original = Canon::Cose::Sign1.decode(statement)
      updated = Canon::Cose::Sign1.decode(transparent)
      expect(updated.protected_bytes).to eq(original.protected_bytes)
      expect(updated.signature).to eq(original.signature)

      second = described_class.consistency_receipt(
        newer_root: root, issuer: issuer, subject: subject_name,
        protected_header: statement_header, private_key: eddsa_private,
        tree_size_1: 2, tree_size_2: 4, consistency_path: ["\x02".b * 32]
      )
      two = described_class.attach_receipts(transparent, [second])
      expect(described_class.receipts(two)).to eq([receipt, second])
      expect(described_class.verify_signed_statement(
        two, public_key: eddsa_public
      ).valid?).to be(true)
    end

    it "rejects malformed receipts attached to a statement" do
      statement = described_class.signed_statement(
        payload: "statement payload", issuer: issuer,
        subject: subject_name, protected_header: statement_header,
        private_key: eddsa_private
      )
      expect { described_class.attach_receipts(statement, "not cbor") }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:invalid_receipt)
        }
      untagged_receipt = Canon::Cose::Sign1.create(
        payload: "r", protected_header: { 1 => -8, 4 => kid },
        private_key: eddsa_private, tagged: false
      )
      expect { described_class.attach_receipts(statement, untagged_receipt) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:invalid_receipt)
        }
    end
  end

  describe Canon::Cose::C2pa do
    let(:claim) do
      {
        "claim_generator" => "canon-test/1.0",
        "dc:title" => "Test",
        "created_assertions" => ["c2pa.hash.data"],
      }
    end

    it "serializes a claim deterministically" do
      expect(described_class.claim_cbor({ "a" => 1 }).unpack1("H*"))
        .to eq("a1616101")
      first = described_class.claim_cbor({ "b" => 2, "a" => 1 })
      second = described_class.claim_cbor({ "a" => 1, "b" => 2 })
      expect(first).to eq(second)
      expect(first.unpack1("H*")).to eq("a2616101616202")
      expect(described_class.claim_cbor(first)).to eq(first)
    end

    it "rejects non-deterministic, non-map and malformed claims" do
      non_deterministic = "\xa2\x61\x62\x02\x61\x61\x01".b
      expect { described_class.claim_cbor(non_deterministic) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:invalid_claim)
        }
      expect { described_class.claim_cbor([1, 2]) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:invalid_claim)
        }
      expect { described_class.claim_cbor("\xff".b) }
        .to raise_error(Canon::Cose::Error) { |error|
          expect(error.reason).to eq(:invalid_claim)
        }
    end

    it "builds the exact C2PA Sig_structure preimage" do
      claim_cbor = described_class.claim_cbor({ "a" => 1 })
      preimage = described_class.sig_structure(
        claim_cbor, protected_header: { 1 => -8 }
      )
      expect(preimage.unpack1("H*")).to eq(
        "846a5369676e61747572653143a101274044a1616101",
      )
      expect(described_class.sig_structure(
               claim, protected_header: { 1 => -8 }
             )).to eq(
               Canon::Cose::Sign1.sig_structure(
                 protected_header: { 1 => -8 },
                 payload: described_class.claim_cbor(claim),
               ),
             )
    end

    it "signs and verifies a claim with Ed25519" do
      bytes = described_class.sign_claim(
        claim,
        protected_header: { 1 => -8, 33 => "certificate".b },
        private_key: eddsa_private,
      )
      message = Canon::Cose::Sign1.decode(bytes)
      expect(message.tagged?).to be(true)
      expect(message.detached?).to be(true)
      expect(message.payload).to be_nil
      expect(message.protected_header[1]).to eq(-8)
      result = described_class.verify_claim(
        claim, bytes, public_key: eddsa_public
      )
      expect(result.valid?).to be(true)
      expect(result.reason).to be_nil
      expect(result.claim).to eq(claim)
      expect(result.claim_bytes).to eq(described_class.claim_cbor(claim))
      expect(result.message).to eq(message)
      expect(described_class.verify_claim(
        result.claim_bytes, bytes, public_key: eddsa_public
      ).valid?).to be(true)
    end

    it "signs and verifies a claim with ES256" do
      bytes = described_class.sign_claim(
        claim,
        protected_header: { 1 => -7, 33 => "certificate".b },
        private_key: ecdsa_private,
      )
      expect(described_class.verify_claim(
        claim, bytes, public_key: ecdsa_public
      ).valid?).to be(true)
    end

    it "rejects tampered claims and signatures" do
      bytes = described_class.sign_claim(
        claim, protected_header: { 1 => -8 }, private_key: eddsa_private
      )
      altered_claim = claim.merge("dc:title" => "Altered")
      result = described_class.verify_claim(
        altered_claim, bytes, public_key: eddsa_public
      )
      expect(result.valid?).to be(false)
      expect(result.reason).to eq(:invalid_signature)

      claim_bytes = described_class.claim_cbor(claim)
      altered_bytes = described_class.claim_cbor(altered_claim)
      expect(described_class.verify_claim(
        altered_bytes, bytes, public_key: eddsa_public
      ).reason).to eq(:invalid_signature)

      bad_signature = bytes.dup
      bad_signature.setbyte(bad_signature.bytesize - 1,
                            bad_signature.getbyte(-1) ^ 0x01)
      expect(described_class.verify_claim(
        claim, bad_signature, public_key: eddsa_public
      ).valid?).to be(false)
      expect(described_class.verify_claim(
        claim_bytes, bytes, public_key: eddsa_public
      ).claim).to eq(claim)
    end

    it "resolves keys through key_resolver and reports missing keys" do
      bytes = described_class.sign_claim(
        claim, protected_header: { 1 => -8 }, private_key: eddsa_private
      )
      resolver = lambda do |message|
        message.protected_header[1] == -8 ? eddsa_public : nil
      end
      expect(described_class.verify_claim(
        claim, bytes, key_resolver: resolver
      ).valid?).to be(true)
      expect(described_class.verify_claim(
        claim, bytes, key_resolver: ->(_message) {}
      ).reason).to eq(:missing_key)
      expect(described_class.verify_claim(claim, bytes).reason)
        .to eq(:missing_key)
    end

    it "enforces C2PA structure and algorithm restrictions on signing" do
      expect do
        described_class.sign_claim(
          claim, protected_header: { 1 => -257 },
                 private_key: eddsa_private
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:unsupported_algorithm)
      }
      expect do
        described_class.sign_claim(
          claim, protected_header: { 33 => "cert".b },
                 private_key: eddsa_private
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:missing_algorithm)
      }
      expect do
        described_class.sign_claim(
          claim, protected_header: { 1 => -8, "alg" => "EdDSA" },
                 private_key: eddsa_private
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_header_label)
      }
      expect do
        described_class.sign_claim(
          claim, protected_header: { 1 => "EdDSA" },
                 private_key: eddsa_private
        )
      end.to raise_error(Canon::Cose::Error) { |error|
        expect(error.reason).to eq(:invalid_algorithm)
      }
    end

    it "rejects non-C2PA envelopes and malformed claims on verification" do
      claim_bytes = described_class.claim_cbor(claim)
      attached = Canon::Cose::Sign1.create(
        payload: claim_bytes, protected_header: { 1 => -8 },
        private_key: eddsa_private
      )
      expect(described_class.verify_claim(
        claim, attached, public_key: eddsa_public
      ).reason).to eq(:attached_payload)
      untagged = Canon::Cose::Sign1.create(
        payload: claim_bytes, protected_header: { 1 => -8 },
        private_key: eddsa_private, detached: true, tagged: false
      )
      expect(described_class.verify_claim(
        claim, untagged, public_key: eddsa_public
      ).reason).to eq(:untagged)
      disallowed = signed_array(
        protected_header: { 1 => -257 }, payload: nil,
      )
      expect(described_class.verify_claim(
        claim, disallowed, public_key: eddsa_public
      ).reason).to eq(:unsupported_algorithm)
      expect(described_class.verify_claim(
        "\xff".b, disallowed, public_key: eddsa_public
      ).reason).to eq(:malformed_cbor)
      expect(described_class.verify_claim(
        "\x80".b, disallowed, public_key: eddsa_public
      ).reason).to eq(:invalid_claim)
      expect(described_class.verify_claim(
        claim, "\xff".b, public_key: eddsa_public
      ).reason).to eq(:malformed_cbor)
    end
  end

  describe "independent RFC-derived SCITT and C2PA vectors" do
    let(:vectors) { load_vector("scitt-c2pa-vectors.json") }
    let(:key) { Canon::Cose::Key.from_jwk(vectors["key"]) }
    let(:public_key) { Canon::Cose::Key.public_key(key) }

    it "matches the independent SCITT Signed Statement vector" do
      vector = vectors["scitt_signed_statement"]
      kid = [vector["kid_hex"]].pack("H*")
      header = { 1 => vector["alg"], 4 => kid }
      preimage = Canon::Cose::Scitt.signed_statement_sig_structure(
        payload: vector["payload"], issuer: vector["issuer"],
        subject: vector["subject"], protected_header: header
      )
      expect(preimage.unpack1("H*")).to eq(vector["sig_structure_hex"])
      bytes = Canon::Cose::Scitt.signed_statement(
        payload: vector["payload"], issuer: vector["issuer"],
        subject: vector["subject"], protected_header: header,
        private_key: key, detached: vector["detached"]
      )
      expect(bytes.unpack1("H*")).to eq(vector["cbor_hex"])
      expect(Canon::Cose::Scitt.verify_signed_statement(
        bytes, public_key: public_key
      ).valid?).to be(true)
    end

    it "matches the independent SCITT inclusion receipt vector" do
      vector = vectors["scitt_inclusion_receipt"]
      kid = [vector["kid_hex"]].pack("H*")
      root = [vector["root_hex"]].pack("H*")
      path = vector["inclusion_path_hex"].map { |hex| [hex].pack("H*") }
      header = { 1 => vector["alg"], 4 => kid }
      preimage = Canon::Cose::Scitt.inclusion_receipt_sig_structure(
        root: root, issuer: vector["issuer"], subject: vector["subject"],
        protected_header: header, tree_size: vector["tree_size"],
        leaf_index: vector["leaf_index"], inclusion_path: path
      )
      expect(preimage.unpack1("H*")).to eq(vector["sig_structure_hex"])
      bytes = Canon::Cose::Scitt.inclusion_receipt(
        root: root, issuer: vector["issuer"], subject: vector["subject"],
        protected_header: header, private_key: key,
        tree_size: vector["tree_size"], leaf_index: vector["leaf_index"],
        inclusion_path: path, detached: vector["detached"]
      )
      expect(bytes.unpack1("H*")).to eq(vector["cbor_hex"])
      expect(Canon::Cose::Scitt.verify_receipt(
        bytes, public_key: public_key, root: root
      ).valid?).to be(true)
    end

    it "matches the independent C2PA claim signature vector" do
      vector = vectors["c2pa_claim"]
      header = { 1 => vector["alg"],
                 33 => [vector["x5chain_hex"]].pack("H*") }
      claim_bytes = Canon::Cose::C2pa.claim_cbor(vector["claim"])
      expect(claim_bytes.unpack1("H*")).to eq(vector["claim_cbor_hex"])
      preimage = Canon::Cose::C2pa.sig_structure(
        vector["claim"], protected_header: header
      )
      expect(preimage.unpack1("H*")).to eq(vector["sig_structure_hex"])
      bytes = Canon::Cose::C2pa.sign_claim(
        vector["claim"], protected_header: header, private_key: key
      )
      expect(bytes.unpack1("H*")).to eq(vector["cbor_hex"])
      expect(Canon::Cose::C2pa.verify_claim(
        vector["claim"], bytes, public_key: public_key
      ).valid?).to be(true)
    end
  end
end

# rubocop:enable Naming/VariableNumber
