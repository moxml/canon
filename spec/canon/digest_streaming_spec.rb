# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "tempfile"

# Helper types for the streaming digest spec (top-level: they are not
# part of the example group).

# A sink that keeps the bytes, so the writers' canonical bytes can be
# asserted directly.
class DigestStreamRecordingSink
  attr_reader :buffer, :bytes

  def initialize
    @buffer = +""
    @bytes = 0
  end

  def <<(chunk)
    @buffer << chunk
    @bytes += chunk.bytesize
    self
  end

  def hexdigest
    @buffer
  end
end

# Records the engine-neutral SAX builder protocol.
class DigestStreamEventRecorder
  attr_reader :events

  def initialize
    @events = []
  end

  def start_element(name, attrs = [])
    @events << [:start, name, attrs]
  end

  def end_element(name)
    @events << [:end, name]
  end

  def characters(text)
    @events << [:chars, text]
  end

  def cdata(text)
    @events << [:cdata, text]
  end

  def comment(text)
    @events << [:comment, text]
  end

  def processing_instruction(name, data)
    @events << [:pi, name, data]
  end

  def error(message)
    @events << [:error, message]
  end

  def warning(_message); end

  def coalesced
    @events.each_with_object([]) do |event, out|
      if event[0] == :chars && out.last && out.last[0] == :chars
        out.last[1] = out.last[1] + event[1]
      else
        out << event.dup
      end
    end
  end
end

# A source that synthesizes its XML as the parser reads it: the
# document text never exists in memory, so the live heap at the last
# read is the streaming lane's own working set.
class DigestStreamGeneratedXMLIO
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

STREAM_DIGEST_XML_SAMPLE =
  '<?xml version="1.0"?><root b="2" a="1"><child x="10">text</child></root>'
STREAM_DIGEST_JSON_SAMPLE =
  '{"b":[1,2,{"c":"d"}],"a":{"x":1,"y":[true,null]},"z":"str"}'
STREAM_DIGEST_YAML_SAMPLE =
  "b:\n- 1\n- 2\n- c: d\na:\n  x: 1\n  y:\n  - true\n  - ~\nz: str\n"

