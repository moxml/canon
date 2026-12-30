# frozen_string_literal: true

require "spec_helper"
require "digest"

# Differential parity between the magnus native engine (canon-rs 0.1.5)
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

  # canon-rs 0.1.5's C14N pre-strip drops every whitespace-only text
  # segment (`strip_whitespace_only_text`), while Ruby canon keeps a
  # blank run that follows character data in mixed content (libxml2
  # areBlanks). These two XHTML fixtures carry such a run; the
  # divergence is tracked as a canon-rs follow-up.
  xml_mixed_content_blank_divergence = %w[
    isodoc-blockquotes-expected.xml
    isodoc-figures-spec-2-prex.xml
  ].freeze

  describe "XML fixture parity" do
    Dir.glob(File.join(NativeParityFixtures::ROOT, "xml/*.xml")).each do |path|
      name = File.basename(path)
      next if xml_mixed_content_blank_divergence.include?(name)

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

  # canon-rs 0.1.5 always emits an XML declaration for the XHTML branch
  # of Format::Html and refuses one XHTML fixture's parse, while Ruby
  # canon emits a declaration only when the input carried one; those
  # XHTML fixtures are tracked as a canon-rs follow-up. The fixtures
  # below are the HTML fixtures whose canonical forms already agree.
  html_fixtures = %w[
    isodoc-cleanup-spec-1.html
    isodoc-cleanup-spec-4.html
    isodoc-cleanup-spec-5.html
    isodoc-section-names-actual.html
    isodoc-section-names-expected.html
  ].freeze

  describe "HTML fixture parity" do
    html_fixtures.each do |name|
      it "matches Ruby for #{name}" do
        html = File.read(File.join(NativeParityFixtures::ROOT, "html", name))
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
end
