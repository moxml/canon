# frozen_string_literal: true

require "spec_helper"
require "stringio"

# Differential parity for the automatic native fast paths
# (moxml/canon#538): the default `native: :auto` lane must produce the
# same results as the explicit pure-Ruby `native: false` lane, and the
# capability surface must describe both extension states consistently.
RSpec.describe "Canon::Native automatic fast paths" do
  let(:native) { Canon::Native }

  def string_io(text)
    StringIO.new(text)
  end

  def semantic_shape(left, right, **options)
    result = Canon::Comparison.equivalent?(
      left, right,
      { format: :xml, diff_algorithm: :semantic, verbose: true, **options }
    )
    {
      equivalent: result.equivalent?,
      differences: result.differences.map do |diff|
        [diff.path, diff.dimension.to_s, diff.reason,
         diff.normative?, diff.serialized_before, diff.serialized_after]
      end,
      operations: result.operations.map do |operation|
        [operation.type.to_s, operation[:path], operation[:changes]]
      end,
      statistics: result.match_options[:tree_diff_statistics],
    }
  end

  def cbor_diff_shape(result)
    result.differences.map do |diff|
      [diff.path, diff.kind, diff.message, diff.value_a, diff.value_b]
    end
  end

  describe "capabilities" do
    it "reports a consistent capability shape in both extension states" do
      caps = native.capabilities
      expect(caps).to be_frozen
      expect(caps[:available]).to eq(native.available?)
      expect(caps.keys).to eq(%i[available version operations automatic])
      expect(caps[:operations].keys).to eq(
        %i[canonicalization xml_c14n streaming jcs cbor rdfc jsonld toml
           multidoc semantic_diff merge patch],
      )
      expect(caps[:operations]).to be_frozen
      if native.available?
        expect(caps[:version]).to match(/\A\d+\.\d+\.\d+\z/)
      else
        expect(caps[:version]).to be_nil
      end
    end

    it "lists the native operations and automatic paths" do
      caps = native.capabilities
      if native.available?
        expect(caps[:operations][:jcs]).to be(true)
        expect(caps[:operations][:jsonld]).to be(true)
        expect(caps[:operations][:toml]).to be(true)
        expect(caps[:operations][:canonicalization])
          .to include(:xml, :json, :yaml, :html, :toml)
        expect(caps[:operations][:xml_c14n]).to eq(%i[exclusive subset])
        expect(caps[:operations][:multidoc]).to eq(%i[yaml jsonl])
        expect(caps[:operations][:merge])
          .to include(:json, :yaml, :toml, :xml, :html)
        expect(caps[:automatic]).to include(
          :jcs, :jsonl, :cbor, :rdfc, :jsonld, :toml, :yaml_multidoc,
          :xml_streaming, :xml_excl_c14n, :semantic_diff, :merge
        )
      else
        expect(caps[:operations].values).to eq(
          [[], [], [], false, false, false, false, false, [], [], [], []],
        )
        expect(caps[:automatic]).to eq([])
      end
    end
  end

  describe "JCS and JSON Lines" do
    let(:jsonl) do
      "{\"b\":1,\"a\":2}\n{\"z\":[1,2],\"y\":true}\n"
    end

    it "matches pure Ruby under native: :auto" do
      json = '{"b":[3,2,1],"a":{"x":"é"}}'
      expect(Canon::Json::JCS.canonicalize(json))
        .to eq(Canon::Json::JCS.canonicalize(json, native: false))
      if native.available?
        expect(Canon::Json::JCS.canonicalize(json))
          .to eq(Canon::Json::JCS.canonicalize(json, native: true))
      end
    end

    it "routes JSON Lines records through the selected JCS lane" do
      expect(Canon::Multidoc::Jsonl.canonical_form(jsonl))
        .to eq(Canon::Multidoc::Jsonl.canonical_form(jsonl, native: false))
      expect(Canon::Multidoc::Jsonl.canonical_digest(jsonl))
        .to eq(Canon::Multidoc::Jsonl.canonical_digest(jsonl, native: false))
      expect(Canon::Multidoc::Jsonl.digests(jsonl))
        .to eq(Canon::Multidoc::Jsonl.digests(jsonl, native: false))
      expect(Canon::Multidoc::Jsonl.equivalent?(jsonl, jsonl, sorted: true))
        .to be(true)
      out = +""
      Canon::Multidoc::Jsonl.canonicalize_io(string_io(jsonl), out)
      pure_out = +""
      Canon::Multidoc::Jsonl.canonicalize_io(string_io(jsonl), pure_out,
                                             native: false)
      expect(out).to eq(pure_out)
      expect(Canon::Multidoc::Jsonl.digest_io(string_io(jsonl)))
        .to eq(Canon::Multidoc::Jsonl.digest_io(string_io(jsonl),
                                                native: false))
      if native.available?
        expect(Canon::Multidoc::Jsonl.canonical_form(jsonl, native: true))
          .to eq(Canon::Multidoc::Jsonl.canonical_form(jsonl, native: false))
      else
        expect do
          Canon::Multidoc::Jsonl.canonical_form(jsonl, native: true)
        end.to raise_error(Canon::Native::NotBuiltError)
      end
    end

    it "keeps JCS refusals identical under automatic routing" do
      invalid = '{"a":1,"a":2}'
      expect do
        Canon::Json::JCS.canonicalize(invalid)
      end.to raise_error(Canon::Json::JCS::Error, /duplicate key/)
      expect do
        Canon::Multidoc::Jsonl.canonical_form("not json\n")
      end.to raise_error(Canon::JsonlParseError)
    end
  end

  describe "CBOR and RDFC" do
    let(:cbor_input) { "\xbf\x61b\x02\x61a\x01\xff".b }
    let(:cbor_a) { "\xa2\x61a\x01\x61b\x02".b }
    let(:cbor_b) { "\xa2\x61b\x02\x61a\x01".b }
    let(:nquads) do
      "_:b1 <http://example.org/p> _:b2 .\n" \
        "_:b2 <http://example.org/p> _:b1 .\n" \
        "<http://example.org/s> <http://example.org/p> \"v\" .\n"
    end

    it "matches pure Ruby for CBOR entry points" do
      expect(Canon::Cbor.canonical_form(cbor_input))
        .to eq(Canon::Cbor.canonical_form(cbor_input, native: false))
      expect(Canon::Cbor.canonical_digest(cbor_input))
        .to eq(Canon::Cbor.canonical_digest(cbor_input, native: false))
      expect(Canon::Cbor.equivalent?(cbor_a, cbor_b)).to be(true)
      expect(Canon::Cbor.equivalent?(cbor_a, cbor_b, native: false))
        .to be(true)
      auto_diff = Canon::Cbor.diff(cbor_a, "\xa1\x61a\x01".b)
      pure_diff = Canon::Cbor.diff(cbor_a, "\xa1\x61a\x01".b,
                                   native: false)
      expect(auto_diff.equivalent?).to eq(pure_diff.equivalent?)
      expect(auto_diff.equivalent?).to be(false)
      expect(cbor_diff_shape(auto_diff)).to eq(cbor_diff_shape(pure_diff))
      if native.available?
        expect(Canon::Cbor.canonical_form(cbor_input, native: true))
          .to eq(Canon::Cbor.canonical_form(cbor_input, native: false))
        expect(Canon::Cbor.canonical_digest(cbor_input, native: true))
          .to eq(Canon::Cbor.canonical_digest(cbor_input, native: false))
      end
    end

    it "matches pure Ruby for RDFC entry points" do
      expect(Canon::Rdfc.canonicalize(nquads))
        .to eq(Canon::Rdfc.canonicalize(nquads, native: false))
      expect(Canon::Rdfc.canonical_digest(nquads))
        .to eq(Canon::Rdfc.canonical_digest(nquads, native: false))
      expect(Canon::Rdfc.equivalent?(nquads, nquads)).to be(true)
      expect(Canon::Rdfc.equivalent?(nquads, nquads, native: false))
        .to be(true)
      expect(Canon::Rdfc.diff(nquads, nquads))
        .to eq(Canon::Rdfc.diff(nquads, nquads, native: false))
      if native.available?
        expect(Canon::Rdfc.canonicalize(nquads, native: true))
          .to eq(Canon::Rdfc.canonicalize(nquads, native: false))
        expect(Canon::Rdfc.canonical_digest(nquads, native: true))
          .to eq(Canon::Rdfc.canonical_digest(nquads, native: false))
      end
    end
  end

  describe "streaming, semantic diff and merge" do
    let(:xml) { "<root b=\"2\" a=\"1\"><item>café</item></root>" }

    it "matches pure Ruby for streaming XML digest and canonical bytes" do
      expect(Canon::Digest.digest_io(string_io(xml), :xml))
        .to eq(Canon::Digest.digest_io(string_io(xml), :xml, native: false))
      auto_out = +""
      pure_out = +""
      Canon::Digest.canonicalize_io(string_io(xml), auto_out, format: :xml)
      Canon::Digest.canonicalize_io(string_io(xml), pure_out,
                                    format: :xml, native: false)
      expect(auto_out).to eq(pure_out)
      if native.available?
        expect(Canon::Digest.digest_io(string_io(xml), :xml, native: true))
          .to eq(Canon::Digest.digest_io(string_io(xml), :xml, native: false))
      end
    end

    it "matches pure Ruby for semantic diff automatic routing" do
      left = "<root><item>old</item><keep>same</keep></root>"
      right = "<root><item>new</item><keep>same</keep></root>"
      pure = semantic_shape(left, right, native: false)
      expect(semantic_shape(left, right)).to eq(pure)
      if native.available?
        expect(semantic_shape(left, right, native: true)).to eq(pure)
      end
    end

    it "matches pure Ruby for merge automatic routing" do
      base = '{"a":1,"b":2}'
      ours = '{"a":10,"b":2}'
      theirs = '{"a":1,"b":20}'
      pure = Canon::Merge.merge(base, ours, theirs, format: :json,
                                                    native: false)
      auto = Canon::Merge.merge(base, ours, theirs, format: :json)
      expect(auto.merged).to eq(pure.merged)
      expect(auto.conflicts).to eq(pure.conflicts)
      expect(auto.clean?).to eq(pure.clean?)
      if native.available?
        forced = Canon::Merge.merge(base, ours, theirs, format: :json,
                                                        native: true)
        expect(forced.merged).to eq(pure.merged)
        expect(forced.conflicts).to eq(pure.conflicts)
      end
    end

    it "matches pure Ruby for XML and HTML merge automatic routing" do
      xml_base = '<doc><item xml:id="a" x="1">t</item></doc>'
      xml_ours = '<doc><item xml:id="a" x="2">t</item></doc>'
      xml_theirs = '<doc><item xml:id="a" x="3">t</item></doc>'
      xml_pure = Canon::Merge.merge(xml_base, xml_ours, xml_theirs,
                                    format: :xml, native: false)
      expect(Canon::Merge.merge(xml_base, xml_ours, xml_theirs,
                                format: :xml).report).to eq(xml_pure.report)
      if native.available?
        expect(Canon::Merge.merge(xml_base, xml_ours, xml_theirs,
                                  format: :xml, native: true).report)
          .to eq(xml_pure.report)
        expect(Canon::Merge.merge(xml_base, xml_ours, xml_theirs,
                                  format: :xml, identity_attribute: "xml:id",
                                  native: true).report)
          .to eq(xml_pure.report)
      end

      html_base = '<div><p id="a">one</p><p id="b">two</p></div>'
      html_ours = '<div><p id="a" class="lead">one</p><p id="b">two</p></div>'
      html_theirs = '<div><p id="a">one</p><p id="b">TWO</p></div>'
      html_pure = Canon::Merge.merge(html_base, html_ours, html_theirs,
                                     format: :html, native: false)
      expect(Canon::Merge.merge(html_base, html_ours, html_theirs,
                                format: :html).report).to eq(html_pure.report)
    end

    it "matches pure Ruby for TOML merge automatic routing" do
      toml_base = "a = 1\nb = 2\n"
      toml_ours = "a = 9\nb = 2\n"
      toml_theirs = "a = 1\nb = 8\n"
      if native.available?
        auto = Canon::Merge.merge(toml_base, toml_ours, toml_theirs,
                                  format: :toml)
        expect(auto.merged).to eq("a = 9\nb = 8\n")
        forced = Canon::Merge.merge(toml_base, toml_ours, toml_theirs,
                                    format: :toml, native: true)
        expect(forced.report).to eq(auto.report)
        if Canon::Toml.available?
          pure_toml = Canon::Merge.merge(toml_base, toml_ours, toml_theirs,
                                         format: :toml, native: false)
          expect(auto.report).to eq(pure_toml.report)
        end
      elsif Canon::Toml.available?
        pure_toml = Canon::Merge.merge(toml_base, toml_ours, toml_theirs,
                                       format: :toml, native: false)
        expect(Canon::Merge.merge(toml_base, toml_ours, toml_theirs,
                                  format: :toml).report)
          .to eq(pure_toml.report)
      else
        expect do
          Canon::Merge.merge(toml_base, toml_ours, toml_theirs, format: :toml)
        end.to raise_error(Canon::TomlUnavailableError)
      end
    end
  end

  describe "XML exclusive C14N and subset routing" do
    let(:xml) { %(<r xmlns:a="urn:a" xmlns:b="urn:b"><a:x>1</a:x></r>) }

    it "matches pure Ruby for exclusive C14N under native: :auto" do
      pure = Canon::Xml::ExclusiveC14n.canonicalize(xml, native: false)
      expect(Canon::Xml::ExclusiveC14n.canonicalize(xml)).to eq(pure)
      if native.available?
        expect(Canon::Xml::ExclusiveC14n.canonicalize(xml, native: true))
          .to eq(pure)
        expect(native.xml_excl_c14n(xml)).to eq(pure)
      else
        expect { Canon::Xml::ExclusiveC14n.canonicalize(xml, native: true) }
          .to raise_error(Canon::Native::NotBuiltError)
      end
    end

    it "matches pure Ruby for C14N node-set subsets" do
      source = "<root><a>1</a><b>2</b></root>"
      pure = Canon::Xml::C14n.canonicalize_subset(source, "//b",
                                                  native: false)
      expect(pure).to eq("<b>2</b>")
      expect(Canon::Xml::C14n.canonicalize_subset(source, "//b")).to eq(pure)
      if native.available?
        expect(Canon::Xml::C14n.canonicalize_subset(source, "//b",
                                                    native: true)).to eq(pure)
        expect(native.xml_c14n_subset(source, "//b")).to eq(pure)
      else
        expect do
          Canon::Xml::C14n.canonicalize_subset(source, "//b", native: true)
        end.to raise_error(Canon::Native::NotBuiltError)
      end
    end
  end

  describe "JSON-LD, TOML and multi-document routing" do
    let(:jsonld) do
      '{"@context":{"ex":"http://example.org/"},' \
        '"@id":"http://example.org/a","ex:name":"Alice"}'
    end
    let(:toml) { "b = 2\na = 1\n" }
    let(:yaml_stream) { "b: 2\na: 1\n---\nd: 4\nc: 3\n" }
    let(:jsonl) { "{\"b\":1,\"a\":2}\n[3, 2]\n" }

    it "matches pure Ruby for JSON-LD automatic routing" do
      pure = Canon::Jsonld.canonical_rdf(jsonld, native: false)
      expect(Canon::Jsonld.canonical_rdf(jsonld)).to eq(pure)
      expect(Canon::Jsonld.canonical_digest(jsonld))
        .to eq(Canon::Jsonld.canonical_digest(jsonld, native: false))
      expect(Canon::Jsonld.equivalent?(jsonld, jsonld)).to be(true)
      expect(Canon::Jsonld.equivalent?(jsonld, jsonld, native: false))
        .to be(true)

      # Non-default options take the pure lane, even under native: :auto.
      relative = '{"@id":"rel","http://example.org/p":"v"}'
      with_base = Canon::Jsonld.canonical_rdf(
        relative, base: "http://example.org/doc", native: false
      )
      expect(Canon::Jsonld.canonical_rdf(
               relative, base: "http://example.org/doc"
             )).to eq(with_base)

      if native.available?
        expect(Canon::Jsonld.canonical_rdf(jsonld, native: true)).to eq(pure)
        expect do
          Canon::Jsonld.canonical_rdf(jsonld, base: "http://example.org/x",
                                              native: true)
        end.to raise_error(Canon::Error, /non-default JSON-LD options/)
      else
        expect { Canon::Jsonld.canonical_rdf(jsonld, native: true) }
          .to raise_error(Canon::Native::NotBuiltError)
      end
    end

    it "matches pure Ruby for TOML automatic routing" do
      if native.available?
        expected = native.toml_canonical_form(toml)
        expect(expected).to eq("a = 1\nb = 2\n")
        expect(Canon::Toml.canonical_form(toml)).to eq(expected)
        expect(Canon::Toml.canonical_form(toml, native: true)).to eq(expected)
        expect(Canon::Toml.canonical_digest(toml))
          .to eq(native.toml_canonical_digest(toml))
        expect(Canon::Toml.equivalent?("a = { x = 1 }\n", "[a]\nx = 1\n"))
          .to be(true)
        if Canon::Toml.available?
          expect(Canon::Toml.canonical_form(toml, native: false))
            .to eq(expected)
          expect(Canon::Toml.equivalent?("a = 1\n", "a = 1.0\n",
                                         native: false)).to be(false)
        end
      elsif Canon::Toml.available?
        expect(Canon::Toml.canonical_form(toml)).to eq("a = 1\nb = 2\n")
      end
      unless native.available?
        expect { Canon::Toml.canonical_form(toml, native: true) }
          .to raise_error(Canon::Native::NotBuiltError)
      end
    end

    it "matches pure Ruby for YAML multi-document automatic routing" do
      pure = Canon::Multidoc::Yaml.canonical_form(yaml_stream, native: false)
      expect(pure).to eq("---\na: 1\nb: 2\n---\nc: 3\nd: 4\n")
      expect(Canon::Multidoc::Yaml.canonical_form(yaml_stream)).to eq(pure)
      expect(Canon::Multidoc::Yaml.canonical_digest(yaml_stream))
        .to eq(Canon::Multidoc::Yaml.canonical_digest(yaml_stream,
                                                      native: false))
      expect(Canon::Multidoc::Yaml.digests(yaml_stream))
        .to eq(Canon::Multidoc::Yaml.digests(yaml_stream, native: false))
      expect(Canon::Multidoc::Yaml.equivalent?(yaml_stream, yaml_stream))
        .to be(true)
      if native.available?
        expect(Canon::Multidoc::Yaml.canonical_form(yaml_stream,
                                                    native: true)).to eq(pure)
      else
        expect do
          Canon::Multidoc::Yaml.canonical_form(yaml_stream, native: true)
        end.to raise_error(Canon::Native::NotBuiltError)
      end
    end

    it "matches pure Ruby for JSON Lines whole-stream automatic routing" do
      pure = Canon::Multidoc::Jsonl.canonical_form(jsonl, native: false)
      expect(pure).to eq("{\"a\":2,\"b\":1}\n[3,2]\n")
      expect(Canon::Multidoc::Jsonl.canonical_form(jsonl)).to eq(pure)
      expect(Canon::Multidoc::Jsonl.canonical_digest(jsonl))
        .to eq(Canon::Multidoc::Jsonl.canonical_digest(jsonl, native: false))
      expect(Canon::Multidoc::Jsonl.digests(jsonl))
        .to eq(Canon::Multidoc::Jsonl.digests(jsonl, native: false))
      expect(Canon::Multidoc::Jsonl.digests("2\n1\n", sorted: true))
        .to eq(Canon::Multidoc::Jsonl.digests("2\n1\n", sorted: true,
                                                        native: false))
      expect(Canon::Multidoc::Jsonl.equivalent?("1\n2\n", "2\n1\n",
                                                sorted: true)).to be(true)
      if native.available?
        expect(Canon::Multidoc::Jsonl.canonical_form(jsonl, native: true))
          .to eq(pure)
        expect(Canon::Multidoc::Jsonl.equivalent?(jsonl, jsonl,
                                                  native: true)).to be(true)
      else
        expect { Canon::Multidoc::Jsonl.canonical_form(jsonl, native: true) }
          .to raise_error(Canon::Native::NotBuiltError)
      end
    end
  end
end
