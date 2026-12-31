# frozen_string_literal: true

require "spec_helper"

# W6.3 review gate for docs/_references/rdfc-10.adoc: the RDFC-1.0
# document must match SHIPPED behavior — the law tokens asserted here
# read the implementation's own constants and methods, so a
# canonicalization-lane change without a doc update fails.
RSpec.describe "rdfc-10 document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/rdfc-10.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists with the W3C anchors and the test-suite provenance" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("RDF Dataset Canonicalization 1.0")
    expect(doc).to include("W3C Recommendation of 2024")
    expect(doc).to include("URDNA2015")
    expect(doc).to include("Section 4.5")
    expect(doc).to include("Section 4.6")
    expect(doc).to include("Section 4.7")
    expect(doc).to include("Section 4.8")
    expect(doc).to include("Appendix A")
    expect(doc).to include("Section 9.2")
    expect(doc).to include("5ffaaa13c0e19a2a2f9e60d0ecd9efaf3edab633")
    expect(doc).to include("PROVENANCE.md")
    expect(doc).to include("LICENCE.md")
  end

  it "cites the entry points and result shapes" do
    %w[Canon::Rdfc.canonicalize
       Canon::Rdfc.canonicalize_with_identifiers
       Canon::Rdfc.canonical_digest
       Canon::Rdfc.equivalent?
       Canon::Rdfc.diff
       Canon.rdfc_canonicalize
       Canon.rdfc_canonical_digest
       Canon.rdfc_equivalent?
       Canon.rdfc_diff
       Canon::Rdfc::Canonicalization
       Canon::Rdfc::DiffResult
       Canon::Rdfc::Difference].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
    expect(doc).to include("canonical_nquads")
    expect(doc).to include("issued_identifiers")
    expect(doc).to include(":missing_quad")
    expect(doc).to include(":extra_quad")
    expect(doc).to include("max_deep_iterations:")
  end

  it "cites the algorithm, syntax surface and constants" do
    %w[Canon::Rdfc::Canonicalizer
       Canon::Rdfc::IdentifierIssuer
       Canon::Rdfc::NQuads
       Canon::Rdfc::Dataset
       Canon::Rdfc::Quad
       Canon::Rdfc::Iri
       Canon::Rdfc::BlankNode
       Canon::Rdfc::Literal].each do |token|
      expect(doc).to include(token), "type #{token} not documented"
    end
    expect(doc).to include(Canon::Rdfc::DEFAULT_ALGORITHM)
    expect(doc).to include("MAX_QUADS")
    expect(doc).to include("MAX_RECURSION_DEPTH")
    expect(doc).to include("1_000_000")
    expect(doc).to include("512")
    expect(doc).to include("XSD_STRING")
    expect(doc).to include("RDF_LANGSTRING")
    expect(doc).to include("c14n")
    expect(doc).to include("_:a")
    expect(doc).to include("_:z")
    expect(doc).to include("ECHAR")
    expect(doc).to include("UCHAR")
    expect(doc).to include("xsd:string")
  end

  it "cites the error surface and hazard limits" do
    expect(doc).to include("Canon::NQuadsParseError")
    expect(doc).to include("Canon::RdfcError")
    expect(doc).to include("Canon::SizeLimitExceededError")
    expect(doc).to include(":rdfc_quads")
    expect(doc).to include(":rdfc_depth")
    expect(doc).to include("test074")
    expect(doc).to include("test075")
    expect(doc).to include("SHA384")
    expect(Canon::NQuadsParseError.ancestors).to include(Canon::Error)
    expect(Canon::RdfcError.ancestors).to include(Canon::Error)
  end

  it "exercises the documented canonicalization and issued maps" do
    input = "<http://example.com/#p> <http://example.com/#q> _:e0 .\n"
    expect(Canon::Rdfc.canonicalize(input))
      .to eq("<http://example.com/#p> <http://example.com/#q> _:c14n0 .\n")
    result = Canon::Rdfc.canonicalize_with_identifiers(input)
    expect(result.issued_identifiers).to eq("e0" => "c14n0")
    expect(result.canonical_nquads).to eq(Canon::Rdfc.canonicalize(input))
    expect(Canon.rdfc_canonicalize(input))
      .to eq(Canon::Rdfc.canonicalize(input))
  end

  it "exercises the documented equivalence and difference shape" do
    first = "<urn:s> <urn:p> \"a\" .\n"
    second = "<urn:s> <urn:p> \"b\" .\n"
    expect(Canon::Rdfc.equivalent?("_:a <urn:p> <urn:o> .\n",
                                   "_:b <urn:p> <urn:o> .\n")).to be(true)
    expect(Canon::Rdfc.equivalent?(first, second)).to be(false)
    diff = Canon::Rdfc.diff(first, second)
    expect(diff.equivalent?).to be(false)
    expect(diff.differences.map(&:kind)).to eq(%i[missing_quad extra_quad])
    expect(diff.differences.map(&:graph)).to eq(["", ""])
    expect(diff.differences.first.statement).to eq("<urn:s> <urn:p> \"a\" .")
    expect(Canon.rdfc_equivalent?(first, second)).to be(false)
    expect(Canon.rdfc_diff(first, second).differences.length).to eq(2)
  end

  it "exercises the documented digest, limits and refusals" do
    expect(Canon::Rdfc::DEFAULT_ALGORITHM).to eq("sha256")
    expect(Canon::Rdfc::MAX_QUADS).to eq(1_000_000)
    expect(Canon::Rdfc::MAX_RECURSION_DEPTH).to eq(512)
    expect(Canon::Rdfc.canonical_digest(""))
      .to eq("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    expect { Canon::Rdfc.canonicalize("<urn:s> <urn:p> <urn:o>") }
      .to raise_error(Canon::NQuadsParseError, /\Aline 1, column \d+: expected/)
    expect do
      Canon::Rdfc.canonical_digest("", algorithm: "sha384")
    end.to raise_error(Canon::RdfcError, /SHA-256/)
  end
end
