# frozen_string_literal: true

require "spec_helper"
require "digest"

# Differential parity between the magnus native engine (canon-rs 0.1.13)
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

  # -- Exclusive C14N and C14N 1.1 node-set subset parity -------------------

  describe "exclusive C14N and subset parity" do
    def exc_c14n_fixture_dir
      File.join(NativeParityFixtures::ROOT, "corpora/exc-c14n")
    end

    it "matches Ruby ExclusiveC14n on the W3C exc-c14n suite corpus" do
      dir = exc_c14n_fixture_dir
      cases = Dir[File.join(dir, "*.xml")]
      expect(cases.length).to eq(21)
      cases.each do |path|
        base = File.basename(path, ".xml")
        xml = File.read(path)
        ns_file = File.join(dir, "#{base}.ns")
        prefixes = File.exist?(ns_file) ? File.read(ns_file).split : []
        xpath_file = File.join(dir, "#{base}.xpath")
        xpath = File.exist?(xpath_file) ? File.read(xpath_file).strip : nil

        pure = Canon::Xml::ExclusiveC14n.canonicalize(
          xml, inclusive_ns_prefixes: prefixes, xpath: xpath, native: false
        )
        expect(native.xml_excl_c14n(
                 xml, inclusive_ns_prefixes: prefixes, xpath: xpath
               )).to eq(pure), base
        expect(Canon::Xml::ExclusiveC14n.canonicalize(
                 xml, inclusive_ns_prefixes: prefixes, xpath: xpath
               )).to eq(pure), base
      end
    end

    it "matches Ruby for exclusive C14N options, comments and refusals" do
      xml = %(<r xmlns:a="urn:a" xmlns:b="urn:b"><a:x b:y="1"/></r>)
      [
        {},
        { inclusive_ns_prefixes: ["a"] },
        { inclusive_ns_prefixes: ["#default"] },
      ].each do |options|
        expect(native.xml_excl_c14n(xml, **options))
          .to eq(Canon::Xml::ExclusiveC14n.canonicalize(xml, **options,
                                                             native: false))
      end
      comment_doc = "<r><!-- c -->x</r>"
      expect(native.xml_excl_c14n(comment_doc, with_comments: true))
        .to eq(Canon::Xml::ExclusiveC14n.canonicalize(
                 comment_doc, with_comments: true, native: false
               ))
      expect(native.xml_excl_c14n(comment_doc))
        .to eq(Canon::Xml::ExclusiveC14n.canonicalize(comment_doc,
                                                      native: false))
      expect { native.xml_excl_c14n("<root><a></root>") }
        .to raise_error(Canon::Error, /XML parse error/)
      expect do
        Canon::Xml::ExclusiveC14n.canonicalize("<root><a></root>",
                                               native: true)
      end.to raise_error(Canon::Error, /XML parse error/)
    end

    subset_cases = [
      ["<root><a>1</a><b>2</b></root>", "//b", false],
      ["<root><a>1</a><b>2</b></root>", "/root/b", false],
      ["<root><item>a</item><item>b</item></root>", "//item", false],
      ["<root><a>1</a><b>2</b></root>", "/*", false],
      ["<root><a><b><c>text</c></b></a></root>", "//c", false],
      ['<root xmlns:ns="http://example.com"><ns:child>text</ns:child></root>',
       "//ns:child", false],
      ["<root><item>first</item><item>second</item><item>third</item></root>",
       "//item[1]", false],
      ['<root><item selected="yes">a</item><item>b</item></root>',
       "//item[@selected]", false],
      ['<root><item type="a">1</item><item type="b">2</item></root>',
       "//item[@type='a']", false],
      ["<root><a>1</a><b>2</b><c>3</c></root>", "//a | //c", false],
      ["<root><a>1</a></root>", "/root", false],
      ["<root><a>1</a></root>", "//nonexistent", false],
      ["<root><!-- comment --><a>text</a></root>", "//a", false],
      ["<root><a><!-- inner -->text</a></root>", "//a", true],
      ['<root><x id="1">t</x><y/></root>', "/root/x/@id/..", false],
      ['<root><x id="1">t</x></root>', "//@id", false],
      ["<root><a/></root>", "/root/..", false],
      ['<doc xml:base="http://example.org/" xml:lang="en"><e6><x/></e6></doc>',
       "//e6", false],
      ['<doc xml:base="http://example.org/a/" xml:lang="en">' \
       '<e6 xml:base="b/" a="1"><x/></e6></doc>', "//e6", false],
      ['<doc><e6 xml:base="/x/" a="1"><x/></e6></doc>', "//e6", false],
    ].freeze

    subset_cases.each do |xml, xpath, with_comments|
      it "matches Ruby canonicalize_subset for #{xpath}" do
        pure = Canon::Xml::C14n.canonicalize_subset(
          xml, xpath, with_comments: with_comments, native: false
        )
        expect(native.xml_c14n_subset(xml, xpath,
                                      with_comments: with_comments))
          .to eq(pure)
        expect(Canon::Xml::C14n.canonicalize_subset(
                 xml, xpath, with_comments: with_comments
               )).to eq(pure)
      end
    end
  end

  # -- TOML parity ----------------------------------------------------------

  describe "TOML parity" do
    toml_vectors = [
      [
        "scalars",
        <<~TOML,
          str = "hello"
          lit = 'raw\\text'
          int = 42
          neg = -7
          hex = 0x10
          oct = 0o17
          bin = 0b101
          under = 1_000_000
          plus = +99
          negzero = -0
          flt = 1.0
          exp = 3e5
          small = 1e-7
          tiny = 2.5e-10
          big = 1e300
          huge = 1e21
          zero = 0.1
          negzero_f = -0.0
          notnum = nan
          pinf = +inf
          ninf = -inf
          yes = true
          no = false
        TOML
        <<~TOML,
          big = 1e+300
          bin = 5
          exp = 300000.0
          flt = 1.0
          hex = 16
          huge = 1e+21
          int = 42
          lit = "raw\\\\text"
          neg = -7
          negzero = 0
          negzero_f = 0.0
          ninf = -inf
          no = false
          notnum = nan
          oct = 15
          pinf = inf
          plus = 99
          small = 1e-7
          str = "hello"
          tiny = 2.5e-10
          under = 1000000
          yes = true
          zero = 0.1
        TOML
      ],
      [
        "strings",
        "a = \"tab\\there \\b\\f\\r\\n\\\"q\\\" \\\\ \\u0007 \\u007F " \
        "\\u0080 \u00e9 \u{1f600}\"\n" \
        "b = \"\"\"\nmulti\nline\\\n  joined\"\"\"\n",
        "a = \"tab\\there \\b\\f\\r\\n\\\"q\\\" \\\\ \\u0007 \\u007F " \
        "\u0080 \u00e9 \u{1f600}\"\n" \
        "b = \"multi\\nlinejoined\"\n",
      ],
      [
        "keys",
        "plain = 1\n\"a b\" = 2\n'c.d' = 3\n\"\" = 4\n\"a'b\" = 5\n" \
        "_x = 6\n-a-b = 7\n",
        "\"\" = 4\n-a-b = 7\n_x = 6\n\"a b\" = 2\n\"a'b\" = 5\n" \
        "\"c.d\" = 3\nplain = 1\n",
      ],
      [
        "tables",
        "[z]\ny = 3\n[z.x]\nw = 1\n[a]\nb = 2\n[empty]\n",
        "[a]\nb = 2\n\n[empty]\n\n[z]\ny = 3\n\n[z.x]\nw = 1\n",
      ],
      [
        "dotted",
        "fruit.apple.color = \"red\"\nfruit.apple.taste.sweet = true\n" \
        "fruit.orange = 2\n",
        "[fruit]\norange = 2\n\n[fruit.apple]\ncolor = \"red\"\n\n" \
        "[fruit.apple.taste]\nsweet = true\n",
      ],
      [
        "arrays-of-tables",
        "[[fruit]]\nname = \"apple\"\n[fruit.physical]\ncolor = \"red\"\n" \
        "[[fruit.variety]]\nname = \"red delicious\"\n" \
        "[[fruit.variety]]\nname = \"granny smith\"\n" \
        "[[fruit]]\nname = \"banana\"\n" \
        "[[fruit.variety]]\nname = \"plantain\"\n",
        "[[fruit]]\nname = \"apple\"\n\n[fruit.physical]\ncolor = \"red\"\n\n" \
        "[[fruit.variety]]\nname = \"red delicious\"\n\n" \
        "[[fruit.variety]]\nname = \"granny smith\"\n\n" \
        "[[fruit]]\nname = \"banana\"\n\n" \
        "[[fruit.variety]]\nname = \"plantain\"\n",
      ],
      [
        "inline-normalization",
        "point = { x = 1, y = 2 }\n" \
        "nested = { a = { b = 1 }, c = [1, { d = 2 }] }\n" \
        "arr = [{ z = 1 }, { a = 2 }]\n" \
        "mixed = [1, \"two\", true, { k = 'v' }]\n" \
        "empty_t = {}\nempty_a = []\n",
        "empty_a = []\nmixed = [1, \"two\", true, {k = \"v\"}]\n\n" \
        "[[arr]]\nz = 1\n\n[[arr]]\na = 2\n\n" \
        "[empty_t]\n\n[nested]\nc = [1, {d = 2}]\n\n" \
        "[nested.a]\nb = 1\n\n" \
        "[point]\nx = 1\ny = 2\n",
      ],
      [
        "datetimes",
        "odt1 = 1979-05-27T07:32:00Z\n" \
        "odt2 = 1979-05-27T07:32:00-07:00\n" \
        "odt3 = 1979-05-27T00:32:00.999999-07:00\n" \
        "odt4 = 1979-05-27 07:32:00z\n" \
        "ldt1 = 1979-05-27T07:32:00\n" \
        "ldt2 = 1979-05-27T00:32:00.999999\n" \
        "ld1 = 1979-05-27\nlt1 = 07:32:00\nlt2 = 00:32:00.999999\n" \
        "short = 07:32\n",
        "ld1 = 1979-05-27\n" \
        "ldt1 = 1979-05-27T07:32:00\n" \
        "ldt2 = 1979-05-27T00:32:00.999999\n" \
        "lt1 = 07:32:00\n" \
        "lt2 = 00:32:00.999999\n" \
        "odt1 = 1979-05-27T07:32:00Z\n" \
        "odt2 = 1979-05-27T07:32:00-07:00\n" \
        "odt3 = 1979-05-27T00:32:00.999999-07:00\n" \
        "odt4 = 1979-05-27T07:32:00Z\n" \
        "short = 07:32:00\n",
      ],
      [
        "comments-dropped",
        "# top\n\n# about a\na = 1 # trailing\n\n[t] # header comment\nb = 2\n",
        "a = 1\n\n[t]\nb = 2\n",
      ],
      ["empty-document", "# only a comment\n", ""],
      [
        "toml-1-1-surface",
        "a = \"\\e[0m\"\nb = \"\\x41\\x7f\"\nc = 07:32\n" \
        "d = { x = 1,\n  y = 2, }\n",
        "a = \"\\u001B[0m\"\nb = \"A\\u007F\"\nc = 07:32:00\n\n" \
        "[d]\nx = 1\ny = 2\n",
      ],
    ].freeze

    let(:pure_toml) { Canon::Toml.available? }

    toml_vectors.each do |name, input, expected|
      it "matches the shared canonical vector #{name}" do
        expect(native.toml_canonical_form(input)).to eq(expected)
        expect(native.toml_canonical_digest(input))
          .to eq(Digest::SHA256.hexdigest(expected))
        expect(native.toml_equivalent(input, expected)).to be(true)
        expect(Canon::Toml.canonical_form(input)).to eq(expected)
        next unless pure_toml

        expect(Canon::Toml.canonical_form(input, native: false))
          .to eq(expected)
        expect(Canon::Toml.canonical_digest(input, native: false))
          .to eq(Digest::SHA256.hexdigest(expected))
        expect(Canon::Toml.equivalent?(input, expected, native: false))
          .to be(true)
      end
    end

    it "agrees with Ruby Toml::Comparison when the TOML gem is available" do
      skip "teptris gem not available" unless pure_toml

      cases = [
        ["a = 1\n", "a = 2\n"],
        ["a = 1\nb = 2\n", "a = 1\nc = 3\n"],
        ["a = 1\n", "a = 1.0\n"],
        ["a = [1, 2]\n", "a = [1, 2, 3]\n"],
        ["a = [1, 2, 3]\n", "a = [1, 9, 3]\n"],
        ["[t]\nx = 1\n", "[t]\nx = \"one\"\n"],
        ["t = 1979-05-27\n", "t = 1979-05-27T00:00:00\n"],
        ["f = nan\n", "f = nan\n"],
        ["b = 1\na = 2\n", "a = 2\nb = 1\n"],
      ]
      cases.each do |first, second|
        pure = Canon::Toml.diff(first, second)
        native_diff = native.toml_diff(first, second)
        expect(native_diff[:equivalent]).to eq(pure.equivalent?)
        expect(native_diff[:differences].map do |diff|
          [diff[:path], diff[:code], diff[:reason]]
        end).to eq(pure.differences.map do |diff|
          [diff.path, diff.kind, diff.message]
        end)
        strict = Canon::Toml.diff(first, second, strict_key_order: true)
        native_strict = native.toml_diff(first, second,
                                         strict_key_order: true)
        expect(native_strict[:equivalent]).to eq(strict.equivalent?)
        expect(native_strict[:differences].map do |diff|
          [diff[:path], diff[:code], diff[:reason]]
        end).to eq(strict.differences.map do |diff|
          [diff.path, diff.kind, diff.message]
        end)
      end
    end

    it "canonicalizes and refuses the toml-test corpus" do
      root = File.join(NativeParityFixtures::ROOT, "toml/toml-test")
      valid = Dir[File.join(root, "valid/**/*.toml")]
      invalid = Dir[File.join(root, "invalid/**/*.toml")]
      expect(valid).not_to be_empty
      expect(invalid).not_to be_empty
      valid.each do |path|
        input = File.read(path)
        canonical = native.toml_canonical_form(input)
        expect(native.toml_canonical_form(canonical)).to eq(canonical), path
        expect(native.toml_equivalent(input, canonical)).to be(true), path
        expect(native.toml_diff(input, canonical)[:equivalent])
          .to be(true), path
        next unless pure_toml

        expect(Canon::Toml.canonical_form(input, native: false))
          .to eq(canonical), path
      end
      invalid.each do |path|
        input = File.read(path)
        expect { native.toml_canonical_form(input) }
          .to raise_error(Canon::TomlParseError), path
        expect { native.toml_equivalent(input, "a = 1\n") }
          .to raise_error(Canon::TomlParseError), path
        expect { native.toml_diff(input, "a = 1\n") }
          .to raise_error(Canon::TomlParseError), path
      end
    end

    it "agrees between native .toml_diff and .diff(:toml, ...)" do
      first = "a = 1\nb = 2\n"
      second = "a = 2\nb = 2\n"
      expect(native.toml_diff(first, second))
        .to eq(native.diff(:toml, first, second))
    end

    it "raises Canon::TomlParseError with Ruby's position and message" do
      skip "teptris gem not available" unless pure_toml

      ["a = ", "a = 1\na = 2\n", "a = \"unterminated\n"].each do |input|
        ruby_error = nil
        native_error = nil
        begin
          Canon::Toml.canonical_form(input, native: false)
        rescue Canon::TomlParseError => e
          ruby_error = e
        end
        begin
          native.toml_canonical_form(input)
        rescue Canon::TomlParseError => e
          native_error = e
        end
        expect(ruby_error).not_to be_nil
        expect(native_error).not_to be_nil
        expect([native_error.line, native_error.column])
          .to eq([ruby_error.line, ruby_error.column])
        expect(native_error.message).to eq(ruby_error.message)
      end
    end

    it "routes the automatic TOML lane to the native engine" do
      expect(Canon::Toml.canonical_form("b = 2\na = 1\n"))
        .to eq(native.toml_canonical_form("b = 2\na = 1\n"))
      expect(Canon::Toml.canonical_form("b = 2\na = 1\n", native: true))
        .to eq("a = 1\nb = 2\n")
      expect(Canon::Toml.canonical_digest("b = 2\na = 1\n"))
        .to eq(native.toml_canonical_digest("b = 2\na = 1\n"))
      expect(Canon::Toml.equivalent?("a = 1\n", "a = 1\n", native: true))
        .to be(true)
      next unless pure_toml

      expect(Canon::Toml.canonical_form("b = 2\na = 1\n", native: false))
        .to eq("a = 1\nb = 2\n")
    end
  end

  # -- JSON-LD parity -------------------------------------------------------

  describe "JSON-LD parity" do
    def jsonld_fixture_inputs
      Dir[File.join(NativeParityFixtures::ROOT, "jsonld/**/*.jsonld")]
    end

    it "matches Ruby on every JSON-LD fixture with default options" do
      inputs = jsonld_fixture_inputs
      expect(inputs.length).to eq(90)
      inputs.each do |path|
        input = File.read(path)
        pure = begin
          [:ok, Canon::Jsonld.canonical_rdf(input, native: false)]
        rescue StandardError => e
          [:error, e.class]
        end
        native_result = begin
          [:ok, native.jsonld_canonical_rdf(input)]
        rescue StandardError => e
          [:error, e.class]
        end
        expect(native_result).to eq(pure), path
        next unless pure[0] == :ok

        expect(native.jsonld_canonical_digest(input))
          .to eq(Digest::SHA256.hexdigest(pure[1])), path
        expect(Canon::Jsonld.canonical_rdf(input, native: true))
          .to eq(pure[1]), path
        expect(Canon::Jsonld.canonical_digest(input, native: true))
          .to eq(Canon::Jsonld.canonical_digest(input, native: false)), path
      end
    end

    it "matches Ruby equivalence on fixture pairs" do
      jsonld_fixture_inputs.first(30).each do |path|
        input = File.read(path)
        pure = begin
          Canon::Jsonld.canonical_rdf(input, native: false)
        rescue StandardError
          next
        end
        expect(native.jsonld_canonical_digest(input))
          .to eq(Digest::SHA256.hexdigest(pure))
        expect(native.jsonld_equivalent(input, input)).to be(true)
        expect(Canon::Jsonld.equivalent?(input, input, native: true))
          .to eq(Canon::Jsonld.equivalent?(input, input, native: false))
      end
    end

    it "maps malformed JSON and remote contexts to Canon::JsonLdError" do
      expect { native.jsonld_canonical_rdf("{") }
        .to raise_error(Canon::JsonLdError, /invalid JSON-LD document/)
      expect { native.jsonld_canonical_digest("{") }
        .to raise_error(Canon::JsonLdError)
      expect { native.jsonld_equivalent("{", "{}") }
        .to raise_error(Canon::JsonLdError)
      expect do
        native.jsonld_canonical_rdf(
          '{"@context":"https://example.org/ctx"}',
        )
      end.to raise_error(Canon::JsonLdRemoteContextError)
    end

    it "routes the automatic JSON-LD lane through native for default options" do
      input = '{"@context":{"ex":"http://example.org/"},' \
              '"@id":"http://example.org/a","ex:name":"Alice"}'
      expect(Canon::Jsonld.canonical_rdf(input))
        .to eq(native.jsonld_canonical_rdf(input))
      expect(Canon::Jsonld.canonical_digest(input))
        .to eq(native.jsonld_canonical_digest(input))
      expect(Canon::Jsonld.equivalent?(input, input, native: true))
        .to be(true)
    end
  end

  # -- YAML multi-document parity -------------------------------------------

  describe "YAML multi-document parity" do
    yaml_streams = [
      "",
      "   \n# comment\n",
      "---\n",
      "---\n---\n",
      "a: 1\n---\n",
      "a: 1\n...\n",
      "a: 1\n---\nb: 2\n",
      "b: 2\na: 1\n---\nd: 4\nc: 3\n",
      "a: 1\r\n---\r\nb: 2\r\n",
      "a: 1\r---\rb: 2\r",
      "a: |\n  x\n  y\n---\nb: 2\n",
      "x: [1, 2, 3]\ny: {a: true}\n",
    ].freeze

    yaml_streams.each do |input|
      it "matches Ruby Yaml multidoc for #{input.inspect[0, 40]}" do
        pure_form = Canon::Multidoc::Yaml.canonical_form(input,
                                                         native: false)
        pure_digest = Canon::Multidoc::Yaml.canonical_digest(input,
                                                             native: false)
        pure_digests = Canon::Multidoc::Yaml.digests(input, native: false)
        expect(native.yaml_multidoc_canonical_form(input)).to eq(pure_form)
        expect(native.yaml_multidoc_canonical_digest(input))
          .to eq(pure_digest)
        expect(native.yaml_multidoc_digests(input)).to eq(pure_digests)
        expect(native.yaml_multidoc_equivalent(input, pure_form)).to be(true)
        expect(Canon::Multidoc::Yaml.canonical_form(input)).to eq(pure_form)
        expect(Canon::Multidoc::Yaml.canonical_digest(input))
          .to eq(pure_digest)
        expect(Canon::Multidoc::Yaml.digests(input)).to eq(pure_digests)
        expect(Canon::Multidoc::Yaml.equivalent?(input, pure_form)).to be(true)
      end
    end

    it "matches Ruby YAML multidoc over the YAML fixtures" do
      Dir[File.join(NativeParityFixtures::ROOT, "yaml/*.yaml")].each do |path|
        input = File.read(path)
        pure = begin
          Canon::Multidoc::Yaml.canonical_form(input, native: false)
        rescue StandardError
          next
        end
        expect(native.yaml_multidoc_canonical_form(input)).to eq(pure), path
        expect(native.yaml_multidoc_digests(input))
          .to eq(Canon::Multidoc::Yaml.digests(input, native: false)), path
      end
    end

    it "maps malformed YAML to Canon::ValidationError like Ruby" do
      ["a: [\n", "a:\n  b: 1\n c: 2\n"].each do |input|
        expect { native.yaml_multidoc_canonical_form(input) }
          .to raise_error(Canon::ValidationError) { |error|
            expect(error.format).to eq(:yaml)
          }
        expect { Canon::Multidoc::Yaml.canonical_form(input) }
          .to raise_error(Canon::ValidationError)
      end
    end
  end

  # -- JSON Lines parity ----------------------------------------------------

  describe "JSON Lines parity" do
    jsonl_streams = [
      "",
      "1\n",
      "1",
      "1\n2\n3",
      "{\"b\":1,\"a\":2}\n[3, 2]\n\"x\"\n",
      "{\"a\":1}\r\n{\"a\":2}\r\n",
      "{\"a\":1}\r\n{\"a\":2}\r",
      "\"é\"\n{\"z\":true,\"a\":null}\n",
      "1.0\n1e21\n-0.0\n",
    ].freeze

    [false, true].each do |sorted|
      jsonl_streams.each do |input|
        it "matches Ruby JSONL for sorted: #{sorted}, " \
           "#{input.inspect[0, 30]}" do
          pure = Canon::Multidoc::Jsonl.canonical_form(input, sorted: sorted,
                                                              native: false)
          expect(native.jsonl_canonical_form(input, sorted: sorted))
            .to eq(pure)
          expect(native.jsonl_canonical_digest(input, sorted: sorted))
            .to eq(Canon::Multidoc::Jsonl.canonical_digest(
                     input, sorted: sorted, native: false
                   ))
          expect(native.jsonl_digests(input, sorted: sorted))
            .to eq(Canon::Multidoc::Jsonl.digests(input, sorted: sorted,
                                                         native: false))
          expect(Canon::Multidoc::Jsonl.canonical_form(input,
                                                       sorted: sorted))
            .to eq(pure)
          expect(Canon::Multidoc::Jsonl.canonical_digest(input,
                                                         sorted: sorted))
            .to eq(Canon::Multidoc::Jsonl.canonical_digest(
                     input, sorted: sorted, native: false
                   ))
          expect(Canon::Multidoc::Jsonl.digests(input, sorted: sorted))
            .to eq(Canon::Multidoc::Jsonl.digests(input, sorted: sorted,
                                                         native: false))
          expect(Canon::Multidoc::Jsonl.equivalent?(input, input,
                                                    sorted: sorted))
            .to be(true)
          expect(native.jsonl_equivalent(input, input, sorted: sorted))
            .to be(true)
        end
      end
    end

    it "compares JSONL streams identically to Ruby" do
      [
        ["1\n2\n", "1\n2\n", false],
        ["1\n2\n", "2\n1\n", false],
        ["1\n2\n", "2\n1\n", true],
        ["1\n2\n", "1\n2\n3\n", true],
        ["{\"a\":1}", "{\"a\":1}\n", false],
      ].each do |first, second, sorted|
        expect(native.jsonl_equivalent(first, second, sorted: sorted))
          .to eq(Canon::Multidoc::Jsonl.equivalent?(
                   first, second, sorted: sorted, native: false
                 ))
        expect(Canon::Multidoc::Jsonl.equivalent?(first, second,
                                                  sorted: sorted))
          .to eq(Canon::Multidoc::Jsonl.equivalent?(
                   first, second, sorted: sorted, native: false
                 ))
      end
    end

    it "reports malformed JSONL records with the same line as Ruby" do
      [
        "not json\n",
        "{\"a\":1}\n\n",
        "{\"a\":1}\n{\"b\":}\n",
      ].each do |input|
        ruby_error = nil
        native_error = nil
        begin
          Canon::Multidoc::Jsonl.canonical_form(input, native: false)
        rescue Canon::JsonlParseError => e
          ruby_error = e
        end
        begin
          native.jsonl_canonical_form(input)
        rescue Canon::JsonlParseError => e
          native_error = e
        end
        expect(ruby_error).not_to be_nil, input.inspect
        expect(native_error).not_to be_nil, input.inspect
        expect(native_error.line).to eq(ruby_error.line), input.inspect
      end
    end
  end

  # -- Structural merge parity (XML/HTML/TOML cycles) -----------------------

  describe "merge parity for XML, HTML and TOML" do
    it "matches Ruby on every XML and HTML merge fixture" do
      root = File.join(NativeParityFixtures::ROOT, "merge")
      markup_formats = %w[xml html html4 html5].freeze
      dirs = Dir[File.join(root, "*")].select do |dir|
        ext = Canon::JsonParsing.parse(
          File.read(File.join(dir, "expected.json")),
        )["format"]
        markup_formats.include?(ext)
      end
      expect(dirs.length).to eq(9)
      dirs.each do |dir|
        format = Canon::JsonParsing.parse(
          File.read(File.join(dir, "expected.json")),
        )["format"].to_sym
        base = File.read(File.join(dir, "base.#{format}"))
        ours = File.read(File.join(dir, "ours.#{format}"))
        theirs = File.read(File.join(dir, "theirs.#{format}"))
        pure = Canon::Merge.merge(base, ours, theirs,
                                  format: format, native: false)
        native_result = Canon::Native.merge(format, base, ours, theirs)
        auto = Canon::Merge.merge(base, ours, theirs, format: format)
        expect(native_result).to eq(merged: pure.merged,
                                    clean: pure.clean?,
                                    conflicts: pure.conflicts),
                                 File.basename(dir)
        expect(auto.report).to eq(pure.report), File.basename(dir)
      end
    end

    it "matches Ruby when identity_attribute is passed to the native lane" do
      base = '<doc><item id="a">1</item><item id="b">2</item></doc>'
      ours = '<doc><item id="b">2</item><item id="a">1</item></doc>'
      theirs = '<doc><item id="a">10</item><item id="b">2</item></doc>'
      ["id", "xml:id", "", "{urn:x}id"].each do |attribute|
        pure = Canon::Merge.merge(base, ours, theirs, format: :xml,
                                                      native: false,
                                                      identity_attribute: attribute)
        auto = Canon::Merge.merge(base, ours, theirs, format: :xml,
                                                      identity_attribute: attribute)
        forced = Canon::Merge.merge(base, ours, theirs, format: :xml,
                                                        native: true,
                                                        identity_attribute: attribute)
        expect(auto.report).to eq(pure.report), attribute.inspect
        expect(forced.report).to eq(pure.report), attribute.inspect
      end
    end

    it "matches Ruby for TOML merges when the TOML gem is available" do
      skip "teptris gem not available" unless Canon::Toml.available?

      cases = [
        ["a = 1\nb = 2\n", "a = 9\nb = 2\n", "a = 1\nb = 8\n"],
        ["a = 1\n", "a = 2\n", "a = 3\n"],
        ["", "x = 1\n", "x = 2\n"],
        ["a = [1, 2]\n", "a = [1, 9, 2]\n", "a = [1, 8, 2]\n"],
        ["[t]\nx = 1\ny = 2\n", "[t]\nx = 9\ny = 2\n",
         "[t]\nx = 1\ny = 8\n"],
        ["t = 1979-05-27\n", "t = 1980-01-01\n", "t = 1981-01-01\n"],
        ["a = {x = 1, y = 2}\n", "a = {x = 9, y = 2}\n",
         "a = {x = 1, y = 8}\n"],
      ]
      cases.each do |base, ours, theirs|
        pure = Canon::Merge.merge(base, ours, theirs, format: :toml,
                                                      native: false)
        native_result = Canon::Native.merge(:toml, base, ours, theirs)
        auto = Canon::Merge.merge(base, ours, theirs, format: :toml)
        expect(native_result).to eq(merged: pure.merged,
                                    clean: pure.clean?,
                                    conflicts: pure.conflicts)
        expect(auto.report).to eq(pure.report)
      end
    end

    it "merges TOML natively without the TOML gem" do
      auto = Canon::Merge.merge("a = 1\nb = 2\n", "a = 9\nb = 2\n",
                                "a = 1\nb = 8\n", format: :toml)
      expect(auto.merged).to eq("a = 9\nb = 8\n")
      expect(auto.clean?).to be(true)
    end
  end
end
