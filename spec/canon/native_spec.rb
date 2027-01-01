# frozen_string_literal: true

require "spec_helper"
require "digest"
require "json"
require "open3"
require "rbconfig"
require "support/ractor"
require "tmpdir"

RSpec.describe Canon::Native do
  before do
    skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless described_class.available?
  end

  describe "module surface" do
    it "is autoloaded through Canon and reports itself available" do
      expect(described_class).to be_a(Module)
      expect(described_class.available?).to be(true)
      expect(described_class.version).to match(/\A\d+\.\d+\.\d+\z/)
    end

    it "defines the documented native entry points" do
      entry_points = %i[
        canonical_form canonical_bytes canonical_digest ruby_canonical_form
        ruby_canonical_digest jcs_canonicalize equivalent diff
        semantic_diff semantic_diff_options semantic_equivalent
        patch_generate patch_apply merge_patch merge_patch_generate merge
        cbor_canonical_form cbor_canonical_digest cbor_equivalent cbor_diff
        rdfc_canonicalize rdfc_canonical_digest rdfc_equivalent rdfc_diff
        xml_excl_c14n xml_c14n_subset
        toml_canonical_form toml_canonical_digest toml_equivalent toml_diff
        jsonld_canonical_rdf jsonld_canonical_digest jsonld_equivalent
        yaml_multidoc_canonical_form yaml_multidoc_canonical_digest
        yaml_multidoc_digests yaml_multidoc_equivalent
        jsonl_canonical_form jsonl_canonical_digest jsonl_digests
        jsonl_equivalent
        enabled? capabilities
      ]
      expect(described_class.methods).to include(*entry_points)
      expect(described_class::DigestStream).to be_a(Class)
      expect(described_class::CanonicalStream).to be_a(Class)
    end

    it "resolves the native option like the other engine switches" do
      expect(described_class.enabled?(:auto)).to be(true)
      expect(described_class.enabled?(true)).to be(true)
      expect(described_class.enabled?(false)).to be(false)
      expect { described_class.enabled?(:sometimes) }
        .to raise_error(Canon::Error, /Unsupported native option/)
    end

    it "defines a named error class" do
      expect(described_class::NotBuiltError.ancestors)
        .to include(StandardError)
    end

    # rubocop:disable-next RSpec/ExampleLength
    it "loads without the extension, keeps pure-Ruby APIs working, and raises NotBuiltError with build instructions" do
      lib = File.expand_path("../../lib", __dir__)
      script = <<~'RUBY'
        require "canon"
        abort "expected unavailable" unless Canon::Native.available? == false
        caps = Canon::Native.capabilities
        abort "bad unavailable capabilities" unless caps[:available] == false && caps[:version].nil? && caps[:automatic] == [] && caps[:operations][:jcs] == false
        abort "enabled? auto should be false" if Canon::Native.enabled?(:auto)
        abort "enabled? true should be true" unless Canon::Native.enabled?(true)
        abort "enabled? false should be false" if Canon::Native.enabled?(false)
        abort "pure-Ruby format broken" unless Canon.format_json('{"b":2,"a":1}') == "{\n  \"a\": 1,\n  \"b\": 2\n}"
        abort "pure-Ruby comparison broken" unless Canon::Comparison.equivalent?("<r/>", "<r></r>")
        begin
          Canon::Native.canonical_form(:xml, "<r/>")
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
          puts "not-built-ok"
        end
        begin
          Canon::Native.semantic_diff(:xml, "<r/>", "<r/>")
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
          puts "semantic-not-built-ok"
        end
        begin
          Canon::Native.cbor_canonical_form("\x00".b)
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
          puts "cbor-not-built-ok"
        end
        begin
          Canon::Native.rdfc_canonicalize("")
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
          puts "rdfc-not-built-ok"
        end
        begin
          Canon::Native.xml_excl_c14n("<r/>")
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
        end
        begin
          Canon::Native.toml_canonical_form("a = 1\n")
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
        end
        begin
          Canon::Native.jsonld_canonical_rdf("{}")
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
        end
        begin
          Canon::Native.yaml_multidoc_canonical_form("")
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
        end
        begin
          Canon::Native.jsonl_canonical_form("")
          abort "expected NotBuiltError"
        rescue Canon::Native::NotBuiltError => e
          abort "missing build hint" unless e.message.include?("rake native:build")
          puts "native-013-not-built-ok"
        end
        require "stringio"
        abort "JCS native leaked" unless Canon::Json::JCS.canonicalize('{"b":1,"a":2}') == '{"a":2,"b":1}'
        begin
          Canon::Json::JCS.canonicalize('{"a":1,"a":2}')
          abort "expected JCS refusal"
        rescue Canon::Json::JCS::Error => e
          abort "JCS refusal changed" unless e.message.include?("duplicate key")
        end
        abort "CBOR pure broken" unless Canon::Cbor.canonical_form("\xbf\x61a\x01\x61b\x02\xff".b) == "\xa2\x61a\x01\x61b\x02".b
        begin
          Canon::Cbor.canonical_form("\x1c".b)
          abort "expected CBOR refusal"
        rescue Canon::CborParseError
          nil
        end
        abort "RDFC pure broken" unless Canon::Rdfc.canonicalize("<urn:s> <urn:p> <urn:o> .\n") == "<urn:s> <urn:p> <urn:o> .\n"
        xml = %(<r b="2" a="1"/>)
        abort "digest_io pure broken" unless Canon::Digest.digest_io(StringIO.new(xml), :xml) == Canon::Digest.digest(xml, :xml)
        out = StringIO.new(+"")
        Canon.canonicalize_io(StringIO.new(xml), out, format: :xml)
        abort "canonicalize_io pure broken" unless out.string == %(<r a="1" b="2"></r>)
        begin
          Canon::Json::JCS.canonicalize("{}", native: true)
          abort "expected NotBuiltError from JCS native: true"
        rescue Canon::Native::NotBuiltError
          nil
        end
        begin
          Canon::Cbor.canonical_form("\x00".b, native: true)
          abort "expected NotBuiltError from CBOR native: true"
        rescue Canon::Native::NotBuiltError
          nil
        end
        begin
          Canon::Rdfc.canonicalize("", native: true)
          abort "expected NotBuiltError from RDFC native: true"
        rescue Canon::Native::NotBuiltError
          nil
        end
        begin
          Canon::Digest.digest_io(StringIO.new(xml), :xml, native: true)
          abort "expected NotBuiltError from digest_io native: true"
        rescue Canon::Native::NotBuiltError
          nil
        end
        begin
          Canon::Comparison.equivalent?("<r><a>1</a></r>",
                                        "<r><a>2</a></r>",
                                        format: :xml,
                                        diff_algorithm: :semantic,
                                        native: true)
          abort "expected NotBuiltError from semantic native: true"
        rescue Canon::Native::NotBuiltError
          nil
        end
        abort "EXC C14N pure broken" unless Canon::Xml::ExclusiveC14n.canonicalize(%(<r xmlns:a="urn:a"><a:x/></r>)) == %(<r><a:x xmlns:a="urn:a"></a:x></r>)
        abort "subset pure broken" unless Canon::Xml::C14n.canonicalize_subset("<r><a/></r>", "//a") == "<a></a>"
        abort "JSON-LD pure broken" unless Canon::Jsonld.canonical_rdf(%({"@id":"http://example/s","http://example/p":"v"})) == %(<http://example/s> <http://example/p> "v" .\n)
        abort "YAML multidoc pure broken" unless Canon::Multidoc::Yaml.canonical_form("a: 1\n") == "---\na: 1\n"
        abort "JSONL pure broken" unless Canon::Multidoc::Jsonl.canonical_form(%({"b":1,"a":2}\n)) == %({"a":2,"b":1}\n)
        [
          -> { Canon::Xml::ExclusiveC14n.canonicalize("<r/>", native: true) },
          -> { Canon::Xml::C14n.canonicalize_subset("<r/>", "//r", native: true) },
          -> { Canon::Toml.canonical_form("a = 1\n", native: true) },
          -> { Canon::Jsonld.canonical_rdf("{}", native: true) },
          -> { Canon::Multidoc::Yaml.canonical_form("", native: true) },
          -> { Canon::Multidoc::Jsonl.canonical_form("", native: true) }
        ].each do |call|
          begin
            call.call
            abort "expected NotBuiltError from automatic lane native: true"
          rescue Canon::Native::NotBuiltError
            nil
          end
        end
        puts "fast-paths-absent-ok"
      RUBY
      env = { "CANON_NATIVE_LIB" => File.join(Dir.tmpdir, "missing-canon-native.bundle") }
      out, status = Open3.capture2e(env, RbConfig.ruby, "-I", lib, "-e", script)
      expect(status.success?).to be(true), out
      expect(out).to include("not-built-ok")
      expect(out).to include("semantic-not-built-ok")
      expect(out).to include("cbor-not-built-ok")
      expect(out).to include("rdfc-not-built-ok")
      expect(out).to include("native-013-not-built-ok")
      expect(out).to include("fast-paths-absent-ok")
    end
  end

  describe ".canonical_form" do
    it "canonicalizes XML (C14N 1.1) with sorted attributes and comments dropped by default" do
      xml = %(<root b="2" a="1"><!--c--><child>text &amp; more</child></root>)
      expect(described_class.canonical_form(:xml, xml)).to eq(
        %(<root a="1" b="2"><child>text &amp; more</child></root>),
      )
      with_comments = described_class.canonical_form("xml", xml,
                                                     with_comments: true)
      expect(with_comments).to eq(
        %(<root a="1" b="2"><!--c--><child>text &amp; more</child></root>),
      )
    end

    it "canonicalizes JSON as RFC 8785 JCS" do
      expect(described_class.canonical_form(:json, '{ "b": 2, "a": 1 }'))
        .to eq('{"a":1,"b":2}')
    end

    it "canonicalizes YAML to the key-sorted canonical form" do
      expect(described_class.canonical_form(:yaml, "z: 3\na: 1\n"))
        .to eq("---\na: 1\nz: 3\n")
    end

    it "canonicalizes HTML through the WHATWG engine form" do
      expect(described_class.canonical_form(:html, "<p>hi</p>"))
        .to eq("<html><head></head><body><p>hi</p></body></html>")
    end

    it "refuses the comparison-only string format" do
      expect { described_class.canonical_form(:string, "x") }
        .to raise_error(Canon::Error, /string is a comparison-only format/)
    end
  end

  describe ".canonical_bytes" do
    it "returns the canonical form as binary bytes" do
      xml = %(<root b="2" a="1">café</root>)
      bytes = described_class.canonical_bytes(:xml, xml)
      expect(bytes.encoding).to eq(Encoding::ASCII_8BIT)
      expect(bytes.b).to eq(described_class.canonical_form(:xml, xml).b)
    end
  end

  describe ".canonical_digest" do
    it "returns lowercase SHA-256 hex of the canonical form" do
      expect(described_class.canonical_digest(:xml, %(<r b="2" a="1"/>)))
        .to eq("c26e858d13007de4510422bd23a80bd7fd6bababd661a242586896ab2fae7023")
      expect(described_class.canonical_digest(:json, '{ "b": 2, "a": 1 }'))
        .to eq(Digest::SHA256.hexdigest('{"a":1,"b":2}'))
      expect(described_class.canonical_digest(:yaml, "z: 3\na: 1\n"))
        .to eq(Digest::SHA256.hexdigest("---\na: 1\nz: 3\n"))
    end
  end

  describe ".ruby_canonical_form and .ruby_canonical_digest" do
    it "matches the Ruby canonical formatter and digest for XML, JSON, and YAML" do
      xml = %(<root b="2" a="1"><child>café</child></root>)
      json = '{ "b": 2, "a": 1 }'
      yaml = "z: 3\na: 1\n"

      expect(described_class.ruby_canonical_form(:xml, xml))
        .to eq(Canon::Digest.canonical_form(xml, :xml))
      expect(described_class.ruby_canonical_digest(:xml, xml))
        .to eq(Canon.digest_xml(xml))

      expect(described_class.ruby_canonical_form(:json, json))
        .to eq(Canon.format_json(json))
      expect(described_class.ruby_canonical_digest(:json, json))
        .to eq(Canon.digest_json(json))

      expect(described_class.ruby_canonical_form(:yaml, yaml))
        .to eq(Canon.format_yaml(yaml))
      expect(described_class.ruby_canonical_digest(:yaml, yaml))
        .to eq(Canon.digest_yaml(yaml))
    end
  end

  describe ".jcs_canonicalize" do
    it "matches Canon::Json::JCS.canonicalize and the JSON canonical form" do
      json = %({"b": [1, 2], "a": "é"})
      expect(described_class.jcs_canonicalize(json))
        .to eq(Canon::Json::JCS.canonicalize(json))
      expect(described_class.jcs_canonicalize(json))
        .to eq(described_class.canonical_form(:json, json))
    end
  end

  describe ".equivalent" do
    it "compares documents under the default profile" do
      expect(described_class.equivalent(:xml, %(<r b="2" a="1"/>),
                                        %(<r a="1" b="2"></r>))).to be(true)
      expect(described_class.equivalent(:json, '{"a":1,"b":2}',
                                        '{"b":2,"a":1}')).to be(true)
      expect(described_class.equivalent(:yaml, "a: yes", "a: true")).to be(true)
      expect(described_class.equivalent(:html, "<p>a  b</p>",
                                        "<p>a b</p>")).to be(true)
    end

    it "applies the named profiles" do
      left = %(<root attr="  value  "/>)
      right = %(<root attr="value"/>)
      expect(described_class.equivalent(:xml, left, right)).to be(false)
      expect(described_class.equivalent(:xml, left, right,
                                        profile: :spec_friendly)).to be(true)
      expect(described_class.equivalent(:xml, left, right,
                                        profile: "spec_friendly")).to be(true)
      expect(described_class.equivalent(:json, '{"a":1,"b":2}', '{"b":2,"a":1}',
                                        profile: :strict)).to be(false)
    end

    it "compares strings as exact text" do
      expect(described_class.equivalent(:string, "same", "same")).to be(true)
      expect(described_class.equivalent(:string, "a", "b")).to be(false)
    end

    it "matches Canon::Comparison.equivalent? for the preset profiles" do
      left = %(<root><!-- c --><item>Test</item></root>)
      right = %(<root><item>Test</item></root>)
      %i[default strict rendered spec_friendly content_only].each do |profile|
        opts = { format: :xml }
        opts[:match_profile] = profile unless profile == :default
        expect(described_class.equivalent(:xml, left, right,
                                          profile: profile))
          .to eq(Canon::Comparison.equivalent?(left, right, opts))
      end
    end
  end

  describe ".diff" do
    it "returns the equivalent result shape for equal documents" do
      result = described_class.diff(:xml, "<r/>", "<r></r>")
      expect(result).to include(
        format: :xml, profile: :default, profile_definition: nil,
        equivalent: true, differences: [], summary: "Equivalent"
      )
    end

    it "returns structured differences for unequal JSON" do
      result = described_class.diff(:json, '{"a":1}', '{"a":2}')
      expect(result[:equivalent]).to be(false)
      expect(result[:format]).to eq(:json)
      expect(result[:profile]).to eq(:default)
      expect(result[:summary])
        .to eq("Not equivalent: primitives differ: 1 vs 2 at a")
      expect(result[:differences]).to eq(
        [{
          path: "a",
          dimension: :value,
          code: :unequal_primitives,
          diff_code: 16,
          reason: "primitives differ: 1 vs 2",
          value_a: 1,
          value_b: 2,
          normative: true,
        }],
      )
    end

    it "reports XML text differences with the position path and dimension" do
      result = described_class.diff(:xml, "<r><a>1</a></r>",
                                    "<r><a>2</a></r>")
      expect(result[:equivalent]).to be(false)
      expect(result[:differences].first).to include(
        path: "/r[1]/a[1]",
        dimension: :text_content,
        code: :unequal_text_contents,
        diff_code: 9,
        value_a: "1",
        value_b: "2",
        normative: true,
      )
    end

    it "respects the profile option" do
      left = '{"a":1,"b":2}'
      right = '{"b":2,"a":1}'
      expect(described_class.diff(:json, left, right)[:equivalent]).to be(true)
      result = described_class.diff(:json, left, right, profile: :strict)
      expect(result[:equivalent]).to be(false)
      expect(result[:profile]).to eq(:strict)
      expect(result[:differences].first).to include(
        path: "(key order)",
        dimension: :key_order,
        code: :unequal_hash_key_order,
        diff_code: 12,
        value_a: %w[a b],
        value_b: %w[b a],
        normative: true,
      )
    end

    it "converts structured difference values to Ruby values" do
      result = described_class.diff(:json, '{"a":1,"b":{"x":1}}', '{"a":1}')
      difference = result[:differences].first
      expect(difference[:value_a]).to eq({ "x" => 1 })
      expect(difference[:value_b]).to be_nil
    end

    it "matches Canon::Comparison.equivalent? on the equivalent flag" do
      pairs = [
        [:xml, %(<r><a>1</a></r>), %(<r><a>1</a></r>)],
        [:xml, %(<r><a>1</a></r>), %(<r><a>2</a></r>)],
        [:json, '{"a":1}', '{"a":2}'],
        [:yaml, "a: 1\n", "a: 2\n"],
        [:html, "<p>a</p>", "<p>b</p>"],
      ]
      pairs.each do |format, left, right|
        expect(described_class.diff(format, left, right)[:equivalent])
          .to eq(Canon::Comparison.equivalent?(left, right, format: format))
      end
    end
  end

  describe ".semantic_diff and .semantic_equivalent" do
    it "returns the semantic result shape for equivalent documents" do
      result = described_class.semantic_diff(:xml, "<r><a>1</a></r>",
                                             "<r><a>1</a></r>")
      expect(result).to include(
        "format" => "xml",
        "algorithm" => "semantic",
        "profile" => "default",
        "equivalent" => true,
        "summary" => "Equivalent",
        "differences" => [],
        "operations" => [],
      )
      expect(result["statistics"]).to include(
        "tree1_nodes" => 3,
        "tree2_nodes" => 3,
        "total_matches" => 3,
        "phases_executed" => %w[hash_matching similarity_matching propagation],
      )
      expect(result["matches"]).to all(include("a", "b", "a_label", "b_label"))
      expect(described_class.semantic_equivalent(:xml, "<r><a>1</a></r>",
                                                 "<r><a>1</a></r>")).to be(true)
    end

    it "reports operations and differences for unequal XML" do
      result = described_class.semantic_diff(
        :xml, "<root><child>old</child></root>",
        "<root><child>new</child></root>"
      )
      expect(result["equivalent"]).to be(false)
      expect(result["summary"])
        .to start_with("Not equivalent: Text content changed:")
      expect(result["differences"]).to eq([{
                                            "path" => "/root[0]/child[0]/child/text()[0]",
                                            "dimension" => "text_content",
                                            "reason" => 'Text content changed: "old" → "new"',
                                            "normative" => true,
                                            "serialized_before" => "old",
                                            "serialized_after" => "new",
                                            "attributes_before" => {},
                                            "attributes_after" => {},
                                          }])
      expect(result["operations"].length).to eq(1)
      expect(result["operations"].first).to include(
        "type" => "update",
        "path" => "/root/child[1]/text[1]",
        "changes" => { "value" => { "old" => "old", "new" => "new" } },
      )
    end

    it "diffs JSON and YAML documents" do
      json = described_class.semantic_diff(:json, '{"a":1,"b":2}',
                                           '{"a":1,"b":3}')
      expect(json["format"]).to eq("json")
      expect(json["equivalent"]).to be(false)
      expect(json["differences"].first).to include(
        "path" => "/object[0]/value[1]",
        "dimension" => "text_content",
      )
      yaml = described_class.semantic_diff(:yaml, "a: 1\nb: 2\n",
                                           "a: 1\nb: 3\n")
      expect(yaml["format"]).to eq("yaml")
      expect(yaml["equivalent"]).to be(false)
      expect(described_class.semantic_equivalent(:json, '{"a":1,"b":2}',
                                                 '{"b":2,"a":1}')).to be(true)
      expect(described_class.semantic_equivalent(:xml, "<r><a>1</a></r>",
                                                 "<r><a>2</a></r>")).to be(false)
    end

    it "records the profile keyword in the result" do
      result = described_class.semantic_diff(:json, '{"a":1,"b":2}',
                                             '{"b":2,"a":1}',
                                             profile: :strict)
      expect(result["profile"]).to eq("strict")
      expect(described_class.semantic_diff(:xml, "<r/>", "<r></r>",
                                           profile: "default")["profile"])
        .to eq("default")
    end

    it "accepts options as a Hash or a JSON string" do
      a = '<root><item id="a">one</item><item id="c">three</item></root>'
      b = '<root><item id="a">one</item><item id="b">two</item>' \
          '<item id="c">three</item></root>'
      options = {
        match_by: "@id",
        similarity_threshold: 0.5,
        hash_matching: true,
        similarity_matching: true,
        propagation: true,
        rename_detection: false,
        move_matching: false,
      }
      from_hash = described_class.semantic_diff_options(:xml, a, b, options)
      from_json = described_class.semantic_diff_options(:xml, a, b,
                                                        JSON.generate(options))
      expect(from_hash).to eq(from_json)
      expect(from_hash["equivalent"]).to be(false)
      expect(from_hash["operations"].length).to eq(1)
      expect(from_hash["operations"].first["type"]).to eq("insert")
      expect(from_hash["statistics"]["total_matches"]).to eq(5)
    end

    it "accepts a match_by object naming the identity key" do
      a = '{"items":[{"id":"a","v":1},{"id":"c","v":3}]}'
      b = '{"items":[{"id":"a","v":1},{"id":"b","v":2},{"id":"c","v":3}]}'
      keyed = described_class.semantic_diff_options(:json, a, b,
                                                    { match_by: { key: "id" } })
      spec = described_class.semantic_diff_options(:json, a, b,
                                                   { match_by: "id" })
      expect(keyed).to eq(spec)
      expect(keyed["operations"].length).to eq(1)
      expect(keyed["operations"].first["type"]).to eq("insert")
      expect(keyed["matcher"]["keyed_matches"]).to eq(3)
      expect(keyed["statistics"]["total_matches"]).to eq(8)
    end

    it "enables opt-in move matching and rename detection" do
      a = "<root><a><x><leaf>v</leaf></x><keep1>k1</keep1></a>" \
          "<b><keep2>k2</keep2></b></root>"
      b = "<root><a><keep1>k1</keep1></a>" \
          "<b><keep2>k2</keep2></b><x><leaf>v</leaf></x></root>"
      moved = described_class.semantic_diff_options(:xml, a, b,
                                                    { move_matching: true })
      expect(moved["operations"].map { |op| op["type"] }).to eq(["move"])
      expect(moved["differences"].first["dimension"]).to eq("element_position")

      left = "<root><a>1</a><para>shared text here</para></root>"
      right = "<root><a>1</a><section>shared text here</section></root>"
      renamed = described_class.semantic_diff_options(
        :xml, left, right, { rename_detection: true }
      )
      expect(renamed["operations"].map { |op| op["type"] }).to eq(["update"])
      expect(renamed["operations"].first["changes"]["label"])
        .to eq({ "old" => "para", "new" => "section" })
      expect(renamed["differences"].first["reason"])
        .to eq("Element name changed: <para> → <section>")
    end

    it "enforces max_node_count with Canon::SizeLimitExceededError" do
      expect do
        described_class.semantic_diff_options(:xml, "<root><a>1</a></root>",
                                              "<root><a>1</a></root>",
                                              { max_node_count: 2 })
      end.to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:node_count)
        expect(error.actual).to eq(3)
        expect(error.limit).to eq(2)
      }
      expect do
        described_class.semantic_diff_options(:xml, "<root><a>1</a></root>",
                                              "<root><a>1</a></root>",
                                              { max_node_count: 0 })
      end.not_to raise_error
    end

    it "raises Canon::Error for the string format and ArgumentError for bad options" do
      expect do
        described_class.semantic_diff(:string, "a", "b")
      end.to raise_error(Canon::Error, /string has no semantic tree/)
      expect do
        described_class.semantic_diff_options(:xml, "<r/>", "<r/>",
                                              { bogus: true })
      end.to raise_error(ArgumentError, /unknown semantic option/)
      expect do
        described_class.semantic_diff_options(:xml, "<r/>", "<r/>",
                                              { propagation: "yes" })
      end.to raise_error(ArgumentError, /must be true or false/)
      expect do
        described_class.semantic_diff_options(:xml, "<r/>", "<r/>",
                                              { max_node_count: -1 })
      end.to raise_error(ArgumentError, /non-negative integer/)
      expect do
        described_class.semantic_diff_options(:xml, "<r/>", "<r/>", "{")
      end.to raise_error(ArgumentError, /invalid semantic options JSON/)
    end
  end

  describe ".patch_generate, .patch_apply, .merge_patch and .merge_patch_generate" do
    it "generates and applies RFC 6902 JSON patches" do
      ops = described_class.patch_generate(:json, '{"a":1,"b":2}',
                                           '{"a":1,"b":3}')
      expect(ops).to eq([{ "op" => "replace", "path" => "/b", "value" => 3 }])
      patch = Canon::Patch.serialize(ops, pretty: false)
      expect(described_class.patch_apply(:json, '{"a":1,"b":2}', patch))
        .to eq(Canon.format_json('{"a":1,"b":3}'))
    end

    it "generates and applies RFC 6902 YAML patches" do
      ops = described_class.patch_generate(:yaml, "a: 1\nb: [1, 2, 3]\n",
                                           "a: 2\nb: [3, 1, 2]\n")
      expect(ops).to include({ "op" => "replace", "path" => "/a", "value" => 2 })
      expect(ops).to include({ "op" => "move", "from" => "/b/2",
                               "path" => "/b/0" })
      patch = Canon::Patch.serialize(ops, pretty: false)
      expect(described_class.patch_apply(:yaml, "a: 1\nb: [1, 2, 3]\n", patch))
        .to eq(Canon.format_yaml("a: 2\nb: [3, 1, 2]\n"))
    end

    it "generates and applies RFC 5261 XML patches" do
      diff = described_class.patch_generate(:xml, "<doc><a>1</a></doc>",
                                            "<doc><a>2</a></doc>")
      expect(diff).to eq(
        "<diff>\n  <replace sel=\"doc/a/text()[1]\">2</replace>\n</diff>",
      )
      expect(described_class.patch_apply(:xml, "<doc><a>1</a></doc>", diff))
        .to eq(described_class.canonical_form(:xml, "<doc><a>2</a></doc>",
                                              with_comments: true))
    end

    it "applies RFC 7396 merge patches and generates merge patches" do
      expect(described_class.merge_patch(:json, '{"a":1,"b":2}',
                                         '{"b":null,"c":3}'))
        .to eq(Canon.format_json('{"a":1,"c":3}'))
      expect(described_class.merge_patch_generate(:json, '{"a":1,"b":2}',
                                                  '{"a":1,"c":3}'))
        .to eq({ "b" => nil, "a" => 1, "c" => 3 })
    end

    it "raises PatchUnrepresentableError for a null merge-patch target" do
      expect do
        described_class.merge_patch_generate(:json, "{}", '{"a":null}')
      end.to raise_error(Canon::PatchUnrepresentableError, %r{at /a})
    end

    it "raises Canon::Error for formats without a patch layer" do
      expect do
        described_class.patch_generate(:html, "<p>a</p>", "<p>b</p>")
      end.to raise_error(Canon::Error, /Unsupported patch format/)
    end

    it "raises Canon::PatchError naming the failing operation" do
      expect do
        described_class.patch_apply(:json, '{"a":1}',
                                    '[{"op":"replace","path":"/nope","value":1}]')
      end.to raise_error(Canon::PatchError, %r{/nope}) { |error|
        expect(error.op).to include('"path":"/nope"')
      }
    end
  end

  describe ".merge" do
    it "merges non-overlapping JSON edits into the canonical form" do
      result = described_class.merge(
        :json,
        '{"a":1,"b":{"c":2,"d":3}}',
        '{"a":1,"b":{"c":9,"d":3}}',
        '{"a":1,"b":{"c":2,"d":4}}',
      )
      expect(result).to eq(
        merged: '{"a":1,"b":{"c":9,"d":4}}',
        clean: true,
        conflicts: [],
      )
    end

    it "reports value, add/add, modify/delete and sequence conflicts" do
      value = described_class.merge(:json, '{"a":1}', '{"a":2}', '{"a":3}')
      expect(value[:clean]).to be(false)
      expect(value[:merged]).to eq('{"a":2}')
      expect(value[:conflicts]).to eq([{
                                        path: "/a", base: 1, ours: 2, theirs: 3,
                                        reason: :value
                                      }])

      add_add = described_class.merge(:json, "{}", '{"x":1}', '{"x":2}')
      expect(add_add[:merged]).to eq('{"x":1}')
      expect(add_add[:conflicts]).to eq([{
                                          path: "/x", base: nil, ours: 1, theirs: 2,
                                          reason: :add_add
                                        }])

      modify_delete = described_class.merge(:json, '{"a":1}', '{"a":2}', "{}")
      expect(modify_delete[:merged]).to eq('{"a":2}')
      expect(modify_delete[:conflicts]).to eq([{
                                                path: "/a", base: 1, ours: 2, theirs: nil,
                                                reason: :modify_delete
                                              }])

      overlap = described_class.merge(:json, "[1,2]", "[1,9,2]", "[1,8,2]")
      expect(overlap[:merged]).to eq("[1,9,2]")
      expect(overlap[:conflicts]).to eq([{
                                          path: "", base: [], ours: [9], theirs: [8],
                                          reason: :sequence_overlap
                                        }])
    end

    it "merges YAML documents in canonical form" do
      result = described_class.merge(
        :yaml,
        "a: 1\nb:\n  c: 2\n  d: 3\n",
        "a: 10\nb:\n  c: 20\n  d: 3\n",
        "a: 1\nb:\n  c: 2\n  d: 30\n",
      )
      expect(result[:clean]).to be(true)
      expect(result[:merged]).to eq("---\na: 10\nb:\n  c: 20\n  d: 30\n")

      conflict = described_class.merge(:yaml, "a: 1\n", "a: 2\n", "a: 3\n")
      expect(conflict[:clean]).to be(false)
      expect(conflict[:merged]).to eq("---\na: 2\n")
      expect(conflict[:conflicts].first)
        .to eq({ path: "/a", base: 1, ours: 2, theirs: 3, reason: :value })
    end

    it "merges XML, HTML and TOML documents" do
      xml = described_class.merge(
        :xml,
        '<doc><item xml:id="a" x="1">t</item></doc>',
        '<doc><item xml:id="a" x="2">t</item></doc>',
        '<doc><item xml:id="a" x="3">t</item></doc>',
      )
      expect(xml[:clean]).to be(false)
      expect(xml[:conflicts].first[:path]).to eq("doc/item/@x")
      expect(xml[:conflicts].first[:reason]).to eq(:value)
      expect(xml[:merged]).to eq(
        '<doc><item x="2" xml:id="a">t</item></doc>',
      )

      html = described_class.merge(
        :html,
        '<div><p id="a">one</p><p id="b">two</p></div>',
        '<div><p id="a" class="lead">one</p><p id="b">two</p></div>',
        '<div><p id="a">one</p><p id="b">TWO</p></div>',
      )
      expect(html[:clean]).to be(true)
      expect(html[:merged])
        .to eq("<html><head></head><body><div>" \
               '<p class="lead" id="a">one</p> ' \
               '<p id="b">TWO</p></div></body></html>')

      toml = described_class.merge(
        :toml, "a = 1\nb = 2\n", "a = 9\nb = 2\n", "a = 1\nb = 8\n"
      )
      expect(toml).to eq(merged: "a = 9\nb = 8\n", clean: true, conflicts: [])
    end

    it "aligns XML children by identity_attribute" do
      base = '<doc><item id="a">1</item><item id="b">2</item></doc>'
      ours = '<doc><item id="b">2</item><item id="a">1</item></doc>'
      theirs = '<doc><item id="a">10</item><item id="b">2</item></doc>'
      result = described_class.merge(:xml, base, ours, theirs,
                                     identity_attribute: "id")
      expect(result[:clean]).to be(true)
      expect(result[:merged]).to eq(
        '<doc><item id="b">2</item><item id="a">10</item></doc>',
      )

      disabled = described_class.merge(:xml, base, ours, theirs,
                                       identity_attribute: "")
      expect(disabled[:clean]).to be(false)
      expect(disabled[:conflicts].first[:reason]).to eq(:sequence_overlap)
    end
  end

  # -- Deterministic CBOR (RFC 8949 Section 4.2.1) -------------------------

  describe "CBOR entry points" do
    def cbor_bytes(text)
      [text.gsub(/\s+/, "")].pack("H*")
    end

    describe ".cbor_canonical_form" do
      it "returns the RFC 8949 Appendix A deterministic vectors as binary bytes" do
        vectors = %w[
          00 01 0a 17 1818 1819 1864 1903e8 1a000f4240 1b000000e8d4a51000
          1bffffffffffffffff c249010000000000000000 3bffffffffffffffff
          c349010000000000000000 20 29 3863 3903e7 f90000 f98000 f93c00
          fb3ff199999999999a f93e00 f97bff fa47c35000 fa7f7fffff
          fb7e37e43c8800759c f90001 f90400 f9c400 fbc010666666666666
          f97c00 f97e00 f9fc00 f4 f5 f6 f7 f0 f8ff
          c074323031332d30332d32315432303a30343a30305a c11a514b67b0
          c1fb41d452d9ec200000 d74401020304 d818456449455446
          d82076687474703a2f2f7777772e6578616d706c652e636f6d 40 4401020304
          60 6161 6449455446 62225c 62c3bc 63e6b0b4 64f0908591 80 83010203
          8301820203820405
          98190102030405060708090a0b0c0d0e0f101112131415161718181819
          a0 a201020304 a26161016162820203 826161a161626163
          a56161614161626142616361436164614461656145
        ]
        vectors.each do |vector|
          result = described_class.cbor_canonical_form(cbor_bytes(vector))
          expect(result.encoding).to eq(Encoding::ASCII_8BIT)
          expect(result.unpack1("H*")).to eq(vector)
        end
      end

      it "normalizes non-preferred floats and indefinite lengths" do
        cases = [
          ["fa7f800000", "f97c00"], ["fa7fc00000", "f97e00"],
          ["faff800000", "f9fc00"], ["fb7ff0000000000000", "f97c00"],
          ["fb7ff8000000000000", "f97e00"], ["fbfff0000000000000", "f9fc00"],
          ["fbfff8000000000000", "f97e00"],
          ["5f42010243030405ff", "450102030405"],
          ["7f657374726561646d696e67ff", "6973747265616d696e67"],
          ["9fff", "80"], ["9f018202039f0405ffff", "8301820203820405"],
          ["bf61610161629f0203ffff", "a26161016162820203"],
          ["bf6346756ef563416d7421ff", "a263416d74216346756ef5"]
        ]
        cases.each do |input, expected|
          expect(described_class.cbor_canonical_form(cbor_bytes(input))
            .unpack1("H*")).to eq(expected), "normalizing #{input}"
        end
      end

      it "sorts map keys bytewise-lexicographically, not length-first" do
        result = described_class.cbor_canonical_form(cbor_bytes("a22001186402"))
        expect(result.unpack1("H*")).to eq("a21864022001")
      end

      it "keeps binary byte strings intact and reads any String encoding as bytes" do
        input = cbor_bytes("4400ff7f80")
        utf8 = input.dup.force_encoding(Encoding::UTF_8)
        expect(described_class.cbor_canonical_form(input)).to eq(input)
        expect(described_class.cbor_canonical_form(utf8)).to eq(input)
      end

      it "rejects non-String input with ArgumentError" do
        expect { described_class.cbor_canonical_form(42) }
          .to raise_error(ArgumentError, /String of bytes/)
      end

      it "raises Canon::CborParseError for malformed input and trailing bytes" do
        ["", "1c", "0000", "f8 18", "61"].each do |input|
          expect { described_class.cbor_canonical_form(cbor_bytes(input)) }
            .to raise_error(Canon::CborParseError), "malformed #{input.inspect}"
        end
      end

      it "raises Canon::CborDuplicateKeyError for duplicate map keys" do
        expect { described_class.cbor_canonical_form(cbor_bytes("a201000101")) }
          .to raise_error(Canon::CborDuplicateKeyError, /duplicate map key/)
      end

      it "enforces the nesting depth and node count limits" do
        too_deep = (([0x81] * 129) + [0x00]).pack("C*")
        expect { described_class.cbor_canonical_form(too_deep) }
          .to raise_error(Canon::SizeLimitExceededError) { |error|
            expect(error.limit_type).to eq(:cbor_depth)
            expect(error.limit).to eq(128)
          }

        count = 1_000_001
        too_many = [0x9a, count].pack("CN") + ("\x00".b * count)
        expect { described_class.cbor_canonical_form(too_many) }
          .to raise_error(Canon::SizeLimitExceededError) { |error|
            expect(error.limit_type).to eq(:cbor_nodes)
            expect(error.limit).to eq(1_000_000)
          }
      end
    end

    describe ".cbor_canonical_digest" do
      it "returns the lowercase SHA-256 hex of the canonical bytes" do
        input = cbor_bytes("a2 6162 02 6161 01")
        canonical = described_class.cbor_canonical_form(input)
        expect(described_class.cbor_canonical_digest(input))
          .to eq(Digest::SHA256.hexdigest(canonical))
        expect(described_class.cbor_canonical_digest(input)).to match(/\A[0-9a-f]{64}\z/)
        expect(described_class.cbor_canonical_digest(cbor_bytes("00")))
          .to eq(Digest::SHA256.hexdigest(cbor_bytes("00")))
      end

      it "raises Canon::CborParseError for malformed input" do
        expect { described_class.cbor_canonical_digest(cbor_bytes("ff")) }
          .to raise_error(Canon::CborParseError)
      end
    end

    describe ".cbor_equivalent" do
      it "compares maps order-insensitively, all NaNs equal, signed zeros distinct" do
        expect(described_class.cbor_equivalent(
                 cbor_bytes("a2616101616202"), cbor_bytes("a2616202616101")
               )).to be(true)
        expect(described_class.cbor_equivalent(
                 cbor_bytes("81 f97e00"), cbor_bytes("81 fa7fc00001")
               )).to be(true)
        expect(described_class.cbor_equivalent(
                 cbor_bytes("f90000"), cbor_bytes("f98000")
               )).to be(false)
        expect(described_class.cbor_equivalent(
                 cbor_bytes("01"), cbor_bytes("f93c00")
               )).to be(false)
      end

      it "raises Canon::CborParseError for malformed input" do
        expect { described_class.cbor_equivalent(cbor_bytes("00"), cbor_bytes("1c")) }
          .to raise_error(Canon::CborParseError)
      end
    end

    describe ".cbor_diff" do
      it "returns the String-keyed wasm-face JSON shape" do
        result = described_class.cbor_diff(
          cbor_bytes("a2616101616202"), cbor_bytes("a2616103616202")
        )
        expect(result.keys).to eq(["equivalent", "differences"])
        expect(result["equivalent"]).to be(false)
        expect(result["differences"]).to eq([
                                              {
                                                "path" => "/a", "kind" => "value_mismatch",
                                                "message" => "unsigned integers differ",
                                                "value_a" => "1", "value_b" => "3"
                                              },
                                            ])
      end

      it "reports no differences for equivalent documents" do
        result = described_class.cbor_diff(
          cbor_bytes("a2616101616202"), cbor_bytes("a2616202616101")
        )
        expect(result).to eq("equivalent" => true, "differences" => [])
      end

      it "classifies type mismatches and missing or extra nodes" do
        mismatch = described_class.cbor_diff(cbor_bytes("01"), cbor_bytes("f93c00"))
        expect(mismatch["differences"].first)
          .to include("path" => "", "kind" => "type_mismatch")

        missing = described_class.cbor_diff(cbor_bytes("81 01"), cbor_bytes("80"))
        expect(missing["differences"].first).to include(
          "path" => "/0", "kind" => "missing_node",
          "value_a" => "1", "value_b" => nil
        )

        extra = described_class.cbor_diff(cbor_bytes("80"), cbor_bytes("81 01"))
        expect(extra["differences"].first).to include(
          "path" => "/0", "kind" => "extra_node",
          "value_a" => nil, "value_b" => "1"
        )

        map_key = described_class.cbor_diff(cbor_bytes("a101 00"), cbor_bytes("a0"))
        expect(map_key["differences"].first).to include(
          "path" => "/1", "kind" => "missing_node",
          "message" => "map key 1 present only in the first document"
        )
      end

      it "raises Canon::CborParseError for malformed input" do
        expect { described_class.cbor_diff(cbor_bytes("00"), cbor_bytes("")) }
          .to raise_error(Canon::CborParseError)
      end
    end
  end

  # -- RDF Dataset Canonicalization 1.0 (RDFC-1.0) -------------------------

  describe "RDFC-1.0 entry points" do
    def rdfc_fixture_dir
      File.join(__dir__, "../fixtures/rdfc10")
    end

    def read_rdfc_fixture(name)
      File.read(File.join(rdfc_fixture_dir, name))
    end

    describe ".rdfc_canonicalize" do
      it "relabels blank nodes canonically and sorts statements" do
        input = "_:b <http://example/p> \"2\" .\n" \
                "_:a <http://example/p> \"1\" .\n" \
                "_:a <http://example/q> _:b .\n"
        expected = "_:c14n0 <http://example/p> \"1\" .\n" \
                   "_:c14n0 <http://example/q> _:c14n1 .\n" \
                   "_:c14n1 <http://example/p> \"2\" .\n"
        expect(described_class.rdfc_canonicalize(input)).to eq(expected)
        expect(described_class.rdfc_canonicalize(expected)).to eq(expected)
      end

      it "returns the empty string for an empty dataset" do
        expect(described_class.rdfc_canonicalize("")).to eq("")
      end

      it "matches the W3C suite eval vectors byte-for-byte" do
        %w[test001 test002 test044 test053 test062].each do |test|
          input = read_rdfc_fixture("#{test}-in.nq")
          expected = read_rdfc_fixture("#{test}-rdfc10.nq")
          expect(described_class.rdfc_canonicalize(input))
            .to eq(expected), "#{test}: canonical N-Quads"
        end
      end

      it "raises Canon::NQuadsParseError with line and column for malformed N-Quads" do
        expect { described_class.rdfc_canonicalize("<urn:s> <urn:p> <urn:o>\n") }
          .to raise_error(Canon::NQuadsParseError) { |error|
            expect(error.message).to match(/\Aline 1, column 24: /)
            expect(error.line).to eq(1)
            expect(error.column).to eq(24)
          }
        expect { described_class.rdfc_canonicalize("<urn:s> <urn:p> \"\\q\" .\n") }
          .to raise_error(Canon::NQuadsParseError, /invalid escape/)
      end

      it "raises Canon::RdfcError when the work budget is exhausted" do
        poison = read_rdfc_fixture("test074-in.nq")
        expect { described_class.rdfc_canonicalize(poison) }
          .to raise_error(Canon::RdfcError, /Hash N-Degree Quads iterations/)
      end
    end

    describe ".rdfc_canonical_digest" do
      it "returns the lowercase SHA-256 hex of the canonical N-Quads" do
        input = read_rdfc_fixture("test001-in.nq")
        canonical = described_class.rdfc_canonicalize(input)
        expect(described_class.rdfc_canonical_digest(input))
          .to eq(Digest::SHA256.hexdigest(canonical))
        expect(described_class.rdfc_canonical_digest(input)).to match(/\A[0-9a-f]{64}\z/)
      end

      it "raises Canon::NQuadsParseError for malformed input" do
        expect { described_class.rdfc_canonical_digest("<urn:s> <urn:p>") }
          .to raise_error(Canon::NQuadsParseError)
      end
    end

    describe ".rdfc_equivalent" do
      it "treats isomorphic blank node relabelings as equivalent" do
        first = "_:a <urn:p> _:b .\n_:b <urn:p> \"x\" .\n"
        second = "_:x <urn:p> _:y .\n_:y <urn:p> \"x\" .\n"
        different = "_:a <urn:p> _:b .\n_:b <urn:p> \"y\" .\n"
        expect(described_class.rdfc_equivalent(first, second)).to be(true)
        expect(described_class.rdfc_equivalent(first, different)).to be(false)
        expect(described_class.rdfc_equivalent("", "")).to be(true)
      end

      it "raises Canon::NQuadsParseError for malformed input" do
        expect { described_class.rdfc_equivalent("", "<urn:s>") }
          .to raise_error(Canon::NQuadsParseError)
      end
    end

    describe ".rdfc_diff" do
      it "returns the String-keyed wasm-face JSON shape" do
        first = "<urn:s> <urn:p> \"a\" .\n"
        second = "<urn:s> <urn:p> \"b\" .\n"
        result = described_class.rdfc_diff(first, second)
        expect(result.keys).to eq(["equivalent", "differences"])
        expect(result["equivalent"]).to be(false)
        expect(result["differences"]).to eq([
                                              {
                                                "graph" => "", "kind" => "missing_quad",
                                                "message" => "quad present only in the first dataset",
                                                "statement" => "<urn:s> <urn:p> \"a\" ."
                                              },
                                              {
                                                "graph" => "", "kind" => "extra_quad",
                                                "message" => "quad present only in the second dataset",
                                                "statement" => "<urn:s> <urn:p> \"b\" ."
                                              },
                                            ])
      end

      it "reports the graph label for named graphs and no differences when equivalent" do
        first = "<urn:s> <urn:p> \"a\" <urn:g> .\n"
        second = "<urn:s> <urn:p> \"b\" <urn:g> .\n"
        result = described_class.rdfc_diff(first, second)
        expect(result["differences"].map { |d| d["graph"] }).to eq(["<urn:g>", "<urn:g>"])

        same = described_class.rdfc_diff(first, first)
        expect(same).to eq("equivalent" => true, "differences" => [])
      end

      it "raises Canon::NQuadsParseError for malformed input" do
        expect { described_class.rdfc_diff("<urn:s> <urn:p> <urn:o>", "") }
          .to raise_error(Canon::NQuadsParseError)
      end
    end
  end

  # -- Exclusive C14N and C14N 1.1 node-set subsets (canon-rs 0.1.13) -------

  describe "XML C14N entry points" do
    describe ".xml_excl_c14n" do
      it "canonicalizes exclusive C14N with prefixes and comments" do
        xml = %(<r xmlns:a="urn:a" xmlns:b="urn:b"><x/></r>)
        expect(described_class.xml_excl_c14n(xml))
          .to eq("<r><x></x></r>")
        expect(described_class.xml_excl_c14n(xml,
                                             inclusive_ns_prefixes: ["a"]))
          .to eq(%(<r xmlns:a="urn:a"><x></x></r>))
        expect(described_class.xml_excl_c14n("<r><!-- c -->x</r>",
                                             with_comments: true))
          .to eq("<r><!-- c -->x</r>")
        expect(described_class.xml_excl_c14n("<r><!-- c -->x</r>"))
          .to eq("<r>x</r>")
      end

      it "selects an XPath subset with InclusiveNamespaces prefixes" do
        xpath = %(<XPath xmlns:x="urn:x">) \
                "(//. | //@* | //namespace::*)[ancestor-or-self::x:b]</XPath>"
        xml = %(<root xmlns:x="urn:x"><a/><x:b><x:c/></x:b><x:d/></root>)
        expect(described_class.xml_excl_c14n(xml, xpath: xpath))
          .to eq(%(<x:b xmlns:x="urn:x"><x:c></x:c></x:b>))
      end

      it "raises Canon::Error for malformed XML and relative namespace URIs" do
        expect { described_class.xml_excl_c14n("<root><a></root>") }
          .to raise_error(Canon::Error, /XML parse error/)
        expect { described_class.xml_excl_c14n('<r xmlns="relative"/>') }
          .to raise_error(Canon::Error, /Relative namespace URI/)
      end
    end

    describe ".xml_c14n_subset" do
      it "canonicalizes the XPath-selected node-set" do
        xml = "<root><a>1</a><b>2</b></root>"
        expect(described_class.xml_c14n_subset(xml, "//b"))
          .to eq("<b>2</b>")
        expect(described_class.xml_c14n_subset(
                 '<root xmlns:ns="http://example.com">' \
                 "<ns:child>t</ns:child></root>",
                 "//ns:child",
               ))
          .to eq(%(<ns:child xmlns:ns="http://example.com">t</ns:child>))
      end

      it "keeps comments when with_comments is true" do
        xml = "<root><a><!-- inner -->text</a></root>"
        expect(described_class.xml_c14n_subset(xml, "//a",
                                               with_comments: true))
          .to include("<!-- inner -->")
        expect(described_class.xml_c14n_subset(xml, "//a"))
          .not_to include("inner")
      end

      it "raises Canon::Error for malformed XML" do
        expect { described_class.xml_c14n_subset("<root><a></root>", "//a") }
          .to raise_error(Canon::Error, /XML parse error/)
      end
    end
  end

  # -- TOML 1.1 (canon-rs 0.1.13) -------------------------------------------

  describe "TOML entry points" do
    describe ".toml_canonical_form and .toml_canonical_digest" do
      it "canonicalizes TOML and returns its SHA-256 digest" do
        expect(described_class.toml_canonical_form("b = 2\na = 1\n"))
          .to eq("a = 1\nb = 2\n")
        canonical = described_class.toml_canonical_form(
          "point = { x = 1, y = 2 }\n",
        )
        expect(canonical).to eq("[point]\nx = 1\ny = 2\n")
        expect(described_class.toml_canonical_digest(
                 "point = { x = 1, y = 2 }\n",
               ))
          .to eq(Digest::SHA256.hexdigest(canonical))
        expect(described_class.toml_canonical_form(""))
          .to eq("")
      end

      it "raises Canon::TomlParseError with position for malformed TOML" do
        expect { described_class.toml_canonical_form("a = ") }
          .to raise_error(Canon::TomlParseError) { |error|
            expect(error.message).to include("expected value")
            expect(error.line).to eq(1)
            expect(error.column).to eq(5)
          }
        expect { described_class.toml_canonical_digest("a = ") }
          .to raise_error(Canon::TomlParseError)
      end
    end

    describe ".toml_equivalent" do
      it "compares data models across surface forms" do
        expect(described_class.toml_equivalent("a = 1\n", "a = 1.0\n"))
          .to be(false)
        expect(described_class.toml_equivalent(
                 "a = { x = 1, y = 2 }\n", "[a]\ny = 2\nx = 1\n"
               ))
          .to be(true)
        expect(described_class.toml_equivalent("f = nan\n", "f = nan\n"))
          .to be(true)
      end
    end

    describe ".toml_diff" do
      it "returns the comparison-result shape with raw DiffValue values" do
        result = described_class.toml_diff("a = 1\nb = 2\n",
                                           "a = 1\nc = 3\n")
        expect(result[:format]).to eq(:toml)
        expect(result[:equivalent]).to be(false)
        expect(result[:differences].map do |diff|
          [diff[:path], diff[:code], diff[:diff_code],
           diff[:reason], diff[:value_a], diff[:value_b]]
        end).to eq([
                     ["b", :missing_hash_key, 10, "missing hash key: b", 2,
                      nil],
                     ["c", :missing_hash_key, 10, "missing hash key: c", nil,
                      3],
                   ])
        expect(described_class.toml_diff("a = 1\n", "a = 2\n")[:differences])
          .to eq([{
                   path: "a", dimension: :value, code: :unequal_primitives,
                   diff_code: 16, reason: "primitives differ: 1 vs 2",
                   value_a: 1, value_b: 2, normative: true
                 }])
      end

      it "supports strict table key order" do
        result = described_class.toml_diff("b = 1\na = 2\n", "a = 2\nb = 1\n",
                                           strict_key_order: true)
        expect(result[:profile]).to eq(:strict)
        expect(result[:differences].map { |diff| [diff[:path], diff[:code]] })
          .to eq([["(key order)", :unequal_hash_key_order]])
        expect(described_class.toml_diff("b = 1\na = 2\n",
                                         "a = 2\nb = 1\n")[:equivalent])
          .to be(true)
      end

      it "agrees with .diff(:toml, ...)" do
        expect(described_class.toml_diff("a = 1\n", "a = 2\n"))
          .to eq(described_class.diff(:toml, "a = 1\n", "a = 2\n"))
        expect(described_class.toml_diff("b = 1\na = 2\n", "a = 2\nb = 1\n",
                                         strict_key_order: true))
          .to eq(described_class.diff(:toml, "b = 1\na = 2\n",
                                      "a = 2\nb = 1\n", profile: :strict))
      end

      it "raises Canon::TomlParseError for malformed input" do
        expect { described_class.toml_diff("a = 1\n", "a = ") }
          .to raise_error(Canon::TomlParseError)
      end
    end
  end

  # -- JSON-LD 1.1 to RDF (canon-rs 0.1.13) ---------------------------------

  describe "JSON-LD entry points" do
    let(:simple_json) do
      '{"@context":{"ex":"http://example.org/"},' \
        '"@id":"http://example.org/a","ex:name":"Alice"}'
    end

    describe ".jsonld_canonical_rdf and .jsonld_canonical_digest" do
      it "matches the fixed canonical N-Quads and SHA-256 digest" do
        expect(described_class.jsonld_canonical_rdf(simple_json))
          .to eq("<http://example.org/a> <http://example.org/name> " \
                 "\"Alice\" .\n")
        expect(described_class.jsonld_canonical_digest(simple_json))
          .to eq("25004c257c0e7f52a66392c785deafc1d8e8826dfda0cc3796df1bce05b6cf00")
      end

      it "raises Canon::JsonLdError for malformed and invalid JSON-LD" do
        expect { described_class.jsonld_canonical_rdf("{") }
          .to raise_error(Canon::JsonLdError, /invalid JSON-LD document/)
        expect do
          described_class.jsonld_canonical_rdf('{"@context":"https://example.org/ctx"}')
        end.to raise_error(Canon::JsonLdRemoteContextError)
      end
    end

    describe ".jsonld_equivalent" do
      it "treats blank node relabelings as equivalent datasets" do
        first = '{"@context":{"ex":"http://example.org/"},' \
                '"@id":"_:a","ex:p":"v"}'
        second = '{"@context":{"ex":"http://example.org/"},' \
                 '"@id":"_:b","ex:p":"v"}'
        different = '{"@context":{"ex":"http://example.org/"},' \
                    '"@id":"_:b","ex:p":"w"}'
        expect(described_class.jsonld_equivalent(first, second)).to be(true)
        expect(described_class.jsonld_equivalent(first, different))
          .to be(false)
      end
    end
  end

  # -- YAML multi-document streams (canon-rs 0.1.13) ------------------------

  describe "YAML multi-document entry points" do
    let(:stream) { "a: 1\n---\nb: 2\n" }

    describe ".yaml_multidoc_canonical_form and digest" do
      it "canonicalizes the stream and returns SHA-256 digests" do
        expect(described_class.yaml_multidoc_canonical_form(stream))
          .to eq("---\na: 1\n---\nb: 2\n")
        expect(described_class.yaml_multidoc_canonical_form(""))
          .to eq("")
        expect(described_class.yaml_multidoc_canonical_digest(stream))
          .to eq(Digest::SHA256.hexdigest("---\na: 1\n---\nb: 2\n"))
        expect(described_class.yaml_multidoc_digests(stream)).to eq([
                                                                      "5a8370e6ce53158c1b87c4faa088fa4c16227221b38002dd0207123bf58748c6",
                                                                      "87a01db3c7f5c6a975080a0f92dbe8f7c5bf9af632b0d0c5d6a0aa3fa8d18588",
                                                                    ])
      end

      it "raises Canon::ValidationError for malformed YAML" do
        expect { described_class.yaml_multidoc_canonical_form("a: [\n") }
          .to raise_error(Canon::ValidationError) { |error|
            expect(error.format).to eq(:yaml)
          }
      end
    end

    describe ".yaml_multidoc_equivalent" do
      it "compares streams document-count-aware" do
        expect(described_class.yaml_multidoc_equivalent(stream, stream))
          .to be(true)
        expect(described_class.yaml_multidoc_equivalent(stream, "a: 1\n"))
          .to be(false)
        expect(described_class.yaml_multidoc_equivalent(
                 "b: 2\n---\na: 1\n", "a: 1\n---\nb: 2\n"
               )).to be(false)
      end
    end
  end

  # -- JSON Lines / NDJSON (canon-rs 0.1.13) --------------------------------

  describe "JSON Lines entry points" do
    let(:jsonl) { "{\"b\":1,\"a\":2}\n[3, 2]\n\"x\"\n" }

    describe ".jsonl_canonical_form and digest" do
      it "canonicalizes records and returns stream and per-record digests" do
        expect(described_class.jsonl_canonical_form(jsonl))
          .to eq("{\"a\":2,\"b\":1}\n[3,2]\n\"x\"\n")
        expect(described_class.jsonl_canonical_form("3\n1\n2\n",
                                                    sorted: true))
          .to eq("1\n2\n3\n")
        expect(described_class.jsonl_canonical_form(""))
          .to eq("")
        expect(described_class.jsonl_canonical_digest(jsonl)).to eq(
          "2100a5fed506dc7ed1a88b51b5c45f67041668e004ba0434f8c384f6227430af",
        )
        expect(described_class.jsonl_canonical_digest("3\n1\n2\n",
                                                      sorted: true))
          .to eq(Digest::SHA256.hexdigest("1\n2\n3"))
        expect(described_class.jsonl_digests(jsonl)).to eq([
                                                             "d3626ac30a87e6f7a6428233b3c68299976865fa5508e4267c5415c76af7a772",
                                                             "0fd922e83d21fc2fda1578059c2012e5b132fbb80fba2be9660eb85d8c3f3404",
                                                             "ba2df4903a2c14e86dc3bcca58911b44ac1d2514b7227bf6eb08cfb978f55a1b",
                                                           ])
        expect(described_class.jsonl_digests("2\n1\n", sorted: true))
          .to eq([
                   Digest::SHA256.hexdigest("1"),
                   Digest::SHA256.hexdigest("2"),
                 ])
      end

      it "raises Canon::JsonlParseError carrying the line number" do
        expect { described_class.jsonl_canonical_form("not json\n") }
          .to raise_error(Canon::JsonlParseError) { |error|
            expect(error.line).to eq(1)
          }
        expect { described_class.jsonl_canonical_digest("") }
          .not_to raise_error
      end
    end

    describe ".jsonl_equivalent" do
      it "compares streams order-sensitively and in sorted-set mode" do
        expect(described_class.jsonl_equivalent("1\n2\n", "1\n2\n"))
          .to be(true)
        expect(described_class.jsonl_equivalent("1\n2\n", "2\n1\n"))
          .to be(false)
        expect(described_class.jsonl_equivalent("1\n2\n", "2\n1\n",
                                                sorted: true))
          .to be(true)
        expect(described_class.jsonl_equivalent("1\n2\n", "1\n2\n3\n",
                                                sorted: true))
          .to be(false)
      end
    end
  end

  describe "error mapping" do
    it "raises Canon::Error for malformed input" do
      expect { described_class.canonical_form(:xml, "<root><a></root>") }
        .to raise_error(Canon::Error, /XML parse error/)
      expect { described_class.canonical_form(:json, "{") }
        .to raise_error(Canon::Error)
      expect { described_class.canonical_form(:yaml, "a: [") }
        .to raise_error(Canon::Error)
      expect { described_class.canonical_form(:xml, '<r xmlns="relative"/>') }
        .to raise_error(Canon::Error, /Relative namespace URI/)
    end

    it "raises Canon::Json::JCS::Error for JCS/I-JSON refusals" do
      expect { described_class.jcs_canonicalize('{"a":1,"a":2}') }
        .to raise_error(Canon::Json::JCS::Error, /duplicate key/)
      expect { described_class.jcs_canonicalize('{"a":1e999}') }
        .to raise_error(Canon::Json::JCS::Error, /finite/)
      expect { described_class.jcs_canonicalize('{"a":9007199254740993}') }
        .to raise_error(Canon::Json::JCS::Error, /I-JSON/)
    end

    it "maps CBOR and RDFC failures onto their Canon error classes" do
      expect { described_class.cbor_canonical_form("\x1c".b) }
        .to raise_error(Canon::CborParseError, /\ACBOR parse error: /)
      expect { described_class.rdfc_canonicalize("_: <urn:p> <urn:o> .") }
        .to raise_error(Canon::NQuadsParseError) { |error|
          expect(error.message).not_to include("N-Quads parse error:")
        }
    end

    it "raises Canon::Error for an unknown format or profile" do
      expect { described_class.canonical_form(:nope, "x") }
        .to raise_error(Canon::Error, /Unsupported format/)
      expect do
        described_class.equivalent(:xml, "<a/>", "<b/>", profile: :bogus)
      end.to raise_error(Canon::Error, /unsupported match profile/)
      expect do
        described_class.equivalent(:json, "{}", "{}", profile: :rendered)
      end.to raise_error(Canon::Error, /unsupported match profile/)
    end
  end

  describe "Ractor safety" do
    before do
      skip RactorSpecSupport.skip_reason if RactorSpecSupport.skip_reason
    end

    it "canonicalizes and digests inside worker Ractors" do
      doc = %(<root b="2" a="1"><item>café</item></root>)
      expected = [
        described_class.canonical_form(:xml, doc),
        described_class.canonical_digest(:xml, doc),
      ].freeze
      worker = Ractor.new(doc) do |input|
        # described_class is an example method the worker cannot capture;
        # the constant is shareable.
        # rubocop:disable-next RSpec/DescribedClass
        [Canon::Native.canonical_form(:xml, input),
         # rubocop:disable-next RSpec/DescribedClass
         Canon::Native.canonical_digest(:xml, input)]
      end
      expect(RactorSpecSupport.result(worker)).to eq(expected)
    end
  end
end
