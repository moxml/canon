# frozen_string_literal: true

require "spec_helper"

# W6.3 review gate for the XML canonical-form document: the law tokens
# asserted here read the implementation's own behavior, so a canonical
# form change without a doc update fails.
RSpec.describe "xml-canonical-form document review" do
  let(:path) { File.join(__dir__, "../../../docs/_references/xml-canonical-form.adoc") }
  let(:doc) { File.read(path) }

  it "exists" do
    expect(File.exist?(path)).to be(true)
  end

  it "cites the entry points and the exclusive parameters" do
    expect(doc).to include("Canon::Xml::C14n.canonicalize(xml, with_comments:)")
    expect(doc).to include("Canon::Xml::ExclusiveC14n.canonicalize(xml,")
    expect(doc).to include("inclusive_ns_prefixes")
    expect(doc).to include("#default")
  end

  it "cites the exclusive parse posture and the native-lane asks" do
    expect(doc).to include("preserve_whitespace: true")
    expect(doc).to include("dtdattr: true")
    expect(doc).to include("leptris#2498")
    expect(doc).to include("leptris/leptris#2499")
  end

  it "pins the suite size and the empty-expected cases" do
    expect(doc).to include("21 cases")
    expect(doc).to include("18 files")
    expect(doc).to include("PROVENANCE.txt")
  end

  it "exercises the default-namespace law the doc states" do
    expect(Canon::Xml::ExclusiveC14n.canonicalize(%(<r xmlns="urn:d"><c/></r>)))
      .to eq(%(<r xmlns="urn:d"><c></c></r>))
    expect(Canon::Xml::ExclusiveC14n.canonicalize(%(<a:r xmlns:a="urn:a" xmlns="urn:d"><a:c/></a:r>)))
      .to eq(%(<a:r xmlns:a="urn:a"><a:c></a:c></a:r>))
  end

  it "exercises the bare-attribute subset law the doc states" do
    expect(Canon::Xml::C14n.canonicalize_subset(%(<root><x id="1">t</x></root>), "//@id"))
      .to eq(' id="1"')
  end

  it "exercises the entity-expansion law the doc states" do
    expect(Canon::Xml::C14n.canonicalize(%(<!DOCTYPE d [<!ENTITY e "hello">]><d>&e;</d>)))
      .to eq("<d>hello</d>")
  end
end