# The streaming canonical digest (moxml/canon#411): digest_io /
# digest_file hash the canonical form while reading, never holding the
# document. The corpus parity gate is
# spec/support/stream_digest_parity.rb; this spec is the behaviour
# contract of the writers themselves.
RSpec.describe Canon::Digest do
  def c14n_bytes(xml)
    sink = DigestStreamRecordingSink.new
    stream = Canon::Digest::C14nStream.new(sink)
    Canon::Xml::Sax.parse_io(StringIO.new(xml), stream)
    stream.finish
    sink.buffer
  end

  def json_bytes(json, chunk: 7)
    sink = DigestStreamRecordingSink.new
    Canon::Digest::JsonStream.digest(StringIO.new(json), sink, chunk: chunk)
    sink.buffer
  end

  def yaml_bytes(yaml)
    sink = DigestStreamRecordingSink.new
    Canon::Digest::YamlStream.digest(StringIO.new(yaml), sink)
    sink.buffer
  end

  describe "parity with the in-memory digest" do
    it "matches Canon::Digest.digest for XML, JSON and YAML" do
      expect(described_class.digest_io(StringIO.new(STREAM_DIGEST_XML_SAMPLE), :xml))
        .to eq(described_class.digest(STREAM_DIGEST_XML_SAMPLE, :xml))
      expect(described_class.digest_io(StringIO.new(STREAM_DIGEST_JSON_SAMPLE), :json))
        .to eq(described_class.digest(STREAM_DIGEST_JSON_SAMPLE, :json))
      expect(described_class.digest_io(StringIO.new(STREAM_DIGEST_YAML_SAMPLE), :yaml))
        .to eq(described_class.digest(STREAM_DIGEST_YAML_SAMPLE, :yaml))
    end

    it "is independent of the JSON read chunk size" do
      digests = [1, 3, 7, 64, 65_536].map do |chunk|
        described_class.digest_io(StringIO.new(STREAM_DIGEST_JSON_SAMPLE),
                                  :json, chunk: chunk)
      end
      expect(digests.uniq.length).to be(1)
      expect(digests.first)
        .to eq(described_class.digest(STREAM_DIGEST_JSON_SAMPLE, :json))
    end

    it "digests a file path through digest_file" do
      Tempfile.create("canon-stream") do |file|
        file.write(STREAM_DIGEST_XML_SAMPLE)
        file.flush
        expect(described_class.digest_file(file.path, :xml))
          .to eq(described_class.digest(STREAM_DIGEST_XML_SAMPLE, :xml))
      end
    end

    it "accepts other OpenSSL digest algorithms" do
      require "openssl"
      expected = OpenSSL::Digest.new("sha512")
        .hexdigest(described_class.canonical_form(STREAM_DIGEST_XML_SAMPLE, :xml))
      expect(described_class.digest_io(StringIO.new(STREAM_DIGEST_XML_SAMPLE),
                                       :xml, algorithm: "sha512"))
        .to eq(expected)
    end

    it "rejects unsupported formats and xml profiles" do
      expect { described_class.digest_io(StringIO.new("x"), :nope) }
        .to raise_error(Canon::Error, /Unsupported format/)
      expect do
        described_class.digest_io(StringIO.new(STREAM_DIGEST_XML_SAMPLE), :xml,
                                  xml_profile: :c14n11)
      end.to raise_error(Canon::Error, /xml_profile/)
    end

    it "reads HTML through the in-memory lane" do
      html = "<html><body><p>b</p><p>a</p></body></html>"
      expect(described_class.digest_io(StringIO.new(html), :html))
        .to eq(described_class.digest(html, :html))
    end
  end

  describe "streaming C14N writer" do
    it "renders elements, sorted attributes and namespace bindings" do
      expect(c14n_bytes('<r z="1" a="2" xmlns:p="urn:x" p:k="3"/>'))
        .to eq('<r xmlns:p="urn:x" a="2" z="1" p:k="3"></r>')
      expect(c14n_bytes('<a xmlns="urn:d"><b xmlns=""/><c xmlns="urn:d"/></a>'))
        .to eq('<a xmlns="urn:d"><b xmlns=""></b><c></c></a>')
    end

    it "omits a superfluous xmlns=\"\" when no ancestor has a default" do
      expect(c14n_bytes('<r xmlns=""><a/><inner xmlns="urn:i"/></r>'))
        .to eq('<r><a></a><inner xmlns="urn:i"></inner></r>')
    end

    it "never declares the xml namespace" do
      expect(c14n_bytes('<r xml:lang="en" xml:space="preserve"/>'))
        .to eq('<r xml:lang="en" xml:space="preserve"></r>')
    end

    it "raises on a relative namespace URI" do
      expect { c14n_bytes('<r xmlns:p="relative"/>') }
        .to raise_error(Canon::Error, /Relative namespace URI/)
    end

    it "normalizes line ends and normalizes literal attribute whitespace" do
      expect(c14n_bytes("<r>a\r\nb\rc</r>")).to eq("<r>a\nb\nc</r>")
      expect(c14n_bytes("<r>a&#13;b</r>")).to eq("<r>a&#xD;b</r>")
      expect(c14n_bytes("<r a=\"x\ny\tz\r\nw\"/>"))
        .to eq('<r a="x y z w"></r>')
      # The streaming SAX seam cannot tell a literal newline from one
      # a character reference produced: attribute whitespace normalizes
      # either way (ledgered in the parity spec's notes).
      expect(c14n_bytes('<r a="x&#10;y&#9;z&#13;w"/>'))
        .to eq('<r a="x y z w"></r>')
    end

    it "classifies whitespace-only text per element like the in-memory lanes" do
      # Inter-element blanks drop; a whitespace-only leaf keeps its run
      # (libxml2 XML_PARSE_NOBLANKS areBlanks).
      expect(c14n_bytes("<r>  <x> </x>  </r>")).to eq("<r><x> </x></r>")
      expect(c14n_bytes("<r>  x  </r>")).to eq("<r>  x  </r>")
      # CDATA is literal content: kept even when whitespace-only; the
      # surrounding blank runs are not adjacent to a text child.
      expect(c14n_bytes("<r> <![CDATA[ ]]> </r>")).to eq("<r> </r>")
      expect(c14n_bytes("<r><![CDATA[a<b]]>t</r>")).to eq("<r>a&lt;bt</r>")
      # areBlanks mixed-content checks: a later run survives when the
      # element's first kept child is text or its preceding kept
      # sibling is text; text between elements that is neither does
      # not keep it (leptris/leptris#2605 for the native lane).
      expect(c14n_bytes("<a><b/>x<c/>\n</a>")).to eq("<a><b></b>x<c></c></a>")
      expect(c14n_bytes("<a>x<b/>\n<c/>\n</a>"))
        .to eq("<a>x<b></b>\n<c></c>\n</a>")
      expect(c14n_bytes("<a><b/>x\n</a>")).to eq("<a><b></b>x\n</a>")
      expect(c14n_bytes("<a><b/>x<!--c-->\n</a>")).to eq("<a><b></b>x</a>")
      expect(c14n_bytes("<a><b/><![CDATA[x]]>\n</a>"))
        .to eq("<a><b></b>x</a>")
    end

    it "keeps blank runs under xml:space=\"preserve\" until \"default\"" do
      expect(c14n_bytes(%(<r xml:space="preserve">\n  <a/>\n</r>)))
        .to eq(%(<r xml:space="preserve">\n  <a></a>\n</r>))
      nested = %(<r xml:space="preserve">\n  <a>\n    <b/>\n  </a>) +
        %(\n  <c xml:space="default">\n    <d/>\n  </c>\n</r>)
      expect(c14n_bytes(nested))
        .to eq(%(<r xml:space="preserve">\n  <a>\n    <b></b>\n  </a>) +
               %(\n  <c xml:space="default"><d></d></c>\n</r>))
      # Non-preserve values inherit the default rule.
      expect(c14n_bytes(%(<r xml:space="true">\n  <a/>\n</r>)))
        .to eq(%(<r xml:space="true"><a></a></r>))
    end

    it "drops comments and renders document-level PIs in document order" do
      expect(c14n_bytes("<?a?><?b  d?><r><!-- gone -->x</r><?c?>"))
        .to eq("<?a?>\n<?b d?>\n<r>x</r>\n<?c?>")
    end

    it "strips a UTF-8 BOM" do
      expect(c14n_bytes("\xEF\xBB\xBF<r/>")).to eq("<r></r>")
    end

    it "accepts a plain DOCTYPE and raises on malformed input" do
      expect(c14n_bytes("<!DOCTYPE r SYSTEM \"r.dtd\"><r/>")).to eq("<r></r>")
      expect { c14n_bytes("<r><unclosed></r>") }
        .to raise_error(Canon::ValidationError)
      expect { c14n_bytes("<r>") }
        .to raise_error(Canon::ValidationError)
    end
  end

  describe "streaming JSON writer" do
    it "produces the key-sorted, indented canonical form" do
      expect(json_bytes('{"b":1,"a":[true,null,{}],"c":{}}'))
        .to eq("{\n  \"a\": [\n    true,\n    null,\n    {}\n  ],\n  " \
               "\"b\": 1,\n  \"c\": {}\n}")
      expect(json_bytes("42")).to eq("42")
      expect(json_bytes("\"x\"")).to eq("\"x\"")
    end

    it "matches the in-memory number shapes" do
      expect(json_bytes("[1e2,-0,-0.0,1.0,12345678901234567890]"))
        .to eq("[\n  100.0,\n  0,\n  -0.0,\n  1.0,\n  12345678901234567890\n]")
      expect(json_bytes("[1e21,1e-7,1e-9,1e-10,1.5e300]"))
        .to eq("[\n  1e+21,\n  0.0000001,\n  0.000000001,\n  1e-10,\n  " \
               "1.5e+300\n]")
    end

    it "escapes strings per the canonical JSON rules" do
      expect(json_bytes('"a\\"b\\\\c\\/"')).to eq('"a\\"b\\\\c/"')
      expect(json_bytes("\"\\ud83d\\ude00 ü\"")).to eq("\"😀 ü\"")
      expect(json_bytes('"tab\\tquote\\"slash\\\\"'))
        .to eq('"tab\\tquote\\"slash\\\\"')
    end

    it "rejects duplicate keys, lone surrogates and non-finite numbers" do
      expect { json_bytes('{"a":1,"a":2}') }
        .to raise_error(Canon::ValidationError, /duplicate key "a"/)
      expect { json_bytes('"\ud800"') }
        .to raise_error(Canon::ValidationError)
      expect { json_bytes("[1e400]") }
        .to raise_error(Canon::ValidationError, /cannot represent Infinity/)
    end

    it "rejects malformed input" do
      ["", "tru", "[1,]", "{\"a\"}", "[1] 2", "\"\x01\"", "\"\xFF\""]
        .each do |bad|
          expect { json_bytes(bad) }.to raise_error(Canon::ValidationError),
                                        "expected #{bad.inspect} to be rejected"
        end
    end

    it "streams deep arrays and enforces its nesting guard" do
      doc = "#{'[' * 200}1#{']' * 200}"
      expect(described_class.digest_io(StringIO.new(doc), :json))
        .to eq(described_class.digest(doc, :json))

      guard = Canon::Digest::JsonStream::MAX_DEPTH
      deepest = "#{'[' * (guard - 1)}1#{']' * (guard - 1)}"
      expect(described_class.digest_io(StringIO.new(deepest), :json))
        .to match(/\A[0-9a-f]{64}\z/)
      too_deep = "#{'[' * guard}1#{']' * guard}"
      expect { described_class.digest_io(StringIO.new(too_deep), :json) }
        .to raise_error(Canon::ValidationError)
      # The in-memory engine's guard is build-dependent (the mingw
      # builds cap lower): canon's parse-hardening depth limit refuses
      # the guard-depth document on every build with a deterministic
      # SizeLimitExceededError.
      expect { described_class.digest(too_deep, :json) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:document_depth)
        }
    end
  end

  describe "streaming YAML writer" do
    it "streams a top-level sequence item by item" do
      yaml = "- b: 2\n  a: 1\n- - 1\n  - 2\n- 3\n"
      expect(yaml_bytes(yaml))
        .to eq("---\n- a: 1\n  b: 2\n- - 1\n  - 2\n- 3\n")
      expect(yaml_bytes("[]\n")).to eq("---\n[]\n")
    end

    it "emits every non-sequence root as one canonical value" do
      expect(yaml_bytes("b: 2\na: 1\n")).to eq("---\na: 1\nb: 2\n")
      expect(yaml_bytes("1\n")).to eq("--- 1\n")
      expect(yaml_bytes("")).to eq("--- \n")
      expect(yaml_bytes("---\n")).to eq("--- \n")
    end

    it "resolves aliases and merges with explicit keys winning" do
      merged = "base: &b\n  x: 1\nuse:\n  <<: *b\n  y: 2\n"
      expect(yaml_bytes(merged))
        .to eq(described_class.canonical_form(merged, :yaml))
      override = "base: &b {x: 1}\nuse:\n  x: 9\n  <<: *b\n"
      expect(yaml_bytes(override)).to include("  x: 9")
      seq = "a: &a {x: 1, y: 1}\nb: &b {x: 2}\nuse:\n  <<: [*a, *b]\n"
      expect(yaml_bytes(seq)).to include("  x: 1")
    end

    it "keeps the last duplicate key and reads only the first document" do
      expect(yaml_bytes("a: 1\na: 2\n")).to eq("---\na: 2\n")
      expect(yaml_bytes("a: 1\n---\nb: 2\n")).to eq("---\na: 1\n")
    end

    it "raises out of the streaming digest on invalid YAML" do
      expect { described_class.digest_io(StringIO.new("a: [1,"), :yaml) }
        .to raise_error(Canon::ValidationError)
    end
  end

  describe "Canon::Xml::Sax.parse_io" do
    it "drives the builder with the same event protocol as the string lane" do
      xml = '<?pi?><r xmlns:p="urn:x" a="1" p:b="2">' \
            "<!--c--><![CDATA[cd]]>t<?q d?></r>"
      from_string = DigestStreamEventRecorder.new
      Canon::Xml::Sax.parse(xml, from_string)
      from_io = DigestStreamEventRecorder.new
      Canon::Xml::Sax.parse_io(StringIO.new(xml), from_io)
      expect(from_io.coalesced).to eq(from_string.coalesced)
    end

    it "normalizes line ends and strips the BOM on the streaming lane" do
      recorder = DigestStreamEventRecorder.new
      Canon::Xml::Sax.parse_io(StringIO.new("\xEF\xBB\xBF<r>a\r\nb\rc</r>"),
                               recorder)
      expect(recorder.coalesced).to include([:chars, "a\nb\nc"])
    end
  end

  describe "constant memory" do
    it "holds no tree while hashing a large document" do
      GC.start
      baseline = GC.stat(:heap_live_slots)
      source = DigestStreamGeneratedXMLIO.new(100_000)
      digest = described_class.digest_io(source, :xml)
      expect(digest).to match(/\A[0-9a-f]{64}\z/)
      expect(source.live_slots_at_eof).not_to be_nil
      expect(source.live_slots_at_eof - baseline).to be < 20_000
    end

    it "matches the in-memory digest on a generated document" do
      doc = +"<root>"
      20_000.times do |index|
        doc << format('<item id="%<index>d"><name>value %<index>d</name></item>',
                      index: index)
      end
      doc << "</root>"
      expect(described_class.digest_io(StringIO.new(doc), :xml))
        .to eq(described_class.digest(doc, :xml))
    end
  end

  describe "native streaming fast path (moxml/canon#482)" do
    before do
      skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?
    end

    it "matches the pure-Ruby streaming digest for XML and YAML" do
      xml = STREAM_DIGEST_XML_SAMPLE
      expect(described_class.digest_io(StringIO.new(xml), :xml,
                                       native: true))
        .to eq(described_class.digest_io(StringIO.new(xml), :xml,
                                         native: false))
      expect(described_class.digest_io(StringIO.new(xml), :xml))
        .to eq(described_class.digest(xml, :xml))

      yaml_doc = STREAM_DIGEST_YAML_SAMPLE
      expect(described_class.digest_io(StringIO.new(yaml_doc), :yaml,
                                       native: true))
        .to eq(described_class.digest_io(StringIO.new(yaml_doc), :yaml,
                                         native: false))
      expect(described_class.digest_io(StringIO.new(yaml_doc), :yaml))
        .to eq(described_class.digest(yaml_doc, :yaml))
    end

    it "is independent of the chunk boundaries" do
      xml = STREAM_DIGEST_XML_SAMPLE
      stream = Canon::Native::DigestStream.new(:xml)
      xml.b.each_byte { |byte| stream.update(byte.chr) }
      expect(stream.finish)
        .to eq(described_class.digest_io(StringIO.new(xml), :xml,
                                         native: false))
    end

    it "accepts other OpenSSL digest algorithms on the native XML lane" do
      xml = STREAM_DIGEST_XML_SAMPLE
      expected = OpenSSL::Digest.new("sha512")
        .hexdigest(described_class.canonical_form(xml, :xml))
      expect(described_class.digest_io(StringIO.new(xml), :xml,
                                       algorithm: "sha512", native: true))
        .to eq(expected)
      expect(described_class.digest_io(StringIO.new(xml), :xml,
                                       algorithm: "sha512", native: false))
        .to eq(expected)
    end

    it "serves digest_file through the native lane" do
      Tempfile.create("canon-native-stream") do |file|
        file.write(STREAM_DIGEST_XML_SAMPLE)
        file.flush
        expect(described_class.digest_file(file.path, :xml, native: true))
          .to eq(described_class.digest_file(file.path, :xml, native: false))
        expect(described_class.digest_file(file.path, :xml))
          .to eq(described_class.digest(STREAM_DIGEST_XML_SAMPLE, :xml))
      end
    end

    it "raises ValidationError on the native XML lane for malformed XML" do
      expect do
        described_class.digest_io(StringIO.new("<r><unclosed></r>"), :xml,
                                  native: true)
      end.to raise_error(Canon::ValidationError)
      expect do
        described_class.digest_io(StringIO.new('<r xmlns:p="relative"/>'),
                                  :xml, native: true)
      end.to raise_error(Canon::Error, /Relative namespace URI/)
    end

    it "keeps the pure-Ruby streaming writer for JSON" do
      json = STREAM_DIGEST_JSON_SAMPLE
      expect(described_class.digest_io(StringIO.new(json), :json))
        .to eq(described_class.digest(json, :json))
      expect do
        described_class.digest_io(StringIO.new(json), :json, native: true)
      end.to raise_error(Canon::Error,
                         /native streaming is not available for :json/)
    end

    it "rejects an unsupported native option" do
      expect do
        described_class.digest_io(StringIO.new(STREAM_DIGEST_XML_SAMPLE),
                                  :xml, native: :nope)
      end.to raise_error(Canon::Error, /Unsupported native option/)
    end

    it "rejects a second finish on a native stream" do
      stream = Canon::Native::CanonicalStream.new(:xml)
      stream.update("<r/>")
      stream.finish
      expect { stream.finish }.to raise_error(RuntimeError, /already finished/)
      expect { stream.update("<r/>") }
        .to raise_error(RuntimeError, /already finished/)
    end
  end
end
