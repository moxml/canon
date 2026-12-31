# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "tempfile"
require "openssl"

# An output target that counts and hashes bytes without holding the
# output: the streaming canonicalize lane's bounded output slot.
class CanonicalizeStreamDigestOut
  attr_reader :bytes, :head

  def initialize(algorithm = "sha256")
    @digest = OpenSSL::Digest.new(algorithm)
    @bytes = 0
    @head = nil
  end

  def <<(chunk)
    @head ||= chunk.dup
    @bytes += chunk.bytesize
    @digest.update(chunk)
    self
  end

  def hexdigest
    @digest.hexdigest
  end
end

# A source that synthesizes its XML as the parser reads it: the
# document text never exists in memory, so the live heap at the last
# read is the streaming lane's own working set.
class CanonicalizeStreamGeneratedXMLIO
  attr_reader :live_slots_at_eof

  def initialize(count)
    @count = count
    @index = 0
    @pending = +"<root>"
    @stage = :body
  end

  def read(length = nil)
    if @pending.bytesize < (length || 65_536) && @stage == :body
      fill(length || 65_536)
    end
    chunk = @pending.slice!(0, length || @pending.bytesize)
    chunk = nil if chunk.empty? && @stage == :done
    chunk
  end

  private

  def fill(target)
    while @pending.bytesize < target && @index < @count
      @pending << format('<item id="%<index>d"><name>value %<index>d</name></item>',
                         index: @index)
      @index += 1
    end
    return unless @index >= @count

    @pending << "</root>"
    @stage = :done
    GC.start
    @live_slots_at_eof = GC.stat(:heap_live_slots)
  end
end

STREAM_CANONICALIZE_XML_SAMPLE =
  '<?xml version="1.0"?><root b="2" a="1"><child x="10">text</child></root>'
STREAM_CANONICALIZE_JSON_SAMPLE =
  '{"b":[1,2,{"c":"d"}],"a":{"x":1,"y":[true,null]},"z":"str"}'
STREAM_CANONICALIZE_YAML_SAMPLE =
  "b:\n- 1\n- 2\n- c: d\na:\n  x: 1\n  y:\n  - true\n  - ~\nz: str\n"

