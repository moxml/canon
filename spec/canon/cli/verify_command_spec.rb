# frozen_string_literal: true

require "spec_helper"
require "canon/cli"
require "tmpdir"

RSpec.describe "canon verify" do
  let(:eddsa_jwk) do
    {
      "kty" => "OKP",
      "crv" => "Ed25519",
      "x_hex" => "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
      "d_hex" => "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
    }
  end
  let(:private_key) { Canon::Cose::Key.from_jwk(eddsa_jwk) }
  let(:public_key) { Canon::Cose::Key.public_key(private_key) }
  let(:public_hex) { eddsa_jwk["x_hex"] }
  let(:raw_public) { [public_hex].pack("H*") }

  def run_cli(args)
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    status = 0
    begin
      Canon::Cli.start(args)
    rescue SystemExit => e
      status = e.status
    ensure
      stdout = $stdout.string
      stderr = $stderr.string
      $stdout = old_stdout
      $stderr = old_stderr
    end
    [stdout, stderr, status]
  end

  def with_workspace(&block)
    Dir.mktmpdir("canon-verify", &block)
  end

  def write_file(dir, name, content)
    path = File.join(dir, name)
    File.binwrite(path, content)
    path
  end

  describe "jcs" do
    it "inspects the canonical form and preimage" do
      with_workspace do |dir|
        input = write_file(dir, "input.json", '{"b":1,"a":[2,1]}')
        stdout, stderr, status = run_cli(["verify", input, "--type", "jcs",
                                          "--json"])
        expect(status).to eq(0)
        expect(stderr).to eq("")
        report = Canon::JsonParsing.parse(stdout)
        expect(report["type"]).to eq("jcs")
        expect(report["verified"]).to be(true)
        expect(report["canonical"]).to eq('{"a":[2,1],"b":1}')
        expect(report["preimage_hex"]).to eq(
          '{"a":[2,1],"b":1}'.unpack1("H*"),
        )
        expect(report["digest"]).to match(/\Asha256:[0-9a-f]{64}\z/)
      end
    end

    it "auto-detects plain JSON as jcs" do
      with_workspace do |dir|
        input = write_file(dir, "input.json", '{"a":1}')
        stdout, _stderr, status = run_cli(["verify", input, "--json"])
        expect(status).to eq(0)
        expect(Canon::JsonParsing.parse(stdout)["type"]).to eq("jcs")
      end
    end

    it "exits 2 on refusal input" do
      with_workspace do |dir|
        input = write_file(dir, "dup.json", '{"a":1,"a":2}')
        _stdout, stderr, status = run_cli(["verify", input, "--type", "jcs"])
        expect(status).to eq(2)
        expect(stderr).to include("Error:")
      end
    end
  end

  describe "jws" do
    it "verifies a detached JSON JWS and reports the signing input" do
      with_workspace do |dir|
        payload = "jws payload"
        signed = Canon::AgentPayload::Jws.sign(
          { "alg" => "EdDSA", "kid" => "k1" }, payload,
          private_key: private_key
        )
        envelope = write_file(
          dir, "envelope.json",
          Canon::JsonParsing.generate(signed)
        )
        payload_path = write_file(dir, "payload.bin", payload)
        stdout, _stderr, status = run_cli(
          ["verify", envelope, "--type", "jws", "--key-hex", public_hex,
           "--payload", payload_path, "--json"],
        )
        expect(status).to eq(0)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["type"]).to eq("jws")
        expect(report["verified"]).to be(true)
        expect(report["alg"]).to eq("EdDSA")
        expect(report["detached"]).to be(true)
        expect(report["preimage_hex"]).to eq(
          Canon::AgentPayload::Jws.signing_input(
            signed["protected"], payload
          ).unpack1("H*"),
        )
      end
    end

    it "verifies a compact JWS and rejects a tampered one" do
      with_workspace do |dir|
        payload = "compact payload"
        signed = Canon::AgentPayload::Jws.sign(
          { "alg" => "EdDSA" }, payload, private_key: private_key
        )
        encoded_payload = Canon::DataIntegrity::Multibase.base64url_encode(
          payload,
        )
        compact = "#{signed['protected']}.#{encoded_payload}." \
                  "#{signed['signature']}"
        compact_path = write_file(dir, "compact.jws", compact)
        stdout, _stderr, status = run_cli(
          ["verify", compact_path, "--key-hex", public_hex, "--json"],
        )
        expect(status).to eq(0)
        expect(Canon::JsonParsing.parse(stdout)["type"]).to eq("jws")

        tampered = compact.sub(/.$/,
                               compact[-1] == "A" ? "B" : "A")
        tampered_path = write_file(dir, "tampered.jws", tampered)
        stdout, _stderr, status = run_cli(
          ["verify", tampered_path, "--key-hex", public_hex, "--json"],
        )
        expect(status).to eq(1)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["verified"]).to be(false)
        expect(report["reason"]).to eq("invalid_signature")
      end
    end

    it "exits 2 for unsupported algorithms and missing keys" do
      with_workspace do |dir|
        protected = Canon::AgentPayload::Jws.encode_protected_header(
          { "alg" => "HS256" },
        )
        envelope = write_file(
          dir, "unsupported.json",
          Canon::JsonParsing.generate(
            { "protected" => protected, "signature" => "AAAA" },
          )
        )
        payload = write_file(dir, "payload.bin", "data")
        _stdout, stderr, status = run_cli(
          ["verify", envelope, "--type", "jws", "--key-hex", public_hex,
           "--payload", payload],
        )
        expect(status).to eq(2)
        expect(stderr).to include("Error:")

        signed = Canon::AgentPayload::Jws.sign(
          { "alg" => "EdDSA" }, "data", private_key: private_key
        )
        valid = write_file(
          dir, "valid.json", Canon::JsonParsing.generate(signed)
        )
        _stdout, stderr, status = run_cli(
          ["verify", valid, "--type", "jws", "--payload", payload],
        )
        expect(status).to eq(2)
        expect(stderr).to include("requires --key")
      end
    end
  end

  describe "agent-card" do
    it "verifies all Agent Card signatures and reports their preimages" do
      with_workspace do |dir|
        card = {
          "name" => "Test Agent",
          "url" => "https://agent.example",
          "version" => "1.0",
        }
        signature = Canon::AgentPayload::AgentCard.sign(
          card, { "alg" => "EdDSA", "kid" => "k1", "typ" => "JOSE" },
          private_key: private_key
        )
        card["signatures"] = [signature]
        path = write_file(dir, "card.json", Canon::JsonParsing.generate(card))
        stdout, _stderr, status = run_cli(
          ["verify", path, "--key-hex", public_hex, "--json"],
        )
        expect(status).to eq(0)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["type"]).to eq("agent-card")
        expect(report["verified"]).to be(true)
        expect(report["signatures"].length).to eq(1)
        expect(report["signatures"].first["verified"]).to be(true)
        expect(report["preimage_hex"]).to eq(
          Canon::AgentPayload::Jws.detached_signing_input(
            signature["protected"],
            Canon::AgentPayload::AgentCard.canonical_payload(card),
          ).unpack1("H*"),
        )
      end
    end

    it "exits 1 for a tampered Agent Card" do
      with_workspace do |dir|
        card = { "name" => "Test Agent", "version" => "1.0" }
        signature = Canon::AgentPayload::AgentCard.sign(
          card, { "alg" => "EdDSA", "kid" => "k1" },
          private_key: private_key
        )
        card["signatures"] = [signature]
        card["name"] = "Tampered Agent"
        path = write_file(dir, "card.json", Canon::JsonParsing.generate(card))
        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "agent-card", "--key-hex", public_hex,
           "--json"],
        )
        expect(status).to eq(1)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["verified"]).to be(false)
        expect(report["reason"]).to eq("invalid_signature")
      end
    end
  end

  describe "data-integrity" do
    let(:document) do
      {
        "@context" => "https://www.w3.org/ns/credentials/v2",
        "@type" => "VerifiableCredential",
        "credentialSubject" => { "id" => "did:example:1" },
      }
    end

    def secured_document(document, private_key)
      multikey = Canon::DataIntegrity::Multibase.encode(
        "\xed\x01".b + [public_hex].pack("H*"),
        :base58btc,
      )
      options = {
        "type" => "DataIntegrityProof",
        "cryptosuite" => "eddsa-jcs-2022",
        "created" => "2026-01-01T00:00:00Z",
        "verificationMethod" => "did:key:#{multikey}",
      }
      proof = Canon::DataIntegrity.create_proof(
        document, options, private_key: private_key
      )
      document.merge("proof" => proof)
    end

    it "verifies a did:key Data Integrity proof without an explicit key" do
      with_workspace do |dir|
        secured = secured_document(document, private_key)
        path = write_file(dir, "vc.json", Canon::JsonParsing.generate(secured))
        stdout, _stderr, status = run_cli(["verify", path, "--json"])
        expect(status).to eq(0)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["type"]).to eq("data-integrity")
        expect(report["verified"]).to be(true)
        expect(report["cryptosuite"]).to eq("eddsa-jcs-2022")
        expect(report["preimage_hex"]).to match(/\A[0-9a-f]{128}\z/)
        expect(report["preimage_hex"]).to eq(
          Canon::DataIntegrity.verify_proof(secured).hash_data.unpack1("H*"),
        )
      end
    end

    it "exits 1 for a tampered document and 2 for an unsupported suite" do
      with_workspace do |dir|
        secured = secured_document(document, private_key)
        tampered = Marshal.load(Marshal.dump(secured))
        tampered["credentialSubject"]["id"] = "did:example:2"
        path = write_file(dir, "tampered.json",
                          Canon::JsonParsing.generate(tampered))
        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "data-integrity", "--json"],
        )
        expect(status).to eq(1)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["verified"]).to be(false)
        expect(report["reason"]).to eq("verification_failed")

        unsupported = Marshal.load(Marshal.dump(secured))
        unsupported["proof"]["cryptosuite"] = "unsupported-suite"
        bad_path = write_file(dir, "unsupported.json",
                              Canon::JsonParsing.generate(unsupported))
        _stdout, stderr, status = run_cli(
          ["verify", bad_path, "--type", "data-integrity"],
        )
        expect(status).to eq(2)
        expect(stderr).to include("Error:")
      end
    end
  end

  describe "cose" do
    it "verifies an attached COSE_Sign1_Tagged message" do
      with_workspace do |dir|
        message = Canon::Cose::Sign1.build(
          payload: "cose payload",
          protected_header: { 1 => -8, 4 => "k1".b },
          private_key: private_key,
        )
        path = write_file(dir, "message.cose", message.to_cbor)
        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "cose", "--key-hex", public_hex,
           "--json"],
        )
        expect(status).to eq(0)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["type"]).to eq("cose")
        expect(report["verified"]).to be(true)
        expect(report["tagged"]).to be(true)
        expect(report["detached"]).to be(false)
        expect(report["alg"]).to eq(-8)
        expect(report["alg_name"]).to eq("EdDSA")
        expect(report["protected_header"]["1"]).to eq(-8)
        expect(report["preimage_hex"]).to eq(
          message.sig_structure.unpack1("H*"),
        )
      end
    end

    it "verifies detached COSE messages and reports a missing payload" do
      with_workspace do |dir|
        message = Canon::Cose::Sign1.build(
          payload: "detached cose",
          protected_header: { 1 => -8 },
          private_key: private_key,
          detached: true,
        )
        path = write_file(dir, "detached.cose", message.to_cbor)
        payload = write_file(dir, "payload.bin", "detached cose")

        _stdout, stderr, status = run_cli(
          ["verify", path, "--type", "cose", "--key-hex", public_hex],
        )
        expect(status).to eq(2)
        expect(stderr).to eq("")

        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "cose", "--key-hex", public_hex,
           "--payload", payload, "--json"],
        )
        expect(status).to eq(0)
        expect(Canon::JsonParsing.parse(stdout)["detached"]).to be(true)

        wrong = write_file(dir, "wrong.bin", "different")
        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "cose", "--key-hex", public_hex,
           "--payload", wrong, "--json"],
        )
        expect(status).to eq(1)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["reason"]).to eq("invalid_signature")
      end
    end

    it "exits 1 for a tampered signature and 2 for an unsupported algorithm" do
      with_workspace do |dir|
        bytes = Canon::Cose::Sign1.create(
          payload: "cose payload",
          protected_header: { 1 => -8 },
          private_key: private_key,
        )
        tampered = bytes.dup
        tampered.setbyte(tampered.bytesize - 1, tampered.getbyte(-1) ^ 0x01)
        path = write_file(dir, "tampered.cose", tampered)
        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "cose", "--key-hex", public_hex,
           "--json"],
        )
        expect(status).to eq(1)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["verified"]).to be(false)
        expect(report["reason"]).to eq("invalid_signature")

        protected_bytes = Canon::Cose::Sign1.encode_protected_header(
          { 1 => -999 },
        )
        array = Canon::Cbor::Value.array([
                                           Canon::Cbor::Value.bytes(protected_bytes),
                                           Canon::Cbor::Value.map([]),
                                           Canon::Cbor::Value.bytes("x".b),
                                           Canon::Cbor::Value.bytes("x".b * 64),
                                         ])
        unsupported = write_file(
          dir, "unsupported.cose",
          Canon::Cbor.encode_deterministic(
            Canon::Cbor::Value.tag(18, array),
          )
        )
        stdout, _stderr, status = run_cli(
          ["verify", unsupported, "--type", "cose", "--key-hex", public_hex,
           "--json"],
        )
        expect(status).to eq(2)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["reason"]).to eq("unsupported_algorithm")
      end
    end
  end

  describe "scitt-statement" do
    it "verifies a Signed Statement and reports its CWT claims" do
      with_workspace do |dir|
        bytes = Canon::Cose::Scitt.signed_statement(
          payload: "scitt payload",
          issuer: "https://issuer.example",
          subject: "https://subject.example",
          protected_header: { 1 => -8, 4 => "key-1".b },
          private_key: private_key,
        )
        path = write_file(dir, "statement.cbor", bytes)
        stdout, _stderr, status = run_cli(
          ["verify", path, "--key-hex", public_hex, "--json"],
        )
        expect(status).to eq(0)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["type"]).to eq("scitt-statement")
        expect(report["verified"]).to be(true)
        expect(report["issuer"]).to eq("https://issuer.example")
        expect(report["subject"]).to eq("https://subject.example")
        expect(report["kid_hex"]).to eq("key-1".b.unpack1("H*"))
        expect(report["preimage_hex"]).to eq(
          Canon::Cose::Sign1.decode(bytes).sig_structure.unpack1("H*"),
        )
      end
    end

    it "exits 1 for a tampered payload and for missing CWT claims" do
      with_workspace do |dir|
        bytes = Canon::Cose::Scitt.signed_statement(
          payload: "scitt payload",
          issuer: "https://issuer.example",
          subject: "https://subject.example",
          protected_header: { 1 => -8, 4 => "key-1".b },
          private_key: private_key,
        )
        index = bytes.index("scitt payload")
        tampered = bytes.dup
        tampered.setbyte(index, "S".ord)
        path = write_file(dir, "tampered.cbor", tampered)
        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "scitt-statement",
           "--key-hex", public_hex, "--json"],
        )
        expect(status).to eq(1)
        expect(Canon::JsonParsing.parse(stdout)["reason"])
          .to eq("invalid_signature")

        no_claims = Canon::Cose::Sign1.create(
          payload: "x", protected_header: { 1 => -8, 4 => "key-1".b },
          private_key: private_key
        )
        no_claims_path = write_file(dir, "no-claims.cbor", no_claims)
        stdout, _stderr, status = run_cli(
          ["verify", no_claims_path, "--type", "scitt-statement",
           "--key-hex", public_hex, "--json"],
        )
        expect(status).to eq(1)
        expect(Canon::JsonParsing.parse(stdout)["reason"])
          .to eq("missing_cwt_claims")
      end
    end
  end

  describe "scitt-receipt" do
    let(:root) { "\x01".b * 32 }
    let(:inclusion_path) { ["\x02".b * 32] }

    it "verifies a detached inclusion receipt against its root" do
      with_workspace do |dir|
        bytes = Canon::Cose::Scitt.inclusion_receipt(
          root: root,
          issuer: "https://ts.example",
          subject: "https://subject.example",
          protected_header: { 1 => -8, 4 => "ts-1".b },
          private_key: private_key,
          tree_size: 2, leaf_index: 1,
          inclusion_path: inclusion_path
        )
        path = write_file(dir, "receipt.cbor", bytes)
        root_path = write_file(dir, "root.bin", root)
        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "scitt-receipt",
           "--key-hex", public_hex, "--payload", root_path, "--json"],
        )
        expect(status).to eq(0)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["type"]).to eq("scitt-receipt")
        expect(report["verified"]).to be(true)
        expect(report["vds"]).to eq(1)
        expect(report["proof_kinds"]).to eq(["inclusion"])
        expect(report["proof_count"]).to eq(1)
        expect(report["issuer"]).to eq("https://ts.example")
        expect(report["preimage_hex"]).to eq(
          Canon::Cose::Sign1.decode(bytes).sig_structure(
            payload: root,
          ).unpack1("H*"),
        )
      end
    end

    it "exits 1 for a wrong root and verifies an attached receipt without one" do
      with_workspace do |dir|
        detached = Canon::Cose::Scitt.inclusion_receipt(
          root: root,
          issuer: "https://ts.example",
          subject: "https://subject.example",
          protected_header: { 1 => -8, 4 => "ts-1".b },
          private_key: private_key,
          tree_size: 2, leaf_index: 1,
          inclusion_path: inclusion_path
        )
        path = write_file(dir, "receipt.cbor", detached)
        wrong_path = write_file(dir, "wrong-root.bin", "\x09".b * 32)
        stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "scitt-receipt",
           "--key-hex", public_hex, "--payload", wrong_path, "--json"],
        )
        expect(status).to eq(1)
        expect(Canon::JsonParsing.parse(stdout)["reason"])
          .to eq("invalid_signature")

        attached = Canon::Cose::Scitt.inclusion_receipt(
          root: root,
          issuer: "https://ts.example",
          subject: "https://subject.example",
          protected_header: { 1 => -8, 4 => "ts-1".b },
          private_key: private_key,
          tree_size: 2, leaf_index: 1,
          inclusion_path: inclusion_path,
          detached: false
        )
        attached_path = write_file(dir, "attached.cbor", attached)
        stdout, _stderr, status = run_cli(
          ["verify", attached_path, "--type", "scitt-receipt",
           "--key-hex", public_hex, "--json"],
        )
        expect(status).to eq(0)
        expect(Canon::JsonParsing.parse(stdout)["detached"]).to be(false)
      end
    end
  end

  describe "c2pa" do
    let(:claim) do
      {
        "claim_generator" => "canon-cli/1.0",
        "dc:title" => "CLI Test",
        "created_assertions" => ["c2pa.hash.data"],
      }
    end
    let(:signature_bytes) do
      Canon::Cose::C2pa.sign_claim(
        claim,
        protected_header: { 1 => -8, 33 => "certificate".b },
        private_key: private_key,
      )
    end

    it "verifies a claim signature and reports the claim and preimage" do
      with_workspace do |dir|
        sig_path = write_file(dir, "claim.sig", signature_bytes)
        claim_path = write_file(dir, "claim.cbor",
                                Canon::Cose::C2pa.claim_cbor(claim))
        stdout, _stderr, status = run_cli(
          ["verify", sig_path, "--type", "c2pa", "--key-hex", public_hex,
           "--payload", claim_path, "--json"],
        )
        expect(status).to eq(0)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["type"]).to eq("c2pa")
        expect(report["verified"]).to be(true)
        expect(report["claim"]).to eq(claim)
        expect(report["alg_name"]).to eq("EdDSA")
        expect(report["claim_cbor_hex"]).to eq(
          Canon::Cose::C2pa.claim_cbor(claim).unpack1("H*"),
        )
        message = Canon::Cose::Sign1.decode(signature_bytes)
        expect(report["preimage_hex"]).to eq(
          Canon::Cose::C2pa.sig_structure(
            Canon::Cose::C2pa.claim_cbor(claim),
            protected_header_bytes: message.protected_bytes,
          ).unpack1("H*"),
        )
      end
    end

    it "accepts a JSON claim file canonicalized by claim_cbor" do
      with_workspace do |dir|
        sig_path = write_file(dir, "claim.sig", signature_bytes)
        claim_path = write_file(dir, "claim.json",
                                Canon::JsonParsing.generate(claim))
        _stdout, _stderr, status = run_cli(
          ["verify", sig_path, "--type", "c2pa", "--key-hex", public_hex,
           "--payload", claim_path],
        )
        expect(status).to eq(0)
      end
    end

    it "exits 1 for tampered claims and signatures" do
      with_workspace do |dir|
        sig_path = write_file(dir, "claim.sig", signature_bytes)
        altered = claim.merge("dc:title" => "Altered")
        altered_path = write_file(dir, "altered.cbor",
                                  Canon::Cose::C2pa.claim_cbor(altered))
        stdout, _stderr, status = run_cli(
          ["verify", sig_path, "--type", "c2pa", "--key-hex", public_hex,
           "--payload", altered_path, "--json"],
        )
        expect(status).to eq(1)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["verified"]).to be(false)
        expect(report["reason"]).to eq("invalid_signature")

        tampered_sig = signature_bytes.dup
        tampered_sig.setbyte(tampered_sig.bytesize - 1,
                             tampered_sig.getbyte(-1) ^ 0x01)
        tampered_path = write_file(dir, "tampered.sig", tampered_sig)
        claim_path = write_file(dir, "claim.cbor",
                                Canon::Cose::C2pa.claim_cbor(claim))
        stdout, _stderr, status = run_cli(
          ["verify", tampered_path, "--type", "c2pa", "--key-hex", public_hex,
           "--payload", claim_path, "--json"],
        )
        expect(status).to eq(1)
        expect(Canon::JsonParsing.parse(stdout)["reason"])
          .to eq("invalid_signature")
      end
    end

    it "exits 2 for unsupported algorithms and missing payloads" do
      with_workspace do |dir|
        protected_bytes = Canon::Cose::Sign1.encode_protected_header(
          { 1 => -257 },
        )
        array = Canon::Cbor::Value.array([
                                           Canon::Cbor::Value.bytes(protected_bytes),
                                           Canon::Cbor::Value.map([]),
                                           Canon::Cbor::Value.null,
                                           Canon::Cbor::Value.bytes("x".b * 64),
                                         ])
        unsupported = write_file(
          dir, "unsupported.sig",
          Canon::Cbor.encode_deterministic(
            Canon::Cbor::Value.tag(18, array),
          )
        )
        claim_path = write_file(dir, "claim.cbor",
                                Canon::Cose::C2pa.claim_cbor(claim))
        stdout, _stderr, status = run_cli(
          ["verify", unsupported, "--type", "c2pa",
           "--key-hex", public_hex, "--payload", claim_path, "--json"],
        )
        expect(status).to eq(2)
        expect(Canon::JsonParsing.parse(stdout)["reason"])
          .to eq("unsupported_algorithm")

        sig_path = write_file(dir, "claim.sig", signature_bytes)
        _stdout, stderr, status = run_cli(
          ["verify", sig_path, "--type", "c2pa", "--key-hex", public_hex],
        )
        expect(status).to eq(2)
        expect(stderr).to include("--payload")
      end
    end
  end

  describe "key files and help" do
    it "accepts a DER public key file" do
      with_workspace do |dir|
        key_path = write_file(dir, "public.der", public_key.public_to_der)
        bytes = Canon::Cose::Sign1.create(
          payload: "key file",
          protected_header: { 1 => -8 },
          private_key: private_key,
        )
        path = write_file(dir, "message.cose", bytes)
        _stdout, _stderr, status = run_cli(
          ["verify", path, "--type", "cose", "--key", key_path],
        )
        expect(status).to eq(0)
      end
    end

    it "documents verify in help" do
      stdout, _stderr, status = run_cli(["help"])
      expect(status).to eq(0)
      expect(stdout).to include("verify")
      stdout, _stderr, status = run_cli(["help", "verify"])
      expect(status).to eq(0)
      %w[--type --key --key-hex --payload --json].each do |flag|
        expect(stdout).to include(flag)
      end
    end
  end
end
