# frozen_string_literal: true

require "spec_helper"
require "stringio"

# Native leptris C14N 1.1 vs canon's Ruby processor: byte-identical
# output is the gate for the native lane in C14n.canonicalize. The
# lane is DEFAULT since libleptris 1.9.164 (all but one leptris#1015
# family closed); documents with document-level PIs are guarded back
# to the Ruby lane inside canonicalize.
#
# The xml:space shapes: the blank-run classification honors an
# inherited xml:space="preserve" until a descendant sets
# xml:space="default" (libxml2 areBlanks), so the native, Ruby and
# streaming lanes must agree on them byte-for-byte.
XML_SPACE_SHAPES = {
  "xml:space preserve" =>
    %(<r xml:space="preserve">\n  <a/>\n</r>),
  "xml:space nested default" =>
    %(<r xml:space="preserve">\n  <a/>\n  <b xml:space="default">\n    <c/>\n  </b>\n</r>),
  "xml:space nested override" =>
    %(<r xml:space="preserve">\n  <a>\n    <b/>\n  </a>\n  <c xml:space="default">\n    <d/>\n  </c>\n</r>),
}.freeze

CORPUS = {
  "simple doc" => %(<?xml version="1.0"?><root><a>1</a><b>2</b></root>),
  "escapes basic" => %(<r a="&lt;&amp;&quot;">t &amp; u</r>),
  "cdata" => %(<r><![CDATA[raw < & stuff]]></r>),
  "comments" => %(<r><!-- c -->a<!-- d --></r>),
  "doctype defaults" => %(<!DOCTYPE r [<!ATTLIST a def CDATA "dv">]><r><a/></r>),
  "cr references" => %(<r>a&#xD;b&#xA;c</r>),
  "empty default ns" => %(<r xmlns=""><a/><inner xmlns="urn:i"/></r>),
  "mixed content" => %(<r>text <b>bold</b> more <i>it</i> tail</r>),
  "empty elements" => %(<r><a/><b></b><c/></r>),
  "xml attributes" => %(<r xml:lang="en" xml:space="default"><a xml:id="x1"/></r>),
  "attribute ordering" => %(<e z="1" a="2" m="3" x:n="4" xmlns:x="urn:x"/>),
  "prefixed element under mixed default+prefixed ns" => %(<root xmlns="urn:r" xmlns:x="urn:x"><x:b/></root>),
  "right angle escaping" => "<r>t &gt; w</r>",
  "tab escaping in attributes" => %(<unicode><x y="&#9;">z</x></unicode>),
  "prefix rebinding" => %(<r xmlns:p="urn:1"><p:a><b xmlns:p="urn:2"><p:c/></b></p:a></r>),
  "doc-level comments" => %(<!-- before --><r/><!-- after -->),
  "redundant namespace redeclaration" => %(<root xmlns:a="http://a.com"><child xmlns:a="http://a.com"/></root>),
  "xml namespace omission" => %(<root xmlns:xml="http://www.w3.org/XML/1998/namespace"/>),
  **XML_SPACE_SHAPES,
}.freeze

# Records the streaming C14N writer's bytes for the lane-parity
# assertions (the writer only needs the sink's append interface).
class C14nParityRecordingSink
  attr_reader :buffer

  def initialize
    @buffer = +""
  end

  def <<(chunk)
    @buffer << chunk
    self
  end
end

# rubocop:disable-next Style/StringConcatenation -- fixture assembly
BIG_DOC = '<?xml version="1.0"?><root xmlns="urn:r" xmlns:x="urn:x">' +
  Array.new(500) { |i| %(<item i="#{i}" x:k="v">text &amp; content #{i} <b>m</b></item>) }.join +
  "</root>"

# Upstream-tracked divergences (leptris native C14N 1.1 vs canon's
# Ruby processor). The default lane guards around them; when these
# pass, the guard narrows to nothing.
# "attribute ordering" moved to CORPUS: fixed in libleptris 1.9.144.1.
PENDING_UPSTREAM = {
  "document-level PIs" => ['<?xml version="1.0"?><?target data?><r/><?after d2?>',
                           "native emits spec-correct document order; Ruby emits root-first non-conformant"],
  "CR reference preservation" => ["<r><e>&#xD;</e>text</r>",
                                  "canon-side: the DOM records parse drops the CR text node (SAX keeps it) — native preserves &#xD; correctly per C14N"],
  "mixed-content blank after element" => ["<a><b/>x<c/>\n</a>",
                                          "native lane (libleptris DROP_WS_TEXT) keeps the blank run once any text child appeared; libxml2 areBlanks requires the first or last kept child to be text (leptris/leptris#2605)"],
}.freeze

RSpec.describe "C14N engine parity" do
  def native_lane_forced?
    ENV["CANON_C14N_BACKEND"].to_s.casecmp("leptris").zero?
  end

  def native_lane_available?
    Canon::XmlBackend.moxml? && Canon::XmlParsing.moxml_adapter_name == :leptris &&
      Canon::Xml::C14n.send(:native_c14n_available?)
  end

  def native_lane_active?
    native_lane_forced? && native_lane_available?
  end

  def ruby_canonicalize(xml)
    old = ENV.fetch("CANON_C14N_BACKEND", nil)
    ENV["CANON_C14N_BACKEND"] = "ruby"
    begin
      Canon::Xml::C14n.canonicalize(xml)
    ensure
      ENV["CANON_C14N_BACKEND"] = old
    end
  end

  CORPUS.each do |name, xml|
    it "canonicalizes #{name} byte-identically" do
      skip "native lane not forced (CANON_C14N_BACKEND=leptris)" unless native_lane_forced?

      native = Canon::Xml::C14n.native_canonicalize(xml, false)
      expect(native).not_to be_nil
      expect(native).to eq(ruby_canonicalize(xml))
    end
  end

  it "canonicalizes a large document byte-identically" do
    skip "native lane not forced" unless native_lane_forced?

    native = Canon::Xml::C14n.native_canonicalize(BIG_DOC, false)
    expect(native).to eq(ruby_canonicalize(BIG_DOC))
    expect(native.length).to be > 10_000
  end

  PENDING_UPSTREAM.each do |name, (xml, reason)|
    xit "#{name} (#{reason})" do
      native = Canon::Xml::C14n.native_canonicalize(xml, false)
      skip "native lane not forced" if native.nil?
      expect(native).to eq(ruby_canonicalize(xml))
    end
  end

  it "keeps the Ruby processor for with_comments" do
    expect(Canon::Xml::C14n.native_canonicalize("<r/>", true)).to be_nil
  end

  it "declines malformed input in the native lane and keeps the Ruby lane's bytes" do
    malformed = "<a><b></a>"
    expect(Canon::Xml::C14n.native_canonicalize(malformed, false)).to be_nil
    expect(Canon::Xml::C14n.canonicalize(malformed))
      .to eq(ruby_canonicalize(malformed))
  end

  it "is the default lane when available" do
    old = ENV.fetch("CANON_C14N_BACKEND", nil)
    ENV.delete("CANON_C14N_BACKEND")
    Canon::Xml::C14n.reset_native_probe!
    begin
      if native_lane_available?
        xml = %(<r xmlns:a="urn:a"><a:b/></r>)
        expect(Canon::Xml::C14n.canonicalize(xml))
          .to eq(Canon::Xml::C14n.native_canonicalize(xml, false))
      end
    ensure
      ENV["CANON_C14N_BACKEND"] = old
      Canon::Xml::C14n.reset_native_probe!
    end
  end

  it "env=ruby forces the stdlib lane" do
    old = ENV.fetch("CANON_C14N_BACKEND", nil)
    ENV["CANON_C14N_BACKEND"] = "ruby"
    Canon::Xml::C14n.reset_native_probe!
    begin
      expect(Canon::Xml::C14n.native_canonicalize("<r/>", false)).to be_nil
    ensure
      ENV["CANON_C14N_BACKEND"] = old
      Canon::Xml::C14n.reset_native_probe!
    end
  end

  describe "xml:space lane parity" do
    def streaming_canonicalize(xml)
      sink = C14nParityRecordingSink.new
      stream = Canon::Digest::C14nStream.new(sink)
      Canon::Xml::Sax.parse_io(StringIO.new(xml), stream)
      stream.finish
      sink.buffer
    end

    it "keeps blank runs under xml:space=\"preserve\" in the Ruby lane" do
      expect(ruby_canonicalize(XML_SPACE_SHAPES["xml:space preserve"]))
        .to eq(%(<r xml:space="preserve">\n  <a></a>\n</r>))
    end

    it "resets inherited preserve under xml:space=\"default\"" do
      expect(ruby_canonicalize(XML_SPACE_SHAPES["xml:space nested default"]))
        .to eq(%(<r xml:space="preserve">\n  <a></a>\n  <b xml:space="default"><c></c></b>\n</r>))
    end

    XML_SPACE_SHAPES.each do |name, xml|
      it "agrees across the native, Ruby and streaming lanes for #{name}" do
        native = Canon::Xml::C14n.native_canonicalize(xml, false)
        skip "native C14N lane not available" if native.nil?

        expect(native).to eq(ruby_canonicalize(xml))
        expect(streaming_canonicalize(xml)).to eq(native)
      end
    end

    it "mirrors libxml2 areBlanks mixed-content checks in the Ruby and streaming lanes" do
      expect(ruby_canonicalize("<a><b/>x<c/>\n</a>"))
        .to eq("<a><b></b>x<c></c></a>")
      expect(streaming_canonicalize("<a><b/>x<c/>\n</a>"))
        .to eq("<a><b></b>x<c></c></a>")
      expect(ruby_canonicalize("<a>x<b/>\n<c/>\n</a>"))
        .to eq("<a>x<b></b>\n<c></c>\n</a>")
      expect(streaming_canonicalize("<a>x<b/>\n<c/>\n</a>"))
        .to eq("<a>x<b></b>\n<c></c>\n</a>")
    end
  end
end
