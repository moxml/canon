# frozen_string_literal: true

require "spec_helper"
require "json"
require "openssl"

module DataIntegrityFixtures
  ROOT = File.expand_path("../fixtures/data_integrity", __dir__).freeze

  module_function

  def path(*parts)
    File.join(ROOT, *parts)
  end

  def json(*parts)
    JSON.parse(File.read(path(*parts)))
  end

  def text(*parts)
    File.read(path(*parts)).strip
  end

  def contexts_eddsa
    @contexts_eddsa ||= {
      "https://www.w3.org/ns/credentials/v2" =>
        File.read(path("contexts/credentials-v2.jsonld")),
      "https://www.w3.org/ns/credentials/examples/v2" =>
        File.read(path("contexts/examples-v2.jsonld")),
    }
  end

  def contexts_quantum
    @contexts_quantum ||= {
      "https://www.w3.org/ns/credentials/v2" =>
        File.read(path("contexts/credentials-v2.jsonld")),
      "https://w3id.org/citizenship/v4rc1" =>
        File.read(path("contexts/citizenship-v4rc1.jsonld")),
    }
  end

  def hex_to_bytes(hex)
    [hex.strip].pack("H*")
  end

  def sha256_hex(bytes)
    OpenSSL::Digest.new("SHA256").hexdigest(bytes)
  end
end

