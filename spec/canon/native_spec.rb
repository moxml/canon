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
      ]
      expect(described_class.methods).to include(*entry_points)
    end

    it "defines a named error class" do
      expect(described_class::NotBuiltError.ancestors)
        .to include(StandardError)
    end

    it "loads without the extension, keeps pure-Ruby APIs working, and raises NotBuiltError with build instructions" do
      lib = File.expand_path("../../lib", __dir__)
      script = <<~'RUBY'
        require "canon"
        abort "expected unavailable" unless Canon::Native.available? == false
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
      RUBY
      env = { "CANON_NATIVE_LIB" => File.join(Dir.tmpdir, "missing-canon-native.bundle") }
      out, status = Open3.capture2e(env, RbConfig.ruby, "-I", lib, "-e", script)
      expect(status.success?).to be(true), out
      expect(out).to include("not-built-ok")
      expect(out).to include("semantic-not-built-ok")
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

    it "refuses XML and HTML with Canon::Error" do
      expect do
        described_class.merge(:xml, "<r/>", "<r/>", "<r/>")
      end.to raise_error(Canon::Error, /Unsupported merge format/)
      expect do
        described_class.merge(:html, "<p>a</p>", "<p>b</p>", "<p>c</p>")
      end.to raise_error(Canon::Error, /Unsupported merge format/)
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
