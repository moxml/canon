# frozen_string_literal: true

require "spec_helper"

# The W3C Exclusive XML Canonicalization suite (REC xml-exc-c14n) as
# vendored in spec/fixtures/corpora/exc-c14n: 21 cases
# (merlin-c14n-two-09..26 and test-0..2), each an input document plus
# an optional XML-wrapped .xpath selection idiom and a .ns
# InclusiveNamespaces list. Expected bytes are libxml2's
# result/c14n/exc-without-comments outputs (PROVENANCE.txt); cases
# 15/16/25 expect the empty string — libxml2 ships no result file for
# them and its harness counts a missing file as matching only a
# zero-byte output.
module ExcC14nSuite
  ROOT = File.join(__dir__, "../../fixtures/corpora/exc-c14n").freeze
  EMPTY_EXPECTED = %w[merlin-c14n-two-15 merlin-c14n-two-16
                      merlin-c14n-two-25].freeze

  module_function

  def cases
    Dir.glob(File.join(ROOT, "*.xml")).map { |path| File.basename(path, ".xml") }.sort
  end

  def canonicalize(base)
    input = File.read(File.join(ROOT, "#{base}.xml"))
    ns_file = File.join(ROOT, "#{base}.ns")
    prefixes = File.exist?(ns_file) ? File.read(ns_file).split : []
    xpath_file = File.join(ROOT, "#{base}.xpath")
    if File.exist?(xpath_file)
      Canon::Xml::ExclusiveC14n.canonicalize(
        input,
        xpath: File.read(xpath_file).strip,
        inclusive_ns_prefixes: prefixes,
      )
    else
      Canon::Xml::ExclusiveC14n.canonicalize(
        input,
        inclusive_ns_prefixes: prefixes,
      )
    end
  end

  def expected(base)
    return "" if EMPTY_EXPECTED.include?(base)

    File.read(File.join(ROOT, "expected", base))
  end
end

RSpec.describe Canon::Xml::ExclusiveC14n do
  describe "W3C Exc-C14N suite corpus (libxml2 oracle)" do
    it "vendors the 21 cases and the 18 libxml2 expected outputs" do
      expect(ExcC14nSuite.cases.count).to eq(21)
      expect(Dir.glob(File.join(ExcC14nSuite::ROOT, "expected", "*")).count).to eq(18)
    end

    ExcC14nSuite.cases.each do |base|
      it "canonicalizes #{base} byte-identically to the oracle" do
        expect(ExcC14nSuite.canonicalize(base)).to eq(ExcC14nSuite.expected(base))
      end
    end
  end

  describe "namespace law (REC xml-exc-c14n §1.1 and §3)" do
    it "renders only visibly utilized prefixes (element and attribute)" do
      xml = %(<r xmlns:a="urn:a" xmlns:b="urn:b"><a:x b:y="1"/></r>)
      expect(described_class.canonicalize(xml))
        .to eq(%(<r><a:x xmlns:a="urn:a" xmlns:b="urn:b" b:y="1"></a:x></r>))
    end

    it "renders the default namespace on an element with no prefix" do
      # §1.1: an element visibly utilizes the default namespace
      # declaration when it has no namespace prefix (libxml2 agrees;
      # there is no separate libxml2-compat posture).
      xml = %(<r xmlns="urn:d"><c/></r>)
      expect(described_class.canonicalize(xml))
        .to eq(%(<r xmlns="urn:d"><c></c></r>))
    end

    it "does not render the default namespace on a prefixed element" do
      xml = %(<a:r xmlns:a="urn:a" xmlns="urn:d"><a:c/></a:r>)
      expect(described_class.canonicalize(xml))
        .to eq(%(<a:r xmlns:a="urn:a"><a:c></a:c></a:r>))
    end

    it "renders InclusiveNamespaces PrefixList prefixes regardless of use" do
      xml = %(<r xmlns:a="urn:a" xmlns:b="urn:b"><x/></r>)
      expect(described_class.canonicalize(xml, inclusive_ns_prefixes: ["a"]))
        .to eq(%(<r xmlns:a="urn:a"><x></x></r>))
    end

    it "handles #default as Canonical XML default-namespace processing" do
      xml = %(<a:r xmlns:a="urn:a" xmlns="urn:d"><a:c/></a:r>)
      expect(described_class.canonicalize(xml,
                                          inclusive_ns_prefixes: ["#default"]))
        .to eq(%(<a:r xmlns="urn:d" xmlns:a="urn:a"><a:c></a:c></a:r>))
    end

    it "undeclares the default namespace and re-declares it below" do
      xml = %(<r xmlns="urn:d"><c xmlns=""><d xmlns="urn:d"/></c></r>)
      expect(described_class.canonicalize(xml))
        .to eq(%(<r xmlns="urn:d"><c xmlns=""><d xmlns="urn:d"></d></c></r>))
    end

    it "drops xml:* attribute inheritance and xml:base fixup in subsets" do
      xpath = %(<XPath>(//. | //@* | //namespace::*)[ancestor-or-self::e6]</XPath>)
      xml = %(<doc xml:base="http://example.org/" xml:lang="en"><e6><x/></e6></doc>)
      expect(described_class.canonicalize(xml, xpath: xpath))
        .to eq(%(<e6><x></x></e6>))
    end

    it "renders document-level comments when with_comments is true" do
      expect(described_class.canonicalize(%(<r><!-- c -->x</r>),
                                          with_comments: true))
        .to eq(%(<r><!-- c -->x</r>))
    end
  end

  describe "subset selection with the C14N selection idiom" do
    it "selects the subtree of a prefixed element" do
      xpath = %(<XPath xmlns:x="urn:x">(//. | //@* | //namespace::*)[ancestor-or-self::x:b]</XPath>)
      xml = %(<root xmlns:x="urn:x"><a/><x:b><x:c/></x:b><x:d/></root>)
      expect(described_class.canonicalize(xml, xpath: xpath))
        .to eq(%(<x:b xmlns:x="urn:x"><x:c></x:c></x:b>))
    end

    it "evaluates extended predicates per candidate node" do
      xpath = %(<XPath>(//. | //@* | //namespace::*)[self::text() and parent::keep]</XPath>)
      xml = %(<root><keep>1</keep><drop>2</drop></root>)
      expect(described_class.canonicalize(xml, xpath: xpath)).to eq("1")
    end
  end

  describe "XMLDSig round-trip (W5.2)" do
    it "canonicalizes the ds:SignedInfo example byte-identically to libxml2",
       :requires_nokogiri do
      require "nokogiri"

      input = File.read(File.join(ExcC14nSuite::ROOT, "test-2.xml"))
      xpath = File.read(File.join(ExcC14nSuite::ROOT, "test-2.xpath"))
      mine = described_class.canonicalize(input, xpath: xpath.strip)
      ds = { "ds" => "http://www.w3.org/2000/09/xmldsig#" }
      signature = Nokogiri::XML(input).at_xpath("//ds:SignedInfo", ds)
      expect(mine)
        .to eq(signature.canonicalize(Nokogiri::XML::XML_C14N_EXCLUSIVE_1_0, [], false))
    end
  end
end