RSpec.describe Canon::DataIntegrity do
  let(:key_pair) { DataIntegrityFixtures.json("keypair.json") }
  let(:private_key) { key_pair.fetch("privateKeyMultibase") }
  let(:eddsa_unsigned) { DataIntegrityFixtures.json("eddsa-jcs-2022", "unsigned.json") }

  describe "suite registry" do
    it "exposes the EdDSA and post-quantum cryptosuites" do
      expect(described_class.supported_cryptosuites).to eq(%w[
                                                             eddsa-jcs-2022 eddsa-rdfc-2022
                                                             mldsa44-jcs-2024 mldsa44-rdfc-2024
                                                             mldsa65-jcs-2024 mldsa65-rdfc-2024
                                                             mldsa87-jcs-2024 mldsa87-rdfc-2024
                                                             slhdsa128-jcs-2024 slhdsa128-rdfc-2024
                                                             slhdsa192-jcs-2024 slhdsa192-rdfc-2024
                                                             slhdsa256-jcs-2024 slhdsa256-rdfc-2024
                                                           ])
      expect(described_class.supported_cryptosuite?("eddsa-jcs-2022")).to be(true)
      expect(described_class.supported_cryptosuite?("bogus")).to be(false)
    end

    it "pins suite sizes and multicodec prefixes against the crypto backend" do
      described_class::SUITES.each_value do |suite|
        crypto = Canon::DataIntegrity::Crypto::ALGORITHMS.fetch(suite[:algorithm])
        expect(suite[:signature_size]).to eq(crypto[:signature_size])
        expect(suite[:hash_size]).to eq(
          OpenSSL::Digest.new(suite[:digest]).digest_length,
        )
        prefix = Canon::DataIntegrity::Crypto::PUBLIC_PREFIXES.fetch(
          suite[:multikey_prefix],
        )
        expect(prefix[:algorithm]).to eq(suite[:algorithm])
      end
    end

    it "validates XML Schema dateTime lexical values" do
      %w[
        2023-02-24T23:36:38Z
        2023-02-24T23:36:38.123+02:00
        -0001-01-01T00:00:00Z
        2024-02-29T00:00:00
        2023-02-24T24:00:00Z
      ].each do |value|
        expect(described_class.valid_xsd_datetime?(value)).to be(true),
                                                              "expected #{value} to be valid"
      end
      [
        "not-a-date", "2023-13-01T00:00:00Z", "2023-02-29T00:00:00Z",
        "2023-01-01T25:00:00Z", "2023-01-01T00:60:00Z",
        "2023-01-01T00:00:00+15:00", "2023-01-01T24:00:01Z"
      ].each do |value|
        expect(described_class.valid_xsd_datetime?(value)).to be(false),
                                                              "expected #{value} to be invalid"
      end
    end
  end

  describe "eddsa-jcs-2022" do
    let(:signed) { DataIntegrityFixtures.json("eddsa-jcs-2022", "signed.json") }
    let(:options) do
      signed.fetch("proof").except("proofValue")
    end

    it "reproduces the published proof configuration, transformation and hashes" do
      proof_config = described_class.proof_configuration(eddsa_unsigned, options)
      transformed = described_class.transformed_document(
        eddsa_unsigned, cryptosuite: "eddsa-jcs-2022"
      )
      expect(proof_config).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "proof_canon.txt"),
      )
      expect(transformed).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "doc_canon.txt"),
      )
      expect(DataIntegrityFixtures.sha256_hex(proof_config)).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "proof_hash.txt"),
      )
      expect(DataIntegrityFixtures.sha256_hex(transformed)).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "doc_hash.txt"),
      )

      data = described_class.hash_data(eddsa_unsigned, options)
      expect(data.unpack1("H*")).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "combined_hash.txt"),
      )
      expect(described_class.hash_data_hex(eddsa_unsigned, options)).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "combined_hash.txt"),
      )
      expect(described_class.preimage(eddsa_unsigned, options)).to eq(data)
      expect(described_class.proof_configuration(eddsa_unsigned, options))
        .to eq(proof_config)
    end

    it "creates the exact published proof" do
      proof = described_class.create_proof(
        eddsa_unsigned, options, private_key: private_key
      )
      expect(proof).to eq(signed.fetch("proof"))
    end

    it "verifies the published proof and returns the unsecured document" do
      result = described_class.verify_proof(signed)
      expect(result.verified?).to be(true)
      expect(result.reason).to be_nil
      expect(result.cryptosuite).to eq("eddsa-jcs-2022")
      expect(result.verified_document).to eq(eddsa_unsigned)
      expect(result.proof_bytes.unpack1("H*")).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "sig_hex.txt"),
      )
      expect(result.hash_data.unpack1("H*")).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "combined_hash.txt"),
      )
      expect(result.proof_configuration).to eq(
        DataIntegrityFixtures.text("eddsa-jcs-2022", "proof_canon.txt"),
      )
    end

    it "rejects tampered documents, proof options and signatures" do
      tampered_doc = Marshal.load(Marshal.dump(signed))
      tampered_doc["credentialSubject"]["alumniOf"] = "Example University"
      result = described_class.verify_proof(tampered_doc)
      expect(result.verified?).to be(false)
      expect(result.verified_document).to be_nil
      expect(result.reason).to eq(:verification_failed)

      tampered_options = Marshal.load(Marshal.dump(signed))
      tampered_options["proof"]["created"] = "2024-01-01T00:00:00Z"
      expect(described_class.verify_proof(tampered_options).verified?).to be(false)

      tampered_signature = Marshal.load(Marshal.dump(signed))
      value = tampered_signature["proof"]["proofValue"]
      replacement = value[-1] == "2" ? "3" : "2"
      tampered_signature["proof"]["proofValue"] =
        value[0...-1] + replacement
      expect(described_class.verify_proof(tampered_signature).verified?)
        .to be(false)
    end

    it "enforces the proof options context prefix rule" do
      tampered = Marshal.load(Marshal.dump(signed))
      tampered["@context"] = [
        "https://www.w3.org/ns/credentials/examples/v2",
      ]
      result = described_class.verify_proof(tampered)
      expect(result.verified?).to be(false)
      expect(result.reason).to eq(:context_prefix_mismatch)
    end

    it "refuses malformed and unsupported proof input" do
      expect { described_class.verify_proof(signed.merge("proof" => nil)) }
        .to raise_error(described_class::Error) { |error|
          expect(error.reason).to eq(:invalid_proof)
        }

      bad_suite = Marshal.load(Marshal.dump(signed))
      bad_suite["proof"]["cryptosuite"] = "unknown-suite"
      expect { described_class.verify_proof(bad_suite) }
        .to raise_error(described_class::Error) { |error|
          expect(error.reason).to eq(:unsupported_cryptosuite)
        }

      bad_created = options.merge("created" => "not-a-date")
      expect do
        described_class.create_proof(
          eddsa_unsigned, bad_created, private_key: private_key
        )
      end.to raise_error(described_class::Error) { |error|
        expect(error.reason).to eq(:invalid_datetime)
      }

      bad_type = options.merge("type" => "SomethingElse")
      expect do
        described_class.create_proof(
          eddsa_unsigned, bad_type, private_key: private_key
        )
      end.to raise_error(described_class::Error) { |error|
        expect(error.reason).to eq(:invalid_proof_configuration)
      }

      unsigned_no_proof = described_class.proof_configuration(
        eddsa_unsigned, options.merge("cryptosuite" => "eddsa-rdfc-2022"),
        contexts: DataIntegrityFixtures.contexts_eddsa
      )
      expect(unsigned_no_proof).to include("eddsa-rdfc-2022")
    end

    it "derives OpenSSL keys from did:key Multikeys and multibase keys" do
      verification_method = signed.dig("proof", "verificationMethod")
      key = described_class.public_key_from_multikey(verification_method)
      expect(key).to be_a(OpenSSL::PKey::PKey)
      result = described_class.verify_proof(signed, public_key: key)
      expect(result.verified?).to be(true)

      multibase_public = key_pair.fetch("publicKeyMultibase")
      expect(described_class.public_key_from_multikey(multibase_public))
        .to be_a(OpenSSL::PKey::PKey)

      resolver = ->(uri) do
        expect(uri).to eq(verification_method)
        multibase_public
      end
      expect(described_class.verify_proof(signed, key_resolver: resolver)
        .verified?).to be(true)
    end
  end

  describe "eddsa-rdfc-2022" do
    let(:signed) { DataIntegrityFixtures.json("eddsa-rdfc-2022", "signed.json") }
    let(:options) do
      signed.fetch("proof").except("proofValue")
    end
    let(:contexts) { DataIntegrityFixtures.contexts_eddsa }

    it "reproduces the published RDFC canonicalization and hashes" do
      config = described_class.proof_configuration(
        eddsa_unsigned, options, contexts: contexts
      )
      transformed = described_class.transformed_document(
        eddsa_unsigned, cryptosuite: "eddsa-rdfc-2022", contexts: contexts
      )
      expect(config).to eq(
        File.read(DataIntegrityFixtures.path("eddsa-rdfc-2022", "proof_canon.txt")),
      )
      expect(transformed).to eq(
        File.read(DataIntegrityFixtures.path("eddsa-rdfc-2022", "doc_canon.txt")),
      )
      expect(described_class.hash_data(eddsa_unsigned, options, contexts: contexts)
        .unpack1("H*")).to eq(
          DataIntegrityFixtures.text("eddsa-rdfc-2022", "combined_hash.txt"),
        )
    end

    it "creates and verifies the published proof" do
      proof = described_class.create_proof(
        eddsa_unsigned, options, private_key: private_key, contexts: contexts
      )
      expect(proof).to eq(signed.fetch("proof"))

      result = described_class.verify_proof(signed, contexts: contexts)
      expect(result.verified?).to be(true)
      expect(result.verified_document).to eq(eddsa_unsigned)
      expect(result.proof_bytes.unpack1("H*")).to eq(
        DataIntegrityFixtures.text("eddsa-rdfc-2022", "sig_hex.txt"),
      )
      expect(result.proof_configuration).to eq(
        File.read(DataIntegrityFixtures.path("eddsa-rdfc-2022", "proof_canon.txt")),
      )
    end

    it "rejects tampered documents and proof options" do
      tampered = Marshal.load(Marshal.dump(signed))
      tampered["credentialSubject"]["alumniOf"] = "Example University"
      expect(described_class.verify_proof(tampered, contexts: contexts)
        .verified?).to be(false)

      tampered_options = Marshal.load(Marshal.dump(signed))
      tampered_options["proof"]["created"] = "2024-01-01T00:00:00Z"
      expect(described_class.verify_proof(tampered_options, contexts: contexts)
        .verified?).to be(false)
    end

    it "requires the JSON-LD context documents" do
      expect { described_class.verify_proof(signed) }
        .to raise_error(described_class::Error) { |error|
          expect(error.reason).to eq(:canonicalization_error)
        }
    end
  end

  describe "post-quantum vectors" do
    let(:contexts) { DataIntegrityFixtures.contexts_quantum }
    let(:common) { DataIntegrityFixtures.path("quantum", "common") }
    let(:combined) do
      JSON.parse(File.read(File.join(common, "hashing-combined.json")))
    end

    {
      "mldsa44-jcs" => ["mldsa44-jcs-2024", "transform-jcs-sha256.txt"],
      "mldsa44-rdfc" => ["mldsa44-rdfc-2024", "transform-rdfc-sha256.txt"],
      "mldsa65-jcs" => ["mldsa65-jcs-2024", "transform-jcs-sha256.txt"],
      "mldsa65-rdfc" => ["mldsa65-rdfc-2024", "transform-rdfc-sha384.txt"],
      "slhdsa128-jcs" => ["slhdsa128-jcs-2024", "transform-jcs-sha256.txt"],
      "slhdsa128-rdfc" => ["slhdsa128-rdfc-2024", "transform-rdfc-sha256.txt"],
    }.each do |fixture, (suite, transform_file)|
      it "verifies the #{suite} vector and matches its canonical preimage" do
        signed = DataIntegrityFixtures.json("quantum", "#{fixture}.json")
        unsigned = signed.except("proof")
        options = signed.fetch("proof").except("proofValue")

        result = described_class.verify_proof(signed, contexts: contexts)
        expect(result.verified?).to be(true)
        expect(result.cryptosuite).to eq(suite)
        expect(result.hash_data.unpack1("H*")).to eq(combined.fetch(suite))
        expect(result.proof_configuration).to eq(
          File.read(File.join(common, "proofConfig-#{suite}.txt")),
        )
        expect(result.transformed_document).to eq(
          File.read(File.join(common, transform_file)),
        )
        expect(result.proof_bytes.bytesize).to eq(
          described_class::SUITES.fetch(suite)[:signature_size],
        )

        tampered = Marshal.load(Marshal.dump(signed))
        tampered["credentialSubject"]["familyName"] = "JONES"
        expect(described_class.verify_proof(tampered, contexts: contexts)
          .verified?).to be(false)

        tampered_options = Marshal.load(Marshal.dump(signed))
        tampered_options["proof"]["created"] = "2024-01-01T00:00:00Z"
        expect(described_class.verify_proof(tampered_options, contexts: contexts)
          .verified?).to be(false)

        expect(described_class.hash_data(unsigned, options, contexts: contexts)
          .unpack1("H*")).to eq(combined.fetch(suite))
      end
    end

    it "creates proofs from raw ML-DSA and SLH-DSA secret keys" do
      mldsa_keys = DataIntegrityFixtures.json("quantum", "keys", "mldsa.json")
      seed = mldsa_keys.dig("mldsa44", "secretSeedMultibase")
      signed = DataIntegrityFixtures.json("quantum", "mldsa44-jcs.json")
      unsigned = signed.except("proof")
      options = signed.fetch("proof").except("proofValue")
      proof = described_class.create_proof(
        unsigned, options, private_key: seed, contexts: contexts
      )
      expect(proof["proofValue"]).to start_with("u")
      result = described_class.verify_proof(
        unsigned.merge("proof" => proof), contexts: contexts
      )
      expect(result.verified?).to be(true)

      slh_keys = DataIntegrityFixtures.json("quantum", "keys", "slhdsa128.json")
      slh_signed = DataIntegrityFixtures.json("quantum", "slhdsa128-jcs.json")
      slh_unsigned = slh_signed.except("proof")
      slh_options = slh_signed.fetch("proof").except("proofValue")
      slh_proof = described_class.create_proof(
        slh_unsigned, slh_options,
        private_key: slh_keys.dig("slh128s", "secretKeyMultibase"),
        contexts: contexts
      )
      expect(described_class.verify_proof(
        slh_unsigned.merge("proof" => slh_proof), contexts: contexts
      ).verified?).to be(true)
    end

    it "generates preimages of the right size for every suite" do
      document = {
        "@context" => { "@vocab" => "https://example.org/" },
        "id" => "urn:example:doc",
        "description" => "hello",
      }
      described_class::SUITES.each_value do |suite|
        options = {
          "type" => "DataIntegrityProof",
          "cryptosuite" => suite[:name],
          "created" => "2023-02-24T23:38:38Z",
          "verificationMethod" => "did:example:1#key-1",
          "proofPurpose" => "assertionMethod",
        }
        data = described_class.hash_data(document, options)
        expect(data.bytesize).to eq(suite[:hash_size] * 2)
      end
    end

    it "round-trips proofs with generated OpenSSL keys for the fast suites" do
      document = {
        "@context" => { "@vocab" => "https://example.org/" },
        "id" => "urn:example:doc",
        "description" => "hello",
      }
      %w[
        eddsa-jcs-2022 eddsa-rdfc-2022
        mldsa44-jcs-2024 mldsa44-rdfc-2024
        mldsa65-jcs-2024 mldsa65-rdfc-2024
        mldsa87-jcs-2024 mldsa87-rdfc-2024
      ].each do |suite|
        info = described_class::SUITES.fetch(suite)
        crypto = Canon::DataIntegrity::Crypto::ALGORITHMS.fetch(info[:algorithm])
        key = OpenSSL::PKey.generate_key(crypto[:openssl_name])
        public_key = OpenSSL::PKey.read(key.public_to_der)
        options = {
          "type" => "DataIntegrityProof",
          "cryptosuite" => suite,
          "created" => "2023-02-24T23:38:38Z",
          "verificationMethod" => "did:example:1#key-1",
          "proofPurpose" => "assertionMethod",
        }
        proof = described_class.create_proof(
          document, options, private_key: key
        )
        signed = document.merge("proof" => proof)
        result = described_class.verify_proof(signed, public_key: public_key)
        expect(result.verified?).to be(true), "expected #{suite} to verify"

        tampered = document.merge(
          "description" => "goodbye", "proof" => proof,
        )
        expect(described_class.verify_proof(tampered, public_key: public_key)
          .verified?).to be(false), "expected #{suite} tamper to fail"
      end
    end
  end

  describe "post-quantum Multikey keys" do
    it "decodes each Multikey prefix into an OpenSSL key" do
      %w[
        quantum/mldsa44-jcs.json quantum/mldsa44-rdfc.json
        quantum/mldsa65-jcs.json quantum/slhdsa128-jcs.json
      ].each do |fixture|
        signed = DataIntegrityFixtures.json(fixture)
        key = described_class.public_key_from_multikey(
          signed.dig("proof", "verificationMethod"),
        )
        expect(key).to be_a(OpenSSL::PKey::PKey)
      end
    end
  end
end
