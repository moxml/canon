# frozen_string_literal: true

require "spec_helper"

# Review gate for docs/_references/cose-scitt-c2pa.adoc: the tokens
# asserted here read the implementation's constants and entry points, so
# a COSE/SCITT/C2PA change without a doc update fails.
RSpec.describe "cose-scitt-c2pa document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/cose-scitt-c2pa.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists and cites the specification anchors" do
    expect(File.exist?(path)).to be(true)
    %w[
      RFC\ 9052 RFC\ 8949 RFC\ 9942 RFC\ 9943 C2PA\ 2.2 Signature1
      COSE_Sign1_Tagged Section\ 4.2.1 Section\ 4.4
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites the module entry points" do
    %w[
      Canon::Cose Canon::Cose::Sign1 Canon::Cose::Sign1.create
      Canon::Cose::Sign1.verify Canon::Cose::Sign1.decode
      Canon::Cose::Sign1.build Canon::Cose::Sign1.sig_structure
      Canon::Cose::Scitt Canon::Cose::Scitt.signed_statement
      Canon::Cose::Scitt.verify_signed_statement
      Canon::Cose::Scitt.inclusion_receipt
      Canon::Cose::Scitt.consistency_receipt
      Canon::Cose::Scitt.attach_receipts Canon::Cose::Scitt.receipts
      Canon::Cose::C2pa Canon::Cose::C2pa.claim_cbor
      Canon::Cose::C2pa.sig_structure Canon::Cose::C2pa.sign_claim
      Canon::Cose::C2pa.verify_claim Canon::Cose::Backend
      Canon::Cose::Key
    ].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
  end

  it "documents every default backend algorithm from the implementation" do
    Canon::Cose::ALGORITHMS.each_value do |info|
      expect(doc).to include(info[:name]), "algorithm #{info[:name]} missing"
    end
    expect(Canon::Cose::ALGORITHMS.keys).to eq(
      [-7, -8, -35, -36, -37, -38, -39, -257, -258, -259],
    )
    Canon::Cose::C2pa::ALLOWED_ALGORITHMS.each do |id|
      name = Canon::Cose::ALGORITHMS.fetch(id)[:name]
      expect(doc).to include(name)
    end
  end

  it "documents the header labels and proof content shapes" do
    %w[
      HEADER_ALG HEADER_CWT_CLAIMS HEADER_RECEIPTS HEADER_VDS HEADER_VDP
      VDS_RFC9162_SHA256 PROOF_INCLUSION PROOF_CONSISTENCY
      inclusion_proof_content consistency_proof_content
    ].each do |token|
      expect(doc).to include(token), "token #{token} missing"
    end
    expect(doc).to include("[tree_size, leaf_index, [hash, ...]]")
    expect(doc).to include("[tree_size_1, tree_size_2, [hash, ...]]")
  end

  it "documents the vendored conformance vectors" do
    %w[
      eddsa-sig-01.json ecdsa-sig-01.json rfc8152-appendix-c-2-1.json
      scitt-c2pa-vectors.json PROVENANCE.md
    ].each do |token|
      expect(doc).to include(token)
    end
    fixture_dir = File.expand_path("../../fixtures/cose", __dir__)
    %w[
      eddsa-sig-01.json ecdsa-sig-01.json rfc8152-appendix-c-2-1.json
      scitt-c2pa-vectors.json PROVENANCE.md
    ].each do |name|
      expect(File.exist?(File.join(fixture_dir, name))).to be(true)
    end
  end
end
