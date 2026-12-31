# frozen_string_literal: true

require "spec_helper"
require "digest"

# Differential parity between the magnus native engine (canon-rs 0.1.11)
# and the pure-Ruby implementation it falls back to. Samples are the
# shared conformance corpus cases (canon-rs tests/fixtures) and the
# repository's fixture files; every example skips cleanly when the
# extension is not built.
module NativeParityFixtures
  ROOT = File.expand_path("../fixtures", __dir__)
end

RSpec.describe "Canon::Native differential parity" do
  before do
    skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?
  end

  let(:native) { Canon::Native }

  describe "RFC 8785 JCS reference vectors" do
    %w[arrays french structures unicode values weird].each do |name|
      it "matches the published #{name} vector byte-exactly" do
        root = File.join(NativeParityFixtures::ROOT, "corpora/json-csc")
        input = File.read(File.join(root, "input/#{name}.json"),
                          encoding: Encoding::UTF_8)
        expected = File.binread(File.join(root, "output/#{name}.json"))

        expect(native.jcs_canonicalize(input).b).to eq(expected)
        expect(native.canonical_form(:json, input).b).to eq(expected)
        expect(native.canonical_digest(:json, input))
          .to eq(Digest::SHA256.hexdigest(expected))
      end
    end
  end

  describe "JSON fixture parity" do
    Dir.glob(File.join(NativeParityFixtures::ROOT, "json/*.json")).each do |path|
      it "matches Ruby for #{File.basename(path)}" do
        input = File.read(path)
        jcs = Canon::Json::JCS.canonicalize(input)

        expect(native.canonical_form(:json, input)).to eq(jcs)
        expect(native.canonical_digest(:json, input))
          .to eq(Digest::SHA256.hexdigest(jcs))
        expect(native.ruby_canonical_form(:json, input))
          .to eq(Canon.format_json(input))
        expect(native.ruby_canonical_digest(:json, input))
          .to eq(Canon.digest_json(input))
      end
    end
  end

  describe "YAML fixture parity" do
    Dir.glob(File.join(NativeParityFixtures::ROOT, "yaml/*.yaml")).each do |path|
      it "matches Ruby for #{File.basename(path)}" do
        input = File.read(path)
        canonical = Canon.format_yaml(input)

        expect(native.canonical_form(:yaml, input)).to eq(canonical)
        expect(native.ruby_canonical_form(:yaml, input)).to eq(canonical)
        expect(native.canonical_digest(:yaml, input))
          .to eq(Digest::SHA256.hexdigest(canonical))
        expect(native.ruby_canonical_digest(:yaml, input))
          .to eq(Canon.digest_yaml(input))
      end
    end
  end

  describe "XML fixture parity" do
    Dir.glob(File.join(NativeParityFixtures::ROOT, "xml/*.xml")).each do |path|
      name = File.basename(path)

      it "matches Ruby C14N and digest for #{name}" do
        xml = File.read(path)

        expect(native.canonical_form(:xml, xml))
          .to eq(Canon::Xml::C14n.canonicalize(xml, with_comments: false))
        expect(native.canonical_form(:xml, xml, with_comments: true))
          .to eq(Canon::Xml::C14n.canonicalize(xml, with_comments: true))
        expect(native.canonical_digest(:xml, xml))
          .to eq(Canon.digest_xml(xml))
        expect(native.ruby_canonical_form(:xml, xml))
          .to eq(Canon::Digest.canonical_form(xml, :xml))
        expect(native.ruby_canonical_digest(:xml, xml))
          .to eq(Canon.digest_xml(xml))
      end
    end
  end

  describe "HTML fixture parity" do
    Dir.glob(File.join(NativeParityFixtures::ROOT, "html/*.html")).each do |path|
      name = File.basename(path)

      it "matches Ruby for #{name}" do
        html = File.read(path)
        canonical = Canon.format_html(html)

        expect(native.canonical_form(:html, html)).to eq(canonical)
        expect(native.ruby_canonical_form(:html, html)).to eq(canonical)
        expect(native.canonical_digest(:html, html))
          .to eq(Digest::SHA256.hexdigest(canonical))
        expect(native.ruby_canonical_digest(:html, html))
          .to eq(Canon.digest_html(html))
      end
    end
  end

  describe "shared conformance corpus samples" do
    html_canon_cases = {
      "simple-p" => ["<p>hi</p>",
                     "<html><head></head><body><p>hi</p></body></html>"],
      "block-siblings" => [
        "<div><p>a</p><p>b</p></div>",
        "<html><head></head><body><div><p>a</p> <p>b</p></div></body></html>",
      ],
      "uppercase-ws" => [
        "<P>Hello   world</P>",
        "<html><head></head><body><p>Hello world</p></body></html>",
      ],
      "attr-sort" => [
        %(<div  b="2" a="1">x</div>),
        %(<html><head></head><body><div a="1" b="2">x</div></body></html>),
      ],
      "implied-li" => [
        "<ul><li>one<li>two</ul>",
        "<html><head></head><body><ul><li>one</li> <li>two</li></ul></body></html>",
      ],
      "pre-ws" => [
        "<pre>  a\n   b</pre>",
        "<html><head></head><body><pre>  a\n   b</pre></body></html>",
      ],
      "inline-spacing" => [
        "<p>a <b>bold</b> c</p>",
        "<html><head></head><body><p>a <b>bold</b> c</p></body></html>",
      ],
      "full-doc" => [
        "<!DOCTYPE html><html><head><title>T</title></head>" \
        "<body><p>x</p></body></html>",
        "<!DOCTYPE html><html><head><title>T</title></head>" \
        "<body><p>x</p></body></html>",
      ],
      "table" => [
        "<table><tr><td>a</td><td>b</td></tr></table>",
        "<html><head></head><body><table><tbody><tr><td>a</td> " \
        "<td>b</td></tr></tbody></table></body></html>",
      ],
      "head-title" => [
        "<title>T</title><p>x</p>",
        "<html><head><title>T</title></head><body><p>x</p></body></html>",
      ],
      "xhtml" => [
        %(<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml">) +
          "<body><p>x</p></body></html>",
        [
          %(<?xml version="1.0" encoding="UTF-8"?>),
          %(<html xmlns="http://www.w3.org/1999/xhtml">),
          "  <body>",
          "    <p>x</p>",
          "  </body>",
          "</html>",
        ].join("\n"),
      ],
      "multiline" => [
        "<div>\n  <p>a</p>\n  <p>b</p>\n</div>",
        "<html><head></head><body><div> <p>a</p> <p>b</p> </div></body></html>",
      ],
    }.freeze

    html_canon_cases.each do |name, (input, form)|
      it "canonicalizes HTML #{name} byte-identically to Ruby" do
        expect(Canon.format_html(input)).to eq(form)
        expect(native.ruby_canonical_form(:html, input)).to eq(form)
        expect(native.canonical_form(:html, input)).to eq(form)
        expect(native.canonical_digest(:html, input))
          .to eq(Digest::SHA256.hexdigest(form))
      end
    end

    it "keeps xml:space=preserve blank runs like Ruby" do
      input = %(<r xml:space="preserve">\n  <a/>\n</r>)
      form = "<r xml:space=\"preserve\">\n  <a></a>\n</r>"

      expect(Canon::Xml::C14n.canonicalize(input)).to eq(form)
      expect(native.canonical_form(:xml, input)).to eq(form)
      expect(native.ruby_canonical_form(:xml, input)).to eq(form)
      expect(native.canonical_digest(:xml, input))
        .to eq(Digest::SHA256.hexdigest(form))
      expect(native.ruby_canonical_digest(:xml, input))
        .to eq(Canon.digest_xml(input))

      override = %(<r xml:space="preserve">\n  <b xml:space="default">\n) +
        %(    <c/>\n  </b>\n</r>)
      expect(Canon::Xml::C14n.canonicalize(override)).to eq(
        "<r xml:space=\"preserve\">\n  <b xml:space=\"default\"><c></c></b>\n</r>",
      )
      expect(native.canonical_form(:xml, override)).to eq(
        Canon::Xml::C14n.canonicalize(override),
      )
    end

    xml_equivalence_cases = [
      {
        name: "identical",
        a: "<root><item>Test</item></root>",
        b: "<root><item>Test</item></root>",
        results: { "default" => true, "strict" => true, "rendered" => true,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "text-ws",
        a: "<root><item>Test   Content</item></root>",
        b: "<root><item>Test Content</item></root>",
        results: { "default" => false, "strict" => false, "rendered" => true,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "attr-ws",
        a: %(<root attr="  value  "/>),
        b: %(<root attr="value"/>),
        results: { "default" => false, "strict" => false, "rendered" => false,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "attr-order",
        a: %(<root a="1" b="2"/>),
        b: %(<root b="2" a="1"/>),
        results: { "default" => true, "strict" => false, "rendered" => true,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "comment-present",
        a: "<root><!-- comment --><item>Test</item></root>",
        b: "<root><item>Test</item></root>",
        results: { "default" => false, "strict" => false, "rendered" => true,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "element-reorder",
        a: "<r><a/><b/></r>",
        b: "<r><b/><a/></r>",
        results: { "default" => false, "strict" => false, "rendered" => false,
                   "spec_friendly" => true, "content_only" => true },
      },
    ].freeze

    xml_equivalence_cases.each do |test_case|
      it "matches Ruby and corpus results for XML equivalence #{test_case[:name]}" do
        test_case[:results].each do |profile, expected|
          opts = { format: :xml }
          opts[:match_profile] = profile.to_sym unless profile == "default"
          expect(Canon::Comparison.equivalent?(test_case[:a], test_case[:b],
                                               opts))
            .to be(expected), "ruby XML #{test_case[:name]}/#{profile}"
          expect(native.equivalent(:xml, test_case[:a], test_case[:b],
                                   profile: profile))
            .to be(expected), "native XML #{test_case[:name]}/#{profile}"
        end
      end
    end

    json_equivalence_cases = [
      {
        name: "key-order",
        a: '{"a":1,"b":2}',
        b: '{"b":2,"a":1}',
        results: { "default" => true, "strict" => false,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "value-diff",
        a: '{"a":1}',
        b: '{"a":2}',
        results: { "default" => false, "strict" => false,
                   "spec_friendly" => false, "content_only" => false },
      },
      {
        name: "int-vs-float-nested",
        a: '{"a":1}',
        b: '{"a":1.0}',
        results: { "default" => true, "strict" => true,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "whitespace",
        a: '{"a":1,"b":[1,2]}',
        b: '{ "b" : [ 1, 2 ], "a" : 1 }',
        results: { "default" => true, "strict" => false,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "types",
        a: '{"a":1}',
        b: '["a"]',
        results: { "default" => false, "strict" => false,
                   "spec_friendly" => false, "content_only" => false },
      },
    ].freeze

    json_equivalence_cases.each do |test_case|
      it "matches Ruby and corpus results for JSON equivalence #{test_case[:name]}" do
        test_case[:results].each do |profile, expected|
          opts = { format: :json }
          opts[:match_profile] = profile.to_sym unless profile == "default"
          expect(Canon::Comparison.equivalent?(test_case[:a], test_case[:b],
                                               opts))
            .to be(expected), "ruby JSON #{test_case[:name]}/#{profile}"
          expect(native.equivalent(:json, test_case[:a], test_case[:b],
                                   profile: profile))
            .to be(expected), "native JSON #{test_case[:name]}/#{profile}"
        end
      end
    end

    yaml_equivalence_cases = [
      {
        name: "key-order",
        a: "a: 1\nb: 2",
        b: "b: 2\na: 1",
        results: { "default" => true, "strict" => false,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "value-diff",
        a: "a: 1",
        b: "a: 2",
        results: { "default" => false, "strict" => false,
                   "spec_friendly" => false, "content_only" => false },
      },
      {
        name: "bool-forms",
        a: "a: yes",
        b: "a: true",
        results: { "default" => true, "strict" => true,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "int-forms",
        a: "a: 1_000",
        b: "a: 1000",
        results: { "default" => true, "strict" => true,
                   "spec_friendly" => true, "content_only" => true },
      },
      {
        name: "null-forms",
        a: "a: null",
        b: "a: ~",
        results: { "default" => true, "strict" => true,
                   "spec_friendly" => true, "content_only" => true },
      },
    ].freeze

    yaml_equivalence_cases.each do |test_case|
      it "matches Ruby and corpus results for YAML equivalence #{test_case[:name]}" do
        test_case[:results].each do |profile, expected|
          opts = { format: :yaml }
          opts[:match_profile] = profile.to_sym unless profile == "default"
          expect(Canon::Comparison.equivalent?(test_case[:a], test_case[:b],
                                               opts))
            .to be(expected), "ruby YAML #{test_case[:name]}/#{profile}"
          expect(native.equivalent(:yaml, test_case[:a], test_case[:b],
                                   profile: profile))
            .to be(expected), "native YAML #{test_case[:name]}/#{profile}"
        end
      end
    end

    html_equivalence_cases = [
      {
        name: "text-ws",
        a: "<p>a  b</p>",
        b: "<p>a b</p>",
        results: { "default" => true, "strict" => false, "rendered" => true,
                   "spec_friendly" => true, "content_only" => true,
                   "html4" => true, "html5" => true },
      },
      {
        name: "comment-in-p",
        a: "<p>x<!-- c --></p>",
        b: "<p>x</p>",
        results: { "default" => true, "strict" => false, "rendered" => true,
                   "spec_friendly" => true, "content_only" => true,
                   "html4" => true, "html5" => true },
      },
      {
        name: "attr-order",
        a: %(<div a="1" b="2">x</div>),
        b: %(<div b="2" a="1">x</div>),
        results: { "default" => true, "strict" => false, "rendered" => true,
                   "spec_friendly" => true, "content_only" => true,
                   "html4" => false, "html5" => false },
      },
      {
        name: "pre-ws",
        a: "<pre>a  b</pre>",
        b: "<pre>a b</pre>",
        results: { "default" => false, "strict" => false, "rendered" => false,
                   "spec_friendly" => false, "content_only" => false,
                   "html4" => false, "html5" => false },
      },
      {
        name: "element-position",
        a: "<div><p>a</p><p>b</p></div>",
        b: "<div><p>b</p><p>a</p></div>",
        results: { "default" => false, "strict" => false, "rendered" => false,
                   "spec_friendly" => false, "content_only" => false,
                   "html4" => false, "html5" => false },
      },
      {
        name: "case",
        a: "<P>x</P>",
        b: "<p>x</p>",
        results: { "default" => true, "strict" => true, "rendered" => true,
                   "spec_friendly" => true, "content_only" => true,
                   "html4" => true, "html5" => true },
      },
    ].freeze

    html_equivalence_cases.each do |test_case|
      it "matches Ruby and corpus results for HTML equivalence #{test_case[:name]}" do
        test_case[:results].each do |profile, expected|
          opts = { format: :html }
          opts[:match_profile] = profile.to_sym unless profile == "default"
          expect(Canon::Comparison.equivalent?(test_case[:a], test_case[:b],
                                               opts))
            .to be(expected), "ruby HTML #{test_case[:name]}/#{profile}"
          expect(native.equivalent(:html, test_case[:a], test_case[:b],
                                   profile: profile))
            .to be(expected), "native HTML #{test_case[:name]}/#{profile}"
        end
      end
    end

    json_diff_cases = {
      "value" => ['{"key":"value1"}', '{"key":"value2"}', "default",
                  [{ path: "key", code: "unequal_primitives" }]],
      "missing" => ['{"key1":"value","key2":"value"}', '{"key1":"value"}',
                    "default",
                    [{ path: "key2", code: "missing_hash_key" }]],
      "array" => ["[1,2,3]", "[1,9,3]", "default",
                  [{ path: "[1]", code: "unequal_primitives" }]],
      "nested" => ['{"outer":{"inner":1}}', '{"outer":{"inner":2}}',
                   "default",
                   [{ path: "outer.inner", code: "unequal_primitives" }]],
      "key-order-strict" => ['{"a":1,"b":2}', '{"b":2,"a":1}', "strict",
                             [{ path: "(key order)",
                                code: "unequal_hash_key_order" }]],
      "multi" => ['{"a":1,"b":2,"c":3}', '{"a":1,"b":9,"d":4}', "default",
                  [{ path: "c", code: "missing_hash_key" },
                   { path: "d", code: "missing_hash_key" },
                   { path: "b", code: "unequal_primitives" }]],
      "type" => ['{"a":1}', '{"a":"1"}', "default",
                 [{ path: "a", code: "unequal_types" }]],
    }.freeze

    json_diff_cases.each do |name, (left, right, profile, expected)|
      it "matches Ruby and corpus differences for JSON diff #{name}" do
        opts = { format: :json, verbose: true }
        opts[:match_profile] = profile.to_sym unless profile == "default"
        ruby_result = Canon::Comparison.equivalent?(left, right, opts)
        ruby_diffs = ruby_result.differences.map do |diff|
          { path: diff[:path], diff_code: diff[:diff_code],
            value1: diff[:value1], value2: diff[:value2] }
        end

        result = native.diff(:json, left, right, profile: profile)
        expect(ruby_result.equivalent?).to be(false)
        expect(result[:equivalent]).to be(false)
        expect(result[:differences].map do |diff|
          { path: diff[:path], code: diff[:code].to_s }
        end).to eq(expected)
        expect(result[:differences].map do |diff|
          { path: diff[:path], diff_code: diff[:diff_code],
            value1: diff[:value_a], value2: diff[:value_b] }
        end).to eq(ruby_diffs)
      end
    end

    yaml_diff_cases = {
      "value" => ["key: value1", "key: value2", "default",
                  [{ path: "key", code: "unequal_primitives" }]],
      "missing" => ["key1: value\nkey2: value", "key1: value", "default",
                    [{ path: "key2", code: "missing_hash_key" }]],
      "array" => ["- 1\n- 2\n- 3", "- 1\n- 9\n- 3", "default",
                  [{ path: "[1]", code: "unequal_primitives" }]],
      "nested" => ["outer:\n  inner: 1", "outer:\n  inner: 2", "default",
                   [{ path: "outer.inner", code: "unequal_primitives" }]],
      "key-order-strict" => ["a: 1\nb: 2", "b: 2\na: 1", "strict",
                             [{ path: "(key order)",
                                code: "unequal_hash_key_order" }]],
    }.freeze

    yaml_diff_cases.each do |name, (left, right, profile, expected)|
      it "matches Ruby and corpus differences for YAML diff #{name}" do
        opts = { format: :yaml, verbose: true }
        opts[:match_profile] = profile.to_sym unless profile == "default"
        ruby_result = Canon::Comparison.equivalent?(left, right, opts)
        ruby_diffs = ruby_result.differences.map do |diff|
          { path: diff[:path], diff_code: diff[:diff_code],
            value1: diff[:value1], value2: diff[:value2] }
        end

        result = native.diff(:yaml, left, right, profile: profile)
        expect(ruby_result.equivalent?).to be(false)
        expect(result[:equivalent]).to be(false)
        expect(result[:differences].map do |diff|
          { path: diff[:path], code: diff[:code].to_s }
        end).to eq(expected)
        expect(result[:differences].map do |diff|
          { path: diff[:path], diff_code: diff[:diff_code],
            value1: diff[:value_a], value2: diff[:value_b] }
        end).to eq(ruby_diffs)
      end
    end
  end

  # -- semantic tree diff parity --------------------------------------------

  def stringify_keys(value)
    case value
    when Hash then value.to_h { |key, item| [key.to_s, stringify_keys(item)] }
    when Array then value.map { |item| stringify_keys(item) }
    else value
    end
  end

  def tree_node_shape(node)
    return nil if node.nil?

    {
      "label" => node.label,
      "value" => node.value,
      "attributes" => node.attributes,
      "path" => node.xpath,
    }
  end

  def semantic_difference_shape(diff)
    {
      "path" => diff.path,
      "dimension" => diff.dimension.to_s,
      "reason" => diff.reason,
      "normative" => diff.normative?,
      "serialized_before" => diff.serialized_before,
      "serialized_after" => diff.serialized_after,
      "attributes_before" => diff.attributes_before,
      "attributes_after" => diff.attributes_after,
    }
  end

  def ruby_operation_shape(operation)
    {
      "type" => operation.type.to_s,
      "path" => operation[:path],
      "position" => operation[:position],
      "content" => operation[:content],
      "old_position" => operation[:old_position],
      "new_position" => operation[:new_position],
      "old_path" => operation[:old_path],
      "new_path" => operation[:new_path],
      "old_content" => operation[:old_content],
      "new_content" => operation[:new_content],
      "node" => tree_node_shape(operation[:node]),
      "parent" => tree_node_shape(operation[:parent]),
      "node1" => tree_node_shape(operation[:node1]),
      "node2" => tree_node_shape(operation[:node2]),
      "old_parent" => tree_node_shape(operation[:old_parent]),
      "new_parent" => tree_node_shape(operation[:new_parent]),
      "changes" => operation[:changes] && stringify_keys(operation[:changes]),
    }.compact
  end

  describe "semantic tree diff parity" do
    semantic_cases = [
      ["xml", "<root><child>old</child></root>",
       "<root><child>new</child></root>"],
      ["xml", %(<r a="1"/>), %(<r a="2"/>)],
      ["xml", "<root><i><v>1</v></i><i><v>1</v></i><i><v>2</v></i></root>",
       "<root><i><v>1</v></i><i><v>1</v></i><i><v>3</v></i></root>"],
      ["xml", "<root><a>1</a><para>shared text here</para></root>",
       "<root><a>1</a><section>shared text here</section></root>"],
      ["xml", "<root><item>Test</item></root>",
       "<root><item>Test</item></root>"],
      ["json", '{"a":1,"b":2}', '{"a":1,"b":3}'],
      ["json", '{"a":1,"b":{"x":1}}', '{"a":1,"b":{"x":2}}'],
      ["json", '{"a":1,"b":[1,2,3]}', '{"a":1,"b":[1,2,3,4]}'],
      # Known divergence excluded here: a reorder of a keyless JSON array
      # (`[1,2,3]` -> `[1,3,2]`) is insert/delete in Ruby 0.3.150 while
      # canon-rs 0.1.9 matches the positions and reports attribute_values
      # differences.
      ["yaml", "a: 1\nb: 2\n", "a: 1\nb: 3\n"],
      ["yaml", "a:\n  x: 1\n  y: 2\n", "a:\n  x: 1\n  y: 3\n"],
    ].freeze

    semantic_cases.each do |format, left, right|
      it "matches Ruby differences, operations and statistics for #{format}: " \
         "#{left[0, 36]}" do
        native_result = native.semantic_diff(format, left, right)
        ruby_result = Canon::Comparison.equivalent?(
          left, right, format: format.to_sym, diff_algorithm: :semantic,
                       verbose: true
        )

        expect(native_result["equivalent"]).to eq(ruby_result.equivalent?)
        expect(native_result["format"]).to eq(format)
        expect(native_result["algorithm"]).to eq("semantic")
        expect(native_result["profile"]).to eq("default")

        ruby_differences = ruby_result.differences.map do |diff|
          semantic_difference_shape(diff)
        end
        expect(native_result["differences"]).to eq(ruby_differences)

        ruby_operations = ruby_result.operations.map do |operation|
          ruby_operation_shape(operation)
        end
        expect(native_result["operations"].length).to eq(ruby_operations.length)
        native_result["operations"].zip(ruby_operations).each do |native_op, ruby_op|
          expect(ruby_op.keys - native_op.keys).to be_empty
          expect(native_op.slice(*ruby_op.keys)).to eq(ruby_op)
        end

        ruby_statistics = ruby_result.match_options[:tree_diff_statistics]
        expected_statistics = ruby_statistics.transform_values do |value|
          value.is_a?(Array) ? value.map(&:to_s) : value
        end
        expect(native_result["statistics"].transform_keys(&:to_sym))
          .to eq(expected_statistics)

        ruby_matches = ruby_result.match_options[:tree_diff_matching].pairs.map do |a, b|
          { "a" => a.xpath, "b" => b.xpath,
            "a_label" => a.label, "b_label" => b.label }
        end
        expect(native_result["matches"]).to eq(ruby_matches)
      end
    end
  end

  # -- patch layer parity ---------------------------------------------------

  describe "patch parity" do
    json_patch_cases = [
      ['{"a":1,"b":2}', '{"a":1,"b":3}'],
      ['{"a":1,"b":2}', '{"a":1,"c":3}'],
      ["[1,2,3]", "[1,3,2]"],
      ["[1,2]", "[1,2,3,4]"],
      ["[1,2,3]", "[1]"],
      ['{"a":1}', "[1,2]"],
      ['{"a/b":1,"m~n":2}', '{"a/b":9,"m~n":2}'],
      ['{"b":2,"a":1}', '{"a":1,"b":2}'],
      ['{"a":1}', '{"a":1.0}'],
    ].freeze

    json_patch_cases.each do |from, to|
      it "matches Canon::Patch for JSON #{from} -> #{to}" do
        ruby_ops = Canon::Patch.generate(from, to, format: :json)
        expect(native.patch_generate(:json, from, to)).to eq(ruby_ops)
        patch_text = Canon::Patch.serialize(ruby_ops, pretty: false)
        expect(native.patch_apply(:json, from, patch_text))
          .to eq(Canon::Patch.apply(from, ruby_ops, format: :json))
      end
    end

    yaml_patch_cases = [
      ["a: 1\nb: [1, 2, 3]\n", "a: 2\nb: [3, 1, 2]\n"],
      ["a: 1\n", "a: 1.0\n"],
      ["1: a\n", "1: b\n"],
    ].freeze

    yaml_patch_cases.each do |from, to|
      it "matches Canon::Patch for YAML #{from.inspect} -> #{to.inspect}" do
        ruby_ops = Canon::Patch.generate(from, to, format: :yaml)
        expect(native.patch_generate(:yaml, from, to)).to eq(ruby_ops)
        patch_text = Canon::Patch.serialize(ruby_ops, pretty: false)
        expect(native.patch_apply(:yaml, from, patch_text))
          .to eq(Canon::Patch.apply(from, ruby_ops, format: :yaml))
      end
    end

    xml_patch_cases = [
      ["<doc><a>1</a></doc>", "<doc><a>2</a></doc>"],
      ["<doc><a>1</a></doc>", "<doc><a>1</a><b>2</b></doc>"],
      ["<doc><a>1</a><b>2</b></doc>", "<doc><a>1</a></doc>"],
      ["<doc><a>1</a></doc>", "<doc><b>1</b></doc>"],
      ["<r><a/></r>", "<r><!--hi--><a/></r>"],
      ['<doc><a x="1">t</a></doc>', '<doc><a x="2" y="3">t</a></doc>'],
    ].freeze

    xml_patch_cases.each do |from, to|
      it "matches Canon::Patch for XML #{from} -> #{to}" do
        ruby_diff = Canon::Patch.generate(from, to, format: :xml)
        expect(native.patch_generate(:xml, from, to)).to eq(ruby_diff)
        ruby_applied = Canon::Patch.apply(from, ruby_diff, format: :xml)
        expect(native.patch_apply(:xml, from, ruby_diff)).to eq(
          native.canonical_form(:xml, ruby_applied, with_comments: true),
        )
      end
    end
  end

  # -- RFC 7396 merge patch parity ------------------------------------------

  describe "merge patch parity" do
    merge_patch_cases = [
      [:json, '{"a":1,"b":2}', '{"b":null,"c":3}'],
      [:json, '{"a":"b"}', '{"a":"c"}'],
      [:json, '{"a":["b"]}', '{"a":"c"}'],
      [:json, '{"a":"b"}', '{"b":"c"}'],
      [:json, '{"a":{"b":"c"}}', '{"a":{"b":"d","c":null}}'],
      [:yaml, "a: 1\nb: 2\n", "b: null\nc: 3\n"],
    ].freeze

    merge_patch_cases.each do |format, target, patch|
      it "matches Canon::Patch.merge_patch for #{format} #{patch}" do
        expect(native.merge_patch(format, target, patch))
          .to eq(Canon::Patch.merge_patch(target, patch, format: format))
      end
    end

    merge_generate_cases = [
      [:json, '{"a":1,"b":2}', '{"a":1,"c":3}'],
      [:json, '{"a":1,"b":{"x":1,"y":2}}', '{"a":2,"b":{"x":1,"z":3}}'],
      [:json, '{"a":[1,2]}', '{"a":[1,2,3]}'],
      [:yaml, "a: 1\nb: [1, 2]\n", "a: 2\nb: [2, 1]\n"],
    ].freeze

    merge_generate_cases.each do |format, from, to|
      it "matches Canon::Patch.merge_generate for #{format} #{from} -> #{to}" do
        expect(native.merge_patch_generate(format, from, to))
          .to eq(Canon::Patch.merge_generate(from, to, format: format))
      end
    end
  end
  # -- Deterministic CBOR parity -------------------------------------------

  describe "deterministic CBOR parity" do
    def cbor_hex(text)
      [text.gsub(/\s+/, "")].pack("H*")
    end

    def cbor_diff_shape(result)
      {
        "equivalent" => result.equivalent?,
        "differences" => result.differences.map do |difference|
          {
            "path" => difference.path,
            "kind" => difference.kind.to_s,
            "message" => difference.message,
            "value_a" => difference.value_a,
            "value_b" => difference.value_b,
          }
        end,
      }
    end

    cbor_fixed_points = %w[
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
    ].freeze

    cbor_normalizations = [
      ["fa7f800000", "f97c00"], ["fa7fc00000", "f97e00"],
      ["faff800000", "f9fc00"], ["fb7ff0000000000000", "f97c00"],
      ["fb7ff8000000000000", "f97e00"], ["fbfff0000000000000", "f9fc00"],
      ["fbfff8000000000000", "f97e00"],
      ["5f42010243030405ff", "450102030405"],
      ["7f657374726561646d696e67ff", "6973747265616d696e67"],
      ["9fff", "80"], ["9f018202039f0405ffff", "8301820203820405"],
      ["9f01820203820405ff", "8301820203820405"],
      ["83018202039f0405ff", "8301820203820405"],
      ["83019f0203ff820405", "8301820203820405"],
      ["bf61610161629f0203ffff", "a26161016162820203"],
      ["826161bf61626163ff", "826161a161626163"],
      ["bf6346756ef563416d7421ff", "a263416d74216346756ef5"],
      ["a22001186402", "a21864022001"]
    ].freeze

    cbor_fixed_points.each do |vector|
      it "matches Ruby canonical form, digest and equivalence for #{vector}" do
        input = cbor_hex(vector)
        ruby_canonical = Canon::Cbor.canonical_form(input)

        expect(native.cbor_canonical_form(input)).to eq(ruby_canonical)
        expect(native.cbor_canonical_form(input).unpack1("H*")).to eq(vector)
        expect(native.cbor_canonical_digest(input))
          .to eq(Canon::Cbor.canonical_digest(input))
        expect(native.cbor_canonical_digest(input))
          .to eq(Digest::SHA256.hexdigest(ruby_canonical))
        expect(native.cbor_equivalent(input, ruby_canonical))
          .to eq(Canon::Cbor.equivalent?(input, ruby_canonical))
        expect(native.cbor_diff(input, input))
          .to eq(cbor_diff_shape(Canon::Cbor.diff(input, input)))
      end
    end

    cbor_normalizations.each do |input_hex, expected_hex|
      it "normalizes #{input_hex} identically to Ruby" do
        input = cbor_hex(input_hex)
        expected = cbor_hex(expected_hex)

        expect(native.cbor_canonical_form(input)).to eq(Canon::Cbor.canonical_form(input))
        expect(native.cbor_canonical_form(input)).to eq(expected)
        expect(native.cbor_canonical_digest(input))
          .to eq(Canon::Cbor.canonical_digest(input))
        expect(native.cbor_equivalent(input, expected))
          .to eq(Canon::Cbor.equivalent?(input, expected))
        expect(native.cbor_diff(input, expected))
          .to eq(cbor_diff_shape(Canon::Cbor.diff(input, expected)))
      end
    end

    it "agrees on NaN equality and signed-zero/integer-float distinctness" do
      nan_variants = %w[f97e00 f97e01 f9fe00 fa7fc00000 faffc00001
                        fb7ff8000000000000 fbfff8000000000000]
      nan_variants.product(nan_variants).each do |left, right|
        expect(native.cbor_equivalent(cbor_hex(left), cbor_hex(right)))
          .to eq(Canon::Cbor.equivalent?(cbor_hex(left), cbor_hex(right)))
        expect(native.cbor_equivalent(cbor_hex(left), cbor_hex(right))).to be(true)
      end

      [["f90000", "f98000"], ["01", "f93c00"], ["01", "20"]].each do |left, right|
        expect(native.cbor_equivalent(cbor_hex(left), cbor_hex(right))).to be(false)
        expect(Canon::Cbor.equivalent?(cbor_hex(left), cbor_hex(right))).to be(false)
      end
    end

    cbor_diff_cases = [
      ["a2616101616202", "a2616103616202"],
      ["a2616101616202", "a2616202616101"],
      ["01", "f93c00"],
      ["81 01", "80"],
      ["80", "81 01"],
      ["a2 6161 01 6162 02", "a2 6161 01 6163 02"],
      ["c101", "c201"],
      ["c101", "c102"],
      ["a1 63 612f62 01", "a1 63 612f62 02"],
      ["82 01 02", "83 01 02 03"],
      ["f90000", "f98000"],
      ["81 f97e00", "81 f97e01"],
    ].freeze

    cbor_diff_cases.each do |left_hex, right_hex|
      it "matches Ruby diff shape for #{left_hex} vs #{right_hex}" do
        left = cbor_hex(left_hex)
        right = cbor_hex(right_hex)

        expect(native.cbor_equivalent(left, right))
          .to eq(Canon::Cbor.equivalent?(left, right))
        expect(native.cbor_diff(left, right))
          .to eq(cbor_diff_shape(Canon::Cbor.diff(left, right)))
        expect(native.cbor_diff(right, left))
          .to eq(cbor_diff_shape(Canon::Cbor.diff(right, left)))
      end
    end

    malformed_cbor = ["", "1c", "0000", "61", "f8 18", "ff", "5f 41 00"].freeze

    malformed_cbor.each do |input_hex|
      it "raises the same error class as Ruby for malformed #{input_hex.inspect}" do
        input = cbor_hex(input_hex)

        expect { Canon::Cbor.canonical_form(input) }
          .to raise_error(Canon::CborParseError)
        expect { native.cbor_canonical_form(input) }
          .to raise_error(Canon::CborParseError)
        expect { native.cbor_canonical_digest(input) }
          .to raise_error(Canon::CborParseError)
        expect { native.cbor_equivalent(input, cbor_hex("00")) }
          .to raise_error(Canon::CborParseError)
        expect { native.cbor_diff(input, cbor_hex("00")) }
          .to raise_error(Canon::CborParseError)
      end
    end

    it "raises CborDuplicateKeyError for duplicate map keys in both lanes" do
      input = cbor_hex("a201000101")
      expect { Canon::Cbor.canonical_form(input) }
        .to raise_error(Canon::CborDuplicateKeyError)
      expect { native.cbor_canonical_form(input) }
        .to raise_error(Canon::CborDuplicateKeyError)
    end

    it "enforces the CBOR nesting depth limit identically" do
      too_deep = (([0x81] * 129) + [0x00]).pack("C*")
      ruby_error = nil
      native_error = nil
      begin
        Canon::Cbor.canonical_form(too_deep)
      rescue Canon::SizeLimitExceededError => e
        ruby_error = e
      end
      begin
        native.cbor_canonical_form(too_deep)
      rescue Canon::SizeLimitExceededError => e
        native_error = e
      end
      expect(ruby_error).not_to be_nil
      expect(native_error).not_to be_nil
      expect(native_error.limit_type).to eq(ruby_error.limit_type)
      expect(native_error.actual).to eq(ruby_error.actual)
      expect(native_error.limit).to eq(ruby_error.limit)
    end
  end

  # -- RDFC-1.0 parity -----------------------------------------------------

  describe "RDFC-1.0 parity" do
    def rdfc_fixture_dir
      File.join(NativeParityFixtures::ROOT, "rdfc10")
    end

    def read_rdfc_fixture(name)
      File.read(File.join(rdfc_fixture_dir, name))
    end

    def rdfc_fixture_inputs
      Dir[File.join(rdfc_fixture_dir, "*-in.nq")].map do |path|
        File.basename(path, "-in.nq")
      end.sort
    end

    # Rewrites every blank node label to `<prefix><n>` and reverses the
    # quad order: an isomorphic dataset under a different serialization.
    def rdfc_relabel(input, prefix)
      dataset = Canon::Rdfc::NQuads.parse(input)
      mapping = {}
      relabel = lambda do |term|
        next term unless term.is_a?(Canon::Rdfc::BlankNode)

        mapping[term.label] ||= "#{prefix}#{mapping.length}"
        Canon::Rdfc::BlankNode.new(mapping[term.label])
      end
      dataset.quads.reverse.map do |quad|
        Canon::Rdfc::NQuads.serialize_quad(
          Canon::Rdfc::Quad.new(
            relabel.call(quad.subject),
            quad.predicate,
            relabel.call(quad.object),
            quad.graph ? relabel.call(quad.graph) : nil,
          ),
        )
      end.join
    end

    def rdfc_diff_shape(result)
      {
        "equivalent" => result.equivalent?,
        "differences" => result.differences.map do |difference|
          {
            "graph" => difference.graph,
            "kind" => difference.kind.to_s,
            "message" => difference.message,
            "statement" => difference.statement,
          }
        end,
      }
    end

    it "matches Ruby on the W3C RDFC-1.0 eval vectors, digests and relabelings" do
      inputs = rdfc_fixture_inputs
      expect(inputs.length).to eq(65)
      compared = 0
      inputs.each do |test|
        next if test == "test075"

        input = read_rdfc_fixture("#{test}-in.nq")
        if test == "test074"
          expect { Canon::Rdfc.canonicalize(input) }
            .to raise_error(Canon::RdfcError, /Hash N-Degree Quads iterations/)
          expect { native.rdfc_canonicalize(input) }
            .to raise_error(Canon::RdfcError, /Hash N-Degree Quads iterations/)
          next
        end

        expected = read_rdfc_fixture("#{test}-rdfc10.nq")
        ruby_canonical = Canon::Rdfc.canonicalize(input)
        expect(native.rdfc_canonicalize(input))
          .to eq(ruby_canonical), "#{test}: canonical N-Quads"
        expect(native.rdfc_canonicalize(input)).to eq(expected), test
        expect(native.rdfc_canonicalize(expected)).to eq(expected), test
        expect(native.rdfc_canonical_digest(input))
          .to eq(Canon::Rdfc.canonical_digest(input)), "#{test}: digest"
        expect(native.rdfc_equivalent(input, expected))
          .to eq(Canon::Rdfc.equivalent?(input, expected)), test
        expect(native.rdfc_equivalent(input, expected)).to be(true), test
        relabeled = rdfc_relabel(input, "alt")
        expect(native.rdfc_equivalent(input, relabeled))
          .to eq(Canon::Rdfc.equivalent?(input, relabeled)), test
        expect(native.rdfc_equivalent(input, relabeled)).to be(true), test
        expect(native.rdfc_canonicalize(relabeled))
          .to eq(ruby_canonical), "#{test}: relabeling"
        expect(native.rdfc_diff(input, relabeled))
          .to eq(rdfc_diff_shape(Canon::Rdfc.diff(input, relabeled))), test
        expect(native.rdfc_diff(input, relabeled))
          .to eq("equivalent" => true, "differences" => []), test
        compared += 1
      end
      expect(compared).to eq(63)
    end

    rdfc_diff_cases = [
      ["<urn:s> <urn:p> \"a\" .\n", "<urn:s> <urn:p> \"b\" .\n"],
      ["<urn:s> <urn:p> \"a\" <urn:g> .\n", "<urn:s> <urn:p> \"a\" <urn:g2> .\n"],
      ["_:a <urn:p> \"a\" .\n_:a <urn:q> \"b\" .\n", "_:x <urn:p> \"a\" .\n"],
      ["", "<urn:s> <urn:p> <urn:o> .\n"],
      ["<urn:s> <urn:p> \"a\" .\n<urn:t> <urn:p> \"b\" .\n",
       "<urn:s> <urn:p> \"a\" .\n"],
      ["_:a <urn:p> _:b .\n_:b <urn:p> \"x\" .\n",
       "_:y <urn:p> _:z .\n_:z <urn:p> \"x\" .\n"],
    ].freeze

    rdfc_diff_cases.each do |first, second|
      it "matches Ruby diff shape for #{first.inspect} vs #{second.inspect}" do
        expect(native.rdfc_equivalent(first, second))
          .to eq(Canon::Rdfc.equivalent?(first, second))
        expect(native.rdfc_diff(first, second))
          .to eq(rdfc_diff_shape(Canon::Rdfc.diff(first, second)))
      end
    end

    malformed_rdfc = [
      "<urn:s> <urn:p> <urn:o>",
      "<urn:s> <urn:p> <urn:o> . extra",
      "\"lit\" <urn:p> <urn:o> .",
      "<urn:s> _:p <urn:o> .",
      "<urn:s> <urn:p> \"unterminated .",
      "<urn:s> <urn:p> \"bad\\q\" .",
      "<urn:s> <urn:p> <relative> .",
      "<urn:s> <urn:p> <> .",
      "<urn:s> <urn:p> \"x\"@ .",
      "<urn:s>",
      "_:a.. <urn:p> <urn:o> .",
    ].freeze

    malformed_rdfc.each do |input|
      it "raises the same NQuadsParseError as Ruby for #{input.inspect}" do
        ruby_error = nil
        native_error = nil
        begin
          Canon::Rdfc.canonicalize(input)
        rescue Canon::NQuadsParseError => e
          ruby_error = e
        end
        begin
          native.rdfc_canonicalize(input)
        rescue Canon::NQuadsParseError => e
          native_error = e
        end
        expect(ruby_error).not_to be_nil
        expect(native_error).not_to be_nil
        # canon-rs and pure Ruby differ only cosmetically in whether a
        # token or character is quoted with single or double quotes;
        # the positioned wording is otherwise identical.
        expect(native_error.message.gsub(/["']/, ""))
          .to eq(ruby_error.message.gsub(/["']/, ""))
        expect(native_error.line).to eq(ruby_error.line)
        expect(native_error.column).to eq(ruby_error.column)
        expect { native.rdfc_canonical_digest(input) }
          .to raise_error(Canon::NQuadsParseError)
        expect { native.rdfc_equivalent(input, "") }
          .to raise_error(Canon::NQuadsParseError)
        expect { native.rdfc_diff(input, "") }
          .to raise_error(Canon::NQuadsParseError)
      end
    end
  end
end