# The streaming canonical output and streaming equivalence
# (moxml/canon#451): canonicalize_io writes the canonical form while
# reading the io; equivalent_io? compares by canonical digest in
# constant memory.
RSpec.describe "streaming canonical output and equivalence" do
  describe "Canon.canonicalize_io" do
    def canonicalize(source, format, **options)
      out = StringIO.new(+"")
      Canon.canonicalize_io(StringIO.new(source), out, format: format,
                                                       **options)
      out.string
    end

    describe "byte identity with the in-memory canonical form" do
      it "matches canonical_form for XML, JSON and YAML" do
        expect(canonicalize(STREAM_CANONICALIZE_XML_SAMPLE, :xml))
          .to eq(Canon::Digest.canonical_form(STREAM_CANONICALIZE_XML_SAMPLE, :xml))
        expect(canonicalize(STREAM_CANONICALIZE_JSON_SAMPLE, :json))
          .to eq(Canon::Digest.canonical_form(STREAM_CANONICALIZE_JSON_SAMPLE, :json))
        expect(canonicalize(STREAM_CANONICALIZE_YAML_SAMPLE, :yaml))
          .to eq(Canon::Digest.canonical_form(STREAM_CANONICALIZE_YAML_SAMPLE, :yaml))
      end

      it "matches canonical_form on the fixture corpus" do
        fixtures = File.expand_path("../fixtures", __dir__)
        {
          xml: Dir.glob(File.join(fixtures, "xml", "*.xml")),
          json: Dir.glob(File.join(fixtures, "json", "*.json")),
          yaml: Dir.glob(File.join(fixtures, "yaml", "*.yaml")),
        }.each do |format, paths|
          expect(paths).not_to be_empty
          paths.each do |path|
            source = File.read(path)
            expect(canonicalize(source, format))
              .to eq(Canon::Digest.canonical_form(source, format)),
                  "byte mismatch for #{path}"
          end
        end
      end

      it "writes exactly the bytes digest_io hashes" do
        {
          xml: STREAM_CANONICALIZE_XML_SAMPLE,
          json: STREAM_CANONICALIZE_JSON_SAMPLE,
          yaml: STREAM_CANONICALIZE_YAML_SAMPLE,
        }.each do |format, source|
          bytes = canonicalize(source, format)
          expect(OpenSSL::Digest.new("sha256").hexdigest(bytes))
            .to eq(Canon::Digest.digest_io(StringIO.new(source), format))
        end
      end

      it "is independent of the JSON read chunk size" do
        outputs = [1, 3, 7, 64, 65_536].map do |chunk|
          canonicalize(STREAM_CANONICALIZE_JSON_SAMPLE, :json, chunk: chunk)
        end
        expect(outputs.uniq.length).to be(1)
        expect(outputs.first)
          .to eq(Canon::Digest.canonical_form(STREAM_CANONICALIZE_JSON_SAMPLE, :json))
      end

      it "reads HTML through the in-memory fallback" do
        html = "<html><body><b>2</b><a>1</a><p>x</p></body></html>"
        expect(canonicalize(html, :html))
          .to eq(Canon::Digest.canonical_form(html, :html))
        expect(canonicalize(html, :html4))
          .to eq(Canon::Digest.canonical_form(html, :html4))
        expect(canonicalize(html, :html5))
          .to eq(Canon::Digest.canonical_form(html, :html5))
      end
    end

    describe "output target and io contract" do
      it "returns the output target" do
        out = StringIO.new(+"")
        expect(Canon.canonicalize_io(StringIO.new("<r/>"), out))
          .to equal(out)
      end

      it "writes to a real file opened in binary mode" do
        Tempfile.create(["canon-canonicalize", ".xml"]) do |file|
          file.close
          File.open(file.path, "wb") do |io|
            Canon.canonicalize_io(StringIO.new(STREAM_CANONICALIZE_XML_SAMPLE),
                                  io, format: :xml)
          end
          expect(File.binread(file.path))
            .to eq(Canon::Digest.canonical_form(STREAM_CANONICALIZE_XML_SAMPLE,
                                                :xml).b)
        end
      end

      it "reads the io from its current position without rewinding" do
        io = StringIO.new("skip<r/>")
        io.read(4)
        out = StringIO.new(+"")
        Canon.canonicalize_io(io, out, format: :xml)
        expect(out.string).to eq("<r></r>")
        expect(io.eof?).to be(true)
      end

      it "rejects unsupported formats and xml profiles" do
        expect { canonicalize("x", :nope) }
          .to raise_error(Canon::Error, /Unsupported format/)
        expect do
          canonicalize(STREAM_CANONICALIZE_XML_SAMPLE, :xml,
                       xml_profile: :c14n11)
        end.to raise_error(Canon::Error, /xml_profile/)
      end

      it "propagates validation errors" do
        expect { canonicalize("<r><unclosed></r>", :xml) }
          .to raise_error(Canon::ValidationError)
        expect { canonicalize('{"a":}', :json) }
          .to raise_error(Canon::ValidationError)
        expect { canonicalize("a: [1,", :yaml) }
          .to raise_error(Canon::ValidationError)
      end
    end

    describe "constant memory" do
      it "streams a large document into a bounded output slot" do
        GC.start
        baseline = GC.stat(:heap_live_slots)
        source = CanonicalizeStreamGeneratedXMLIO.new(50_000)
        out = CanonicalizeStreamDigestOut.new
        Canon.canonicalize_io(source, out, format: :xml)
        expect(out.bytes).to be > 0
        expect(out.head).to start_with("<root>")
        expect(out.hexdigest).to match(/\A[0-9a-f]{64}\z/)
        expect(source.live_slots_at_eof).not_to be_nil
        expect(source.live_slots_at_eof - baseline).to be < 20_000
      end

      it "matches canonical_form on a generated document" do
        doc = +"<root>"
        2_000.times do |index|
          doc << format('<item id="%<index>d"><name>value %<index>d</name></item>',
                        index: index)
        end
        doc << "</root>"
        expect(canonicalize(doc, :xml))
          .to eq(Canon::Digest.canonical_form(doc, :xml))
      end
    end
  end

  describe "Canon.equivalent_io?" do
    def equivalent?(first, second, format: :xml, **options)
      Canon.equivalent_io?(StringIO.new(first), StringIO.new(second),
                           format: format, **options)
    end

    it "treats formatting-only differences as equivalent" do
      expect(equivalent?('<r a="1" b="2"/>', '<r b="2" a="1"/>')).to be(true)
      expect(equivalent?("<r>\n  <a>1</a>\n</r>", "<r><a>1</a></r>"))
        .to be(true)
      expect(equivalent?('{"a":1,"b":[1,2]}',
                         '{ "b": [ 1 , 2 ], "a" : 1 }', format: :json))
        .to be(true)
      expect(equivalent?("a: 1\nb: 2\n", "b: 2\na: 1\n", format: :yaml))
        .to be(true)
      expect(equivalent?("<html><body><b x=\"1\" y=\"2\">t</b></body></html>",
                         "<html><body><b y=\"2\" x=\"1\">t</b></body></html>",
                         format: :html)).to be(true)
    end

    it "returns false when the canonical content differs" do
      expect(equivalent?("<a/>", "<b/>")).to be(false)
      expect(equivalent?("<r><a/><b/></r>", "<r><b/><a/></r>")).to be(false)
      expect(equivalent?('{"a":1}', '{"a":2}', format: :json)).to be(false)
      expect(equivalent?("a: 1\n", "a: 2\n", format: :yaml)).to be(false)
      expect(equivalent?("<p>x</p>", "<p>y</p>", format: :html)).to be(false)
    end

    it "accepts an alternate algorithm and applies it to both sides" do
      expect(equivalent?('<r a="1"/>', '<r a="1"/>', algorithm: "sha512"))
        .to be(true)
      expect(equivalent?('<r a="1"/>', '<r a="2"/>', algorithm: "sha512"))
        .to be(false)
    end

    it "reads each io from its current position and consumes it" do
      io1 = StringIO.new("skip<r/>")
      io1.read(4)
      io2 = StringIO.new("<r/>")
      expect(Canon.equivalent_io?(io1, io2)).to be(true)
      expect(io1.eof?).to be(true)
      expect(io2.eof?).to be(true)
    end

    it "propagates validation errors and rejects unsupported options" do
      expect { equivalent?("<r>", "<r/>") }
        .to raise_error(Canon::ValidationError)
      expect { equivalent?("<r/>", "<r/>", format: :nope) }
        .to raise_error(Canon::Error, /Unsupported format/)
      expect { equivalent?("<r/>", "<r/>", xml_profile: :c14n11) }
        .to raise_error(Canon::Error, /xml_profile/)
    end

    it "compares large documents in constant memory" do
      GC.start
      baseline = GC.stat(:heap_live_slots)
      first = CanonicalizeStreamGeneratedXMLIO.new(20_000)
      second = CanonicalizeStreamGeneratedXMLIO.new(20_000)
      expect(Canon.equivalent_io?(first, second)).to be(true)
      expect(second.live_slots_at_eof).not_to be_nil
      expect(second.live_slots_at_eof - baseline).to be < 20_000
    end
  end

  describe "native streaming fast path (moxml/canon#482)" do
    before do
      skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?
    end

    def canonicalize_native(source, format, **options)
      out = StringIO.new(+"")
      Canon.canonicalize_io(StringIO.new(source), out, format: format,
                                                       **options)
      out.string
    end

    it "writes the same canonical bytes as the pure-Ruby lane" do
      {
        xml: STREAM_CANONICALIZE_XML_SAMPLE,
        yaml: STREAM_CANONICALIZE_YAML_SAMPLE,
      }.each do |format, source|
        pure = canonicalize_native(source, format, native: false)
        forced = canonicalize_native(source, format, native: true)
        expect(forced).to eq(pure)
        expect(canonicalize_native(source, format)).to eq(pure)
        expect(pure).to eq(Canon::Digest.canonical_form(source, format))
      end
    end

    it "writes UTF-8 text content byte-identically" do
      source = "<r><!-- c --><a>héllo 日本語 😀</a></r>"
      out = StringIO.new(+"")
      Canon.canonicalize_io(StringIO.new(source), out, format: :xml,
                                                       native: true)
      expect(out.string).to eq(Canon::Digest.canonical_form(source, :xml))
    end

    it "keeps the pure-Ruby writer for JSON and rejects native JSON" do
      source = STREAM_CANONICALIZE_JSON_SAMPLE
      expect(canonicalize_native(source, :json))
        .to eq(Canon::Digest.canonical_form(source, :json))
      expect { canonicalize_native(source, :json, native: true) }
        .to raise_error(Canon::Error,
                        /native streaming is not available for :json/)
    end

    it "propagates the same validation error class on the native lane" do
      expect do
        canonicalize_native("<r><unclosed></r>", :xml, native: true)
      end.to raise_error(Canon::ValidationError)
      expect do
        canonicalize_native("a: [1,", :yaml, native: true)
      end.to raise_error(Canon::ValidationError)
    end

    it "serves equivalent_io? through the native lane" do
      expect(Canon.equivalent_io?(StringIO.new('<r a="1" b="2"/>'),
                                  StringIO.new('<r b="2" a="1"/>'),
                                  format: :xml, native: true)).to be(true)
      expect(Canon.equivalent_io?(StringIO.new("<r/>"),
                                  StringIO.new("<b/>"),
                                  format: :xml, native: true)).to be(false)
    end
  end
end
