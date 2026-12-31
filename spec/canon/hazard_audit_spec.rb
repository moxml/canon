# frozen_string_literal: true

require "spec_helper"
require "json"
require "openssl"
require "stringio"
require "tempfile"
require "tmpdir"
require "timeout"

# Parse-hardening hazard audit (moxml/canon#449): one group per hazard
# class. Every limit breach must raise Canon::SizeLimitExceededError
# with a deterministic limit_type, bounded in time, on every public
# entry point that accepts untrusted input; normal documents and
# bounded benign inputs must keep working.
module HazardAuditFixtures
  module_function

  def xml_entity_bomb(levels, in_attribute: false)
    entities = ['<!ENTITY lol "lol">']
    (2..levels).each do |level|
      previous = level == 2 ? "lol" : "lol#{level - 1}"
      entities << %{<!ENTITY lol#{level} "#{"&#{previous};" * 10}">}
    end
    body = if in_attribute
             %{<lolz a="&lol#{levels};">x</lolz>}
           else
             "<lolz>&lol#{levels};</lolz>"
           end
    %(<?xml version="1.0"?>\n<!DOCTYPE lolz [\n#{entities.join("\n")}\n]>\n#{body})
  end

  def deep_xml(depth, inner = "x")
    ("<a>" * depth) + inner + ("</a>" * depth)
  end

  def yaml_alias_bomb(levels)
    lines = ["a0: &a0 [x, x]"]
    (1..levels).each do |level|
      refs = Array.new(10) { "*a#{level - 1}" }.join(", ")
      lines << "a#{level}: &a#{level} [#{refs}]"
    end
    "#{lines.join("\n")}\nroot: *a#{levels}\n"
  end

  def deep_yaml(depth)
    lines = (0...depth).map { |index| ("  " * index) + "k#{index}:" }
    "#{lines.join("\n")} v\n"
  end

  def deep_json(depth, inner = "1")
    ("[" * depth) + inner + ("]" * depth)
  end

  def deep_html(depth, inner = "x")
    "#{'<html><body>'}#{'<div>' * depth}#{inner}#{'</div>' * depth}" \
      "</body></html>"
  end

  # Run the block with the given DiffConfig keys set on every format,
  # restoring the previous programmatic values afterwards.
  def with_limits(overrides)
    config = Canon::Config.instance
    formats = %i[xml json yaml html]
    saved = formats.to_h do |format|
      [format, overrides.keys.to_h do |key|
        [key, config.public_send(format).diff.public_send(key)]
      end]
    end
    formats.each do |format|
      overrides.each do |key, value|
        config.public_send(format).diff.public_send("#{key}=", value)
      end
    end
    yield
  ensure
    formats.each do |format|
      saved[format].each do |key, value|
        config.public_send(format).diff.public_send("#{key}=", value)
      end
    end
  end
end

RSpec.describe "hazard audit and parse-hardening limits" do
  describe "XML entity expansion" do
    let(:content_bomb) { HazardAuditFixtures.xml_entity_bomb(9) }
    let(:attribute_bomb) do
      HazardAuditFixtures.xml_entity_bomb(9, in_attribute: true)
    end

    def expect_entity_limit(&block)
      expect(&block).to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:entity_expansion)
        expect(error.actual).to be > error.limit
        expect(error.message).to include("CANON_MAX_FILE_SIZE")
      end
    end

    it "rejects a billion-laughs bomb on parse, format and digest" do
      expect_entity_limit do
        Timeout.timeout(10) { Canon.parse_xml(content_bomb) }
      end
      expect_entity_limit do
        Timeout.timeout(10) { Canon.format_xml(content_bomb) }
      end
      expect_entity_limit do
        Timeout.timeout(10) { Canon.digest_xml(content_bomb) }
      end
    end

    it "rejects the attribute-value expansion variant that used to hang" do
      expect_entity_limit do
        Timeout.timeout(10) { Canon.parse_xml(attribute_bomb) }
      end
      expect_entity_limit do
        Timeout.timeout(10) { Canon.format_xml(attribute_bomb) }
      end
      expect_entity_limit do
        Timeout.timeout(10) { Canon.digest_xml(attribute_bomb) }
      end
    end

    it "rejects the bomb on every direct XML lane" do
      expect_entity_limit do
        Timeout.timeout(10) { Canon::Xml::C14n.canonicalize(attribute_bomb) }
      end
      expect_entity_limit do
        Timeout.timeout(10) do
          Canon::Xml::DataModel.from_xml(attribute_bomb, dtdattr: true)
        end
      end
      expect_entity_limit do
        Timeout.timeout(10) do
          Canon::Xml::ExclusiveC14n.canonicalize(attribute_bomb)
        end
      end
      expect_entity_limit do
        Timeout.timeout(10) do
          Canon::Xml::SaxBuilder.parse(attribute_bomb)
        end
      end
    end

    it "rejects the bomb on both comparison algorithms" do
      other = attribute_bomb.sub(">x<", ">y<")
      expect_entity_limit do
        Timeout.timeout(10) do
          Canon::Comparison.equivalent?(attribute_bomb, other, format: :xml)
        end
      end
      expect_entity_limit do
        Timeout.timeout(10) do
          Canon::Comparison.equivalent?(attribute_bomb, other,
                                        format: :xml,
                                        diff_algorithm: :semantic)
        end
      end
    end

    it "normalizes an engine amplification failure to the same limit error" do
      error = StandardError.new("Maximum entity amplification factor exceeded")
      expect { Canon::Limits.raise_for_xml_entity_error!(error, :xml) }
        .to raise_error(Canon::SizeLimitExceededError) do |raised|
          expect(raised.limit_type).to eq(:entity_expansion)
          expect(raised.message)
            .to include("engine entity-amplification limit")
        end
    end

    it "allows a bounded benign internal entity" do
      benign = %(<?xml version="1.0"?>\n<!DOCTYPE note [ <!ENTITY foo "bar"> ]>\n) +
        "<note>&foo;</note>"
      expect { Canon.parse_xml(benign) }.not_to raise_error
      formatted = Canon.format_xml(benign)
      expect(formatted.bytesize).to be < 300
      expect(formatted).to include("<note>")
      expect(formatted).to match(/&foo;|bar/)
    end

    it "never resolves external entities (no local file or network fetch)" do
      Tempfile.create(["canon-xxe", ".txt"]) do |file|
        file.write("CANON_XXE_SECRET_VALUE")
        file.flush
        xxe = "<?xml version=\"1.0\"?>\n<!DOCTYPE foo [<!ENTITY xxe SYSTEM \"file://#{file.path}\">]>\n<foo>&xxe;</foo>"
        expect { Timeout.timeout(10) { Canon.parse_xml(xxe) } }
          .not_to raise_error
        expect { Timeout.timeout(10) { Canon.format_xml(xxe) } }
          .not_to raise_error
        formatted = Canon.format_xml(xxe)
        expect(formatted).not_to include("CANON_XXE_SECRET_VALUE")
        expect(formatted).to include("&xxe;")
        parsed = Canon.parse_xml(xxe)
        expect(parsed.to_s).not_to include("CANON_XXE_SECRET_VALUE")
        expect(parsed.to_s).to include("&xxe;")
        digest = Timeout.timeout(10) { Canon.digest_xml(xxe) }
        expect(digest).to match(/\A[0-9a-f]{64}\z/)
      end
    end
  end

  describe "XML deep nesting" do
    it "rejects nesting past the XML engine cap with a limit error" do
      deep = HazardAuditFixtures.deep_xml(1200)
      variants = [
        -> { Canon.parse_xml(deep) },
        -> { Canon.format_xml(deep) },
        -> { Canon.digest_xml(deep) },
        -> { Canon::Xml::C14n.canonicalize(deep) },
        -> { Canon::Xml::SaxBuilder.parse(deep) },
        -> { Canon::Comparison.equivalent?(deep, deep.sub("x", "y")) },
        -> {
          Canon::Comparison.equivalent?(deep, deep.sub("x", "y"),
                                        diff_algorithm: :semantic)
        },
      ]
      variants.each do |variant|
        expect { Timeout.timeout(10) { variant.call } }
          .to raise_error(Canon::SizeLimitExceededError) do |error|
            expect(error.limit_type).to eq(:document_depth)
            expect(error.limit).to eq(Canon::Limits::XML_ENGINE_DEPTH)
            expect(error.actual).to be > error.limit
            expect(error.message).to include("CANON_MAX_DEPTH")
          end
      end
    end

    it "rejects depth 300 (past the engine's 256 cap) with the same error" do
      deep = HazardAuditFixtures.deep_xml(300)
      expect { Canon.parse_xml(deep) }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
          expect(error.limit_type).to eq(:document_depth)
          expect(error.limit).to eq(256)
        end
    end

    it "keeps normal documents working and honours a configured lower limit" do
      expect(Canon.format_xml(HazardAuditFixtures.deep_xml(50)))
        .to include("<a>")
      HazardAuditFixtures.with_limits(max_depth: 4) do
        expect(Canon.format_xml(HazardAuditFixtures.deep_xml(4)))
          .to include("<a>")
        expect { Canon.format_xml(HazardAuditFixtures.deep_xml(5)) }
          .to raise_error(Canon::SizeLimitExceededError) do |error|
            expect(error.limit_type).to eq(:document_depth)
            expect(error.actual).to eq(5)
            expect(error.limit).to eq(4)
          end
        expect { Canon.parse_xml(HazardAuditFixtures.deep_xml(5)) }
          .to raise_error(Canon::SizeLimitExceededError)
      end
    end
  end

  describe "YAML anchor/alias expansion bombs" do
    let(:bomb) { HazardAuditFixtures.yaml_alias_bomb(12) }

    def expect_node_limit(seconds = 10, &block)
      expect { Timeout.timeout(seconds, &block) }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
          expect(error.limit_type).to eq(:node_count)
          expect(error.limit).to eq(10_000)
          expect(error.actual).to be > error.limit
        end
    end

    it "rejects the bomb on parse, format and digest" do
      expect_node_limit { Canon.parse_yaml(bomb) }
      expect_node_limit { Canon.format_yaml(bomb) }
      expect_node_limit { Canon.digest_yaml(bomb) }
    end

    it "rejects the bomb on comparison and streaming YAML digest" do
      other = bomb.sub("a0: &a0 [x, x]", "a0: &a0 [x, y]")
      expect_node_limit do
        Canon::Comparison.equivalent?(bomb, other, format: :yaml)
      end
      expect_node_limit do
        Canon::Comparison.equivalent?(bomb, other, format: :yaml,
                                                   diff_algorithm: :semantic)
      end
      expect_node_limit do
        Canon::Digest.digest_io(StringIO.new(bomb), :yaml)
      end
    end

    it "rejects the bomb through the tree digest" do
      Dir.mktmpdir("canon-hazard-tree") do |dir|
        File.write(File.join(dir, "bomb.yaml"), bomb)
        expect { Timeout.timeout(10) { Canon.digest_tree(dir) } }
          .to raise_error(Canon::SizeLimitExceededError) do |error|
            expect(error.limit_type).to eq(:node_count)
          end
      end
    end

    it "allows a bounded alias and honours a configured lower node limit" do
      small = "a: &x [1, 2]\nb: *x\n"
      formatted = Canon.format_yaml(small)
      expect(formatted).to include("a:")
      HazardAuditFixtures.with_limits(max_node_count: 4) do
        expect { Canon.format_yaml(small) }
          .to raise_error(Canon::SizeLimitExceededError) do |error|
            expect(error.limit_type).to eq(:node_count)
            expect(error.limit).to eq(4)
          end
      end
    end

    it "enforces the YAML depth limit" do
      deep = HazardAuditFixtures.deep_yaml(1200)
      expect { Timeout.timeout(10) { Canon.parse_yaml(deep) } }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
          expect(error.limit_type).to eq(:document_depth)
          expect(error.limit).to eq(Canon::Limits::YAML_ENGINE_DEPTH)
        end
      expect { Timeout.timeout(10) { Canon.format_yaml(deep) } }
        .to raise_error(Canon::SizeLimitExceededError)
      expect { Canon.parse_yaml(HazardAuditFixtures.deep_yaml(50)) }
        .not_to raise_error
    end

    it "normalizes the Psych backend stack overflow to a depth limit error" do
      error = SystemStackError.new("stack level too deep")
      expect { Canon::Limits.raise_for_yaml_depth_error!(error, format: :yaml) }
        .to raise_error(Canon::SizeLimitExceededError) do |raised|
          expect(raised.limit_type).to eq(:document_depth)
          expect(raised.limit).to eq(1000)
        end
    end
  end

  describe "JSON deep nesting" do
    it "rejects nesting past 999 containers on every entry point" do
      deep = HazardAuditFixtures.deep_json(1200)
      expect { Timeout.timeout(10) { Canon.parse_json(deep) } }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
          expect(error.limit_type).to eq(:document_depth)
          expect(error.limit).to eq(Canon::Limits::JSON_ENGINE_DEPTH)
          expect(error.actual).to be > error.limit
        end
      expect { Canon.format_json(deep) }
        .to raise_error(Canon::SizeLimitExceededError)
      expect { Canon.digest_json(deep) }
        .to raise_error(Canon::SizeLimitExceededError)
      other = HazardAuditFixtures.deep_json(1200, "2")
      expect { Canon::Comparison.equivalent?(deep, other, format: :json) }
        .to raise_error(Canon::SizeLimitExceededError)
      expect do
        Canon::Comparison.equivalent?(deep, other,
                                      format: :json, diff_algorithm: :semantic)
      end.to raise_error(Canon::SizeLimitExceededError)
    end

    it "accepts the engine boundary depth and ignores brackets inside strings" do
      expect { Canon.parse_json(HazardAuditFixtures.deep_json(999)) }
        .not_to raise_error
      bracketed = %({"s":"#{'[' * 2000}"})
      formatted = Canon.format_json(bracketed)
      expect(JSON.parse(formatted)["s"].length).to eq(2000)
    end

    it "honours a configured lower depth limit" do
      HazardAuditFixtures.with_limits(max_depth: 4) do
        expect(Canon.format_json(HazardAuditFixtures.deep_json(4)))
          .to include("[")
        expect { Canon.format_json(HazardAuditFixtures.deep_json(5)) }
          .to raise_error(Canon::SizeLimitExceededError) do |error|
            expect(error.limit_type).to eq(:document_depth)
            expect(error.actual).to eq(5)
            expect(error.limit).to eq(4)
          end
      end
    end
  end

  describe "HTML deep nesting and node limits" do
    it "rejects deeply nested HTML on format, parse and comparison" do
      deep = HazardAuditFixtures.deep_html(1200)
      [
        -> { Canon.format_html(deep) },
        -> { Canon.parse_html(deep) },
        -> {
          Canon::Comparison.equivalent?(deep, deep.sub("x", "y"),
                                        format: :html)
        },
        -> {
          Canon::Comparison.equivalent?(deep, deep.sub("x", "y"),
                                        format: :html,
                                        diff_algorithm: :semantic)
        },
      ].each do |variant|
        expect { Timeout.timeout(10) { variant.call } }
          .to raise_error(Canon::SizeLimitExceededError) do |error|
            expect(error.limit_type).to eq(:document_depth)
            expect(error.limit).to eq(1000)
          end
      end
    end

    it "does not reject flat markup or optional-end elements" do
      flat = "<html><body>#{'<div>x</div>' * 1100}</body></html>"
      expect { Timeout.timeout(20) { Canon.format_html(flat) } }
        .not_to raise_error
      paragraphs = "<html><body>#{'<p>a' * 1100}</body></html>"
      expect { Timeout.timeout(20) { Canon.format_html(paragraphs) } }
        .not_to raise_error
    end

    it "honours a configured depth limit and node count on HTML" do
      HazardAuditFixtures.with_limits(max_depth: 4) do
        expect(Canon.format_html("<div><div><div><div>x</div></div></div></div>"))
          .to include("<div>")
        expect do
          Canon.format_html("<div><div><div><div><div>x</div></div></div></div></div>")
        end.to raise_error(Canon::SizeLimitExceededError) do |error|
          expect(error.limit_type).to eq(:document_depth)
        end
      end
      HazardAuditFixtures.with_limits(max_node_count: 4) do
        doc = "<html><body><p>a</p><p>b</p><p>c</p></body></html>"
        expect { Canon.format_html(doc) }
          .to raise_error(Canon::SizeLimitExceededError) do |error|
            expect(error.limit_type).to eq(:node_count)
            expect(error.limit).to eq(4)
          end
        expect { Canon.parse_html(doc) }
          .to raise_error(Canon::SizeLimitExceededError) do |error|
            expect(error.limit_type).to eq(:node_count)
          end
      end
    end
  end

  describe "comparison node-count guards (DOM and semantic)" do
    def expect_node_limit(&block)
      expect(&block).to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:node_count)
        expect(error.limit).to eq(5)
      end
    end

    it "guards both algorithms for XML, JSON, YAML and HTML" do
      HazardAuditFixtures.with_limits(max_node_count: 5) do
        xml_a = "<r><a>1</a><b/><c/><d/></r>"
        xml_b = "<r><a>2</a><b/><c/><d/></r>"
        expect_node_limit do
          Canon::Comparison.equivalent?(xml_a, xml_b, format: :xml)
        end
        expect_node_limit do
          Canon::Comparison.equivalent?(xml_a, xml_b, format: :xml,
                                                      diff_algorithm: :semantic)
        end

        json_a = '{"a":1,"b":2,"c":[1,2,3]}'
        json_b = '{"a":1,"b":2,"c":[1,2,4]}'
        expect_node_limit do
          Canon::Comparison.equivalent?(json_a, json_b, format: :json)
        end
        expect_node_limit do
          Canon::Comparison.equivalent?(json_a, json_b, format: :json,
                                                        diff_algorithm: :semantic)
        end

        yaml_a = "a: 1\nb: 2\nc: [1, 2, 3]\n"
        yaml_b = "a: 1\nb: 2\nc: [1, 2, 4]\n"
        expect_node_limit do
          Canon::Comparison.equivalent?(yaml_a, yaml_b, format: :yaml)
        end
        expect_node_limit do
          Canon::Comparison.equivalent?(yaml_a, yaml_b, format: :yaml,
                                                        diff_algorithm: :semantic)
        end

        html_a = "<html><body><p>a</p><p>b</p><p>c</p></body></html>"
        html_b = "<html><body><p>a</p><p>b</p><p>d</p></body></html>"
        expect_node_limit do
          Canon::Comparison.equivalent?(html_a, html_b, format: :html)
        end
        expect_node_limit do
          Canon::Comparison.equivalent?(html_a, html_b, format: :html,
                                                        diff_algorithm: :semantic)
        end
      end
    end
  end

  describe "oversized documents (max_file_size)" do
    it "rejects inputs past the configured byte limit on every format" do
      HazardAuditFixtures.with_limits(max_file_size: 100) do
        xml = "<root>#{'x' * 200}</root>"
        json = %({"s":"#{'x' * 200}"})
        yaml = "s: #{'x' * 200}\n"
        html = "<html><body><p>#{'x' * 200}</p></body></html>"

        [
          -> { Canon.format_xml(xml) },
          -> { Canon.parse_xml(xml) },
          -> { Canon.digest_xml(xml) },
          -> {
            Canon::Comparison.equivalent?(xml, xml.sub("x", "y"),
                                          format: :xml)
          },
          -> { Canon.format_json(json) },
          -> { Canon.parse_json(json) },
          -> { Canon.digest_json(json) },
          -> { Canon.format_yaml(yaml) },
          -> { Canon.parse_yaml(yaml) },
          -> { Canon.digest_yaml(yaml) },
          -> { Canon.format_html(html) },
          -> { Canon.parse_html(html) },
          -> { Canon.digest_html(html) },
        ].each do |variant|
          expect { variant.call }
            .to raise_error(Canon::SizeLimitExceededError) do |error|
              expect(error.limit_type).to eq(:file_size)
              expect(error.limit).to eq(100)
              expect(error.actual).to be > 100
            end
        end
      end
    end

    it "keeps small documents under the limit" do
      HazardAuditFixtures.with_limits(max_file_size: 100) do
        expect(Canon.format_xml("<r><a>1</a></r>")).to include("<r>")
        expect(Canon.format_json(%({"a":1}))).to include('"a"')
        expect(Canon.format_yaml("a: 1\n")).to include("a: 1")
        expect(Canon.format_html("<html><body><p>x</p></body></html>"))
          .to include("<p>")
      end
    end
  end

  describe "huge diff output (max_diff_lines)" do
    it "truncates rendered diffs on the by-line and by-object paths" do
      HazardAuditFixtures.with_limits(max_diff_lines: 5) do
        html_a = <<~HTML
          <html><body>
          #{(1..20).map { |i| "<p>a#{i}</p>" }.join("\n")}
          </body></html>
        HTML
        html_b = <<~HTML
          <html><body>
          #{(1..20).map { |i| "<p>b#{i}</p>" }.join("\n")}
          </body></html>
        HTML
        result = Canon::Comparison.equivalent?(html_a, html_b,
                                               format: :html, verbose: true)
        formatter = Canon::DiffFormatter.new(use_color: false, mode: :by_line,
                                             context_lines: 1)
        output = formatter.format(result, :html, doc1: html_a, doc2: html_b)
        expect(output).to include("... Output truncated at 5 lines ...")
        expect(output).to include("CANON_MAX_DIFF_LINES")
        expect(output.lines.size).to be < 30

        xml_a = "<r>#{'<x>a</x>' * 20}</r>"
        xml_b = "<r>#{'<x>b</x>' * 20}</r>"
        result = Canon::Comparison.equivalent?(xml_a, xml_b,
                                               format: :xml, verbose: true)
        formatter = Canon::DiffFormatter.new(use_color: false,
                                             mode: :by_object)
        output = formatter.format(result, :xml, doc1: xml_a, doc2: xml_b)
        expect(output).to include("... Output truncated at 5 lines ...")
      end
    end
  end

  describe "streaming digest limits" do
    it "bounds deep XML and JSON on the streaming lanes" do
      deep_xml = HazardAuditFixtures.deep_xml(300)
      expect { Canon::Digest.digest_io(StringIO.new(deep_xml), :xml) }
        .to raise_error(Canon::ValidationError, /nesting too deep/)
      deep_json = HazardAuditFixtures.deep_json(1001)
      expect { Canon::Digest.digest_io(StringIO.new(deep_json), :json) }
        .to raise_error(Canon::ValidationError)
      expect { Canon::Digest.canonicalize_io(StringIO.new(deep_json), +"", format: :json) }
        .to raise_error(Canon::ValidationError)
    end

    it "keeps normal streaming digests working and tree digests deterministic" do
      xml = "<root><a>1</a></root>"
      expect(Canon::Digest.digest_io(StringIO.new(xml), :xml))
        .to eq(Canon.digest_xml(xml))
      Dir.mktmpdir("canon-hazard-digest") do |dir|
        File.write(File.join(dir, "a.xml"), xml)
        File.write(File.join(dir, "b.json"), %({"b":1,"a":2}))
        digest = Canon.digest_tree(dir)
        expect(digest).to match(/\A[0-9a-f]{64}\z/)
        expect(Canon.digest_tree(dir)).to eq(digest)
      end
    end
  end

  describe "CBOR and RDFC hazard limits" do
    it "enforces the CBOR depth limit on parse and canonical form" do
      deep = ("\x81".b * (Canon::Cbor::MAX_DEPTH + 1)) + "\x00".b
      expect { Canon::Cbor.parse(deep) }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
          expect(error.limit_type).to eq(:cbor_depth)
          expect(error.limit).to eq(Canon::Cbor::MAX_DEPTH)
        end
      expect { Canon::Cbor.canonical_form(deep) }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
          expect(error.limit_type).to eq(:cbor_depth)
        end
    end

    it "pins the RDFC hazard constants and canonicalizes a normal dataset" do
      expect(Canon::Rdfc::MAX_QUADS).to eq(1_000_000)
      expect(Canon::Rdfc::MAX_RECURSION_DEPTH).to eq(512)
      expect(Canon.rdfc_canonicalize("<urn:s> <urn:p> <urn:o> .\n"))
        .to eq("<urn:s> <urn:p> <urn:o> .\n")
    end
  end

  describe "configuration and normal documents" do
    it "exposes max_depth with the documented default" do
      expect(Canon::Limits::MAX_DEPTH).to eq(1000)
      expect(Canon::Limits::XML_ENGINE_DEPTH).to eq(256)
      expect(Canon::Limits::JSON_ENGINE_DEPTH).to eq(999)
      expect(Canon::Limits::YAML_ENGINE_DEPTH).to eq(1000)
      expect(Canon::Limits::MAX_ENTITY_AMPLIFICATION).to eq(10)
      expect(Canon::Config.instance.xml.diff.max_depth).to eq(1000)
      expect(Canon::Config.instance.json.diff.max_depth).to eq(1000)
    end

    it "keeps ordinary documents canonicalizing on every format" do
      expect(Canon.format_xml("<root><a>1</a></root>"))
        .to include("<a>1</a>")
      expect(Canon::Xml::C14n.canonicalize("<root><a>1</a></root>"))
        .to eq("<root><a>1</a></root>")
      expect(Canon.format_json(%({"b":1,"a":2}))).to include('"a"')
      expect(Canon.format_yaml("b: 2\na: 1\n")).to eq("---\na: 1\nb: 2\n")
      expect(Canon.format_html("<html><body><p>x</p></body></html>"))
        .to include("<p>x</p>")
      expect(Canon::Comparison.equivalent?("<r><a>1</a></r>",
                                           "<r><a>1</a></r>")).to be(true)
      expect(Canon::Comparison.equivalent?(%({"a":1}), %({"a":1}),
                                           format: :json)).to be(true)
      expect(Canon::Comparison.equivalent?("a: 1\n", "a: 1\n",
                                           format: :yaml)).to be(true)
    end
  end
end
