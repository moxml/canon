# frozen_string_literal: true

require "spec_helper"

RSpec.describe "RDF Patch document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/rdf-patch.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:first) do
    "<http://example.org/s> <http://example.org/p> \"old\" .\n"
  end
  let(:second) do
    "<http://example.org/s> <http://example.org/p> \"new\" .\n" \
      "<http://example.org/s3> <http://example.org/p> \"x\" " \
      "<http://example.org/g> .\n"
  end

  it "exists and cites the API tokens" do
    expect(File.exist?(doc_path)).to be(true)
    %w[
      Canon::Rdfc::Patch Canon::Rdfc::Patch.operations
      Canon::Rdfc::Patch::Operation Canon::Rdfc::Patch::BLANK_NODE_WARNING
      Canon::Rdfc::Patch.rdf_patch Canon::Rdfc::Patch.sparql_update
      Canon::Rdfc::Patch.apply Canon::Rdfc.rdf_patch
      Canon::Rdfc.sparql_update Canon::Rdfc.apply_patch
      Canon::RdfPatchError Canon::SizeLimitExceededError
      :rdf_patch_operations :rdf_patch_bytes
      Patch::MAX_OPERATIONS Patch::MAX_PATCH_BYTES
      blank_nodes: :mark :allow :refuse
      prefixes: prefix_deletes: transaction: native:
      max_operations: max_patch_bytes:
      TX TC PA PD DELETE\ DATA INSERT\ DATA GRAPH
      --output-format --format\ nquads rdf-patch sparql-update
      .nq .nquads .nt
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "documents blank-node caveats and boundaries" do
    expect(doc).to include("not stable")
    expect(doc).to include("RDFC-1.0 canonical labels")
    expect(doc).to include("outside the contract")
    expect(doc).to include("term-level quad diff")
    expect(doc).to include("never rewrites canonical forms")
  end

  it "exercises the documented round-trip and CLI contracts" do
    patch = Canon::Rdfc.rdf_patch(first, second)
    expect(patch).to include("TX .\n", "TC .\n")
    expect(Canon::Rdfc.equivalent?(second,
                                   Canon::Rdfc.apply_patch(patch, first)))
      .to be(true)
    expect(Canon::Rdfc.sparql_update(first, second)).to include("INSERT DATA")
    expect(Canon::Rdfc::Patch::MAX_OPERATIONS).to be_a(Integer)
    expect(Canon::Rdfc::Patch::MAX_PATCH_BYTES).to be_a(Integer)
    expect(Canon::Rdfc.rdf_patch(first, first)).to eq("")
  end
end
