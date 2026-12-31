# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "stringio"
require "tmpdir"

# W6.3 review gate for the canonical-digests document: the law
# tokens asserted here read the implementation's own methods, so a
# digest-lane change without a doc update fails.
RSpec.describe "canonical-digests document review" do
  let(:doc) { File.read(File.join(__dir__, "../../../docs/_references/canonical-digests.adoc")) }

  it "exists" do
    expect(File.exist?(File.join(__dir__, "../../../docs/_references/canonical-digests.adoc"))).to be(true)
  end

  it "cites the entry points and the default algorithm" do
    expect(doc).to include("Canon::Digest.digest(content, format")
    expect(doc).to include(Canon::Digest::DEFAULT_ALGORITHM)
    expect(doc).to include("canonical_form(content, format)")
  end

  it "cites the XML lane's C14N form and rejects the pretty form" do
    expect(doc).to include("Canonical XML 1.1")
    expect(doc).to include("pretty: false")
    expect(Canon::Digest.canonical_form("<a b='1' c='2'/>", :xml))
      .to eq(Canon::Xml::C14n.canonicalize("<a b='1' c='2'/>", with_comments: false))
  end

  it "exercises the equivalence law the doc states" do
    # attribute order insignificant in XML
    expect(Canon::Digest.digest("<r x='1' y='2'/>", :xml))
      .to eq(Canon::Digest.digest("<r y='2' x='1'/>", :xml))
    # element order significant
    expect(Canon::Digest.digest("<r><a/><b/></r>", :xml))
      .not_to eq(Canon::Digest.digest("<r><b/><a/></r>", :xml))
    # mapping key order insignificant in JSON and YAML
    expect(Canon::Digest.digest('{"a":1,"b":2}', :json))
      .to eq(Canon::Digest.digest('{"b":2,"a":1}', :json))
    expect(Canon::Digest.digest("a: 1\nb: 2\n", :yaml))
      .to eq(Canon::Digest.digest("b: 2\na: 1\n", :yaml))
  end

  it "keeps digest(canonical form) == digest(source) on every lane" do
    %i[xml html yaml json].each do |format|
      source = case format
               when :xml then "<r><a x='1'>t</a></r>"
               when :html then "<html><body><p>Hello</p></body></html>"
               when :yaml then "a: 1\nb: [x, y]\n"
               else "{\"a\":1,\"b\":[\"x\",\"y\"]}"
               end
      form = Canon::Digest.canonical_form(source, format)
      expect(Canon::Digest.digest(form, format))
        .to eq(Canon::Digest.digest(source, format))
    end
  end

  it "cites the streaming entry points and the C14N profile" do
    expect(doc).to include("Canon::Digest.digest_io")
    expect(doc).to include("digest_file")
    expect(doc).to include(":c14n10_stream")
    expect(Canon::Digest::DEFAULT_CHUNK_SIZE).to eq(65_536)
    expect(doc).to include("65_536")
    source = "<r a='1'><b>t</b></r>"
    expect(Canon::Digest.digest_io(StringIO.new(source), :xml))
      .to eq(Canon::Digest.digest(source, :xml))
  end

  it "cites the streaming output, equivalence and tree digest entry points" do
    expect(doc).to include("Canon::Digest.canonicalize_io")
    expect(doc).to include("Canon::Digest::OutputSink")
    expect(doc).to include("Canon.equivalent_io?")
    expect(doc).to include("Canon::Digest.digest_tree")
    expect(doc).to include("manifest: true")
    expect(doc).to include(":raw")
  end

  it "exercises the streaming output and equivalence lanes the doc states" do
    source = "<r b='2' a='1'/>"
    out = StringIO.new(+"")
    Canon.canonicalize_io(StringIO.new(source), out, format: :xml)
    expect(out.string).to eq(Canon::Digest.canonical_form(source, :xml))
    expect(Canon.equivalent_io?(StringIO.new(source),
                                StringIO.new('<r a="1" b="2"/>'))).to be(true)
    expect(Canon.equivalent_io?(StringIO.new(source),
                                StringIO.new('<r a="1" b="3"/>'))).to be(false)
  end

  it "exercises the tree digest and manifest shape the doc states" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "a.json"), '{"b":2,"a":1}')
      manifest = Canon.digest_tree(dir, manifest: true)
      expect(manifest[:digest]).to eq(Canon.digest_tree(dir))
      expect(manifest[:files].first[:path]).to eq("a.json")
      expect(manifest[:files].first[:format]).to eq(:json)
    end
  end
end
