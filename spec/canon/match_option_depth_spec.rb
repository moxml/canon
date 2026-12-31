# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Match-option depth" do
  let(:nfc_text) { "caf\u00E9" }
  let(:nfd_text) { "cafe\u0301" }

  def equivalent?(first, second, opts = {})
    Canon::Comparison.equivalent?(first, second, opts)
  end

  def symmetric?(first, second, opts = {})
    forward = Canon::Comparison.equivalent?(first, second, opts)
    reverse = Canon::Comparison.equivalent?(second, first, opts)
    expect(reverse).to eq(forward)
    forward
  end

  describe "defaults are unchanged" do
    it "does not normalize Unicode by default" do
      expect(equivalent?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>")).to be false
    end

    it "does not compare numeric text numerically by default" do
      expect(equivalent?("<a>1.0000000001</a>", "<a>1.0</a>")).to be false
      expect(equivalent?("<a>1</a>", "<a>1.0</a>")).to be false
    end

    it "keeps JSON top-level scalars type-strict by default" do
      expect(equivalent?("1", "1.0", format: :json)).to be false
      expect(equivalent?("1", "1e0", format: :json)).to be false
    end

    it "keeps YAML numbers distinct from strings by default" do
      expect(equivalent?("a: 1", "a: \"1\"", format: :yaml)).to be false
    end

    it "resolves the inert depth defaults for every format and profile" do
      resolvers = {
        json: Canon::Comparison::MatchOptions::Json,
        yaml: Canon::Comparison::MatchOptions::Yaml,
        xml: Canon::Comparison::MatchOptions::Xml,
        html: Canon::Comparison::MatchOptions::Xml,
      }
      profiles = %i[strict spec_friendly content_only rendered html4 html5]
      resolvers.each do |format, resolver|
        profiles.each do |profile|
          resolved = begin
            resolver.get_profile_options(profile)
          rescue Canon::Error
            next
          end
          expect(resolved).to include(
            unicode_normalization: :none,
            numeric_tolerance: 0,
            semantic_types: false,
          ), "#{format}/#{profile}"
        end
      end

      expect(Canon::Comparison::MatchOptions::Xml.resolve(format: :xml))
        .to include(unicode_normalization: :none, numeric_tolerance: 0,
                    semantic_types: false)
      expect(Canon::Comparison::MatchOptions::Json.resolve(format: :json))
        .to include(unicode_normalization: :none, numeric_tolerance: 0,
                    semantic_types: false)
      expect(Canon::Comparison::MatchOptions::Yaml.resolve(format: :yaml))
        .to include(unicode_normalization: :none, numeric_tolerance: 0,
                    semantic_types: false)
    end

    it "matches explicit inert option values identically" do
      inert = { unicode_normalization: :none, numeric_tolerance: 0,
                semantic_types: false }
      expect(equivalent?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>",
                         match: inert))
        .to be false
      expect(equivalent?("<a>1.0000000001</a>", "<a>1.0</a>", match: inert))
        .to be false
    end

    it "reports depth options inactive for inert defaults" do
      rules = Canon::Comparison::MatchOptions::ValueRules
      expect(rules.depth_options_active?(unicode_normalization: :none,
                                         numeric_tolerance: 0,
                                         semantic_types: false)).to be false
      expect(rules.depth_options_active?(unicode_normalization: :nfc,
                                         numeric_tolerance: 0,
                                         semantic_types: false)).to be true
      expect(rules.depth_options_active?(unicode_normalization: :none,
                                         numeric_tolerance: 1e-9,
                                         semantic_types: false)).to be true
      expect(rules.depth_options_active?(unicode_normalization: :none,
                                         numeric_tolerance: 0,
                                         semantic_types: true)).to be true
    end
  end

  describe "unicode_normalization" do
    it "equates NFC and NFD text under :nfc and :nfd" do
      %i[nfc nfd].each do |form|
        expect(symmetric?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>",
                          match: { unicode_normalization: form })).to be true
      end
    end

    it "folds compatibility characters only under :nfkc and :nfkd" do
      expect(equivalent?("<a>１２</a>", "<a>12</a>",
                         match: { unicode_normalization: :nfc })).to be false
      expect(equivalent?("<a>１２</a>", "<a>12</a>",
                         match: { unicode_normalization: :nfkc })).to be true
      expect(equivalent?("<a>\uFB01</a>", "<a>fi</a>",
                         match: { unicode_normalization: :nfc })).to be false
      expect(equivalent?("<a>\uFB01</a>", "<a>fi</a>",
                         match: { unicode_normalization: :nfkd })).to be true
    end

    it "composes with text_content: :normalize" do
      expect(equivalent?("<a> #{nfc_text} </a>", "<a>#{nfd_text}</a>",
                         match: { unicode_normalization: :nfc,
                                  text_content: :normalize })).to be true
      expect(equivalent?("<a> #{nfc_text} </a>", "<a>#{nfd_text}</a>",
                         match: { unicode_normalization: :nfc })).to be false
    end

    it "applies to HTML text content including whitespace-sensitive elements" do
      expect(equivalent?("<p>#{nfc_text}</p>", "<p>#{nfd_text}</p>",
                         format: :html,
                         match: { unicode_normalization: :nfc })).to be true
      expect(equivalent?("<pre>#{nfc_text}</pre>", "<pre>#{nfd_text}</pre>",
                         format: :html,
                         match: { unicode_normalization: :nfc })).to be true
      expect(equivalent?("<p>#{nfc_text}</p>", "<p>#{nfd_text}</p>",
                         format: :html)).to be false
    end

    it "applies to JSON and YAML string values (DOM and semantic)" do
      expect(equivalent?(%({"a":"#{nfc_text}"}), %({"a":"#{nfd_text}"}),
                         format: :json,
                         match: { unicode_normalization: :nfc })).to be true
      expect(equivalent?(%({"a":"#{nfc_text}"}), %({"a":"#{nfd_text}"}),
                         format: :json, diff_algorithm: :semantic,
                         match: { unicode_normalization: :nfc })).to be true
      expect(equivalent?("a: #{nfc_text}", "a: #{nfd_text}",
                         format: :yaml,
                         match: { unicode_normalization: :nfc })).to be true
      expect(equivalent?("a: #{nfc_text}", "a: #{nfd_text}",
                         format: :yaml, diff_algorithm: :semantic,
                         match: { unicode_normalization: :nfc })).to be true
    end

    it "does not normalize XML/HTML attribute values" do
      expect(equivalent?(%(<a x="#{nfc_text}"/>), %(<a x="#{nfd_text}"/>),
                         match: { unicode_normalization: :nfc })).to be false
    end

    it "does not normalize JSON/YAML keys" do
      expect(equivalent?(%({"#{nfc_text}":1}), %({"#{nfd_text}":1}),
                         format: :json,
                         match: { unicode_normalization: :nfc })).to be false
    end

    it "applies to semantic XML/HTML text" do
      expect(equivalent?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>",
                         diff_algorithm: :semantic,
                         match: { unicode_normalization: :nfc })).to be true
      expect(equivalent?("<p>#{nfc_text}</p>", "<p>#{nfd_text}</p>",
                         format: :html, diff_algorithm: :semantic,
                         match: { unicode_normalization: :nfc })).to be true
    end

    it "is symmetric" do
      expect(symmetric?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>",
                        match: { unicode_normalization: :nfkc })).to be true
    end
  end

  describe "numeric_tolerance" do
    it "compares XML text numerically within tolerance" do
      expect(equivalent?("<a>1.0000000001</a>", "<a>1.0</a>",
                         match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("<a>1.1</a>", "<a>1.0</a>",
                         match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?("<a>1.0000000001</a>", "<a>1.0</a>")).to be false
    end

    it "supports absolute-only, relative-only, and combined tolerances" do
      absolute = { absolute: 1e-6, relative: 0 }
      expect(equivalent?("<a>2.000001</a>", "<a>2</a>",
                         match: { numeric_tolerance: absolute })).to be true
      expect(equivalent?("<a>2.000002</a>", "<a>2</a>",
                         match: { numeric_tolerance: absolute })).to be false

      relative = { absolute: 0, relative: 1e-6 }
      expect(equivalent?("<a>1000000.5</a>", "<a>1000000</a>",
                         match: { numeric_tolerance: relative })).to be true
      expect(equivalent?("<a>1000002</a>", "<a>1000000</a>",
                         match: { numeric_tolerance: relative })).to be false

      combined = { absolute: 1e-6, relative: 1e-6 }
      expect(equivalent?("<a>1000000.5</a>", "<a>1000000</a>",
                         match: { numeric_tolerance: combined })).to be true
      expect(equivalent?("<a>2.000004</a>", "<a>2</a>",
                         match: { numeric_tolerance: combined })).to be false
    end

    it "treats a bare Numeric as absolute tolerance" do
      expect(equivalent?("<a>2.000001</a>", "<a>2</a>",
                         match: { numeric_tolerance: 1e-6 })).to be true
      expect(equivalent?("<a>2.000002</a>", "<a>2</a>",
                         match: { numeric_tolerance: 1e-6 })).to be false
    end

    it "uses the symmetric formula atol + rtol * max(|a|, |b|)" do
      rules = Canon::Comparison::MatchOptions::ValueRules
      tolerance = { absolute: 0, relative: 1e-6 }
      expect(rules.numeric_equivalent?(1_000_000.5, 1_000_000, tolerance))
        .to be true
      expect(rules.numeric_equivalent?(1_000_000, 1_000_000.5, tolerance))
        .to be true
      expect(rules.numeric_equivalent?(-2.000003, -2, tolerance)).to be false
      expect(rules.numeric_equivalent?(-2.0000005, -2, absolute: 1e-6))
        .to be true
      expect(rules.numeric_equivalent?(-2.0000015, -2, absolute: 1e-6))
        .to be false
      expect(rules.numeric_equivalent?(1.0, 1.0000005, absolute: 1e-9))
        .to be false
    end

    it "applies to XML and HTML attribute values" do
      expect(equivalent?(%(<a x="1.0"/>), %(<a x="1.0000000001"/>),
                         match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?(%(<p x="1.0">t</p>), %(<p x="1.0000000001">t</p>),
                         format: :html,
                         match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?(%(<a x="abc"/>), %(<a x="abd"/>),
                         match: { numeric_tolerance: 1e-9 })).to be false
    end

    it "applies to JSON and YAML numbers (DOM and semantic)" do
      expect(equivalent?(%({"a":1.0}), %({"a":1.0000000001}),
                         format: :json,
                         match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("1", "1.0000000001", format: :json,
                                              match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?(%({"a":1.0}), %({"a":1.0000000001}),
                         format: :json, diff_algorithm: :semantic,
                         match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("1", "1.0000000001", format: :json,
                                              diff_algorithm: :semantic,
                                              match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("a: 1.0", "a: 1.0000000001", format: :yaml,
                                                      match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("a: 1.0", "a: 1.0000000001", format: :yaml,
                                                      diff_algorithm: :semantic,
                                                      match: { numeric_tolerance: 1e-9 })).to be true
    end

    it "does not coerce JSON/YAML strings into numbers" do
      expect(equivalent?(%({"a":"1.0"}), %({"a":"1.0000000001"}),
                         format: :json,
                         match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?(%({"a":"1.0"}), %({"a":"1.0000000001"}),
                         format: :json, diff_algorithm: :semantic,
                         match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?("a: \"1.0\"", "a: \"1.0000000001\"",
                         format: :yaml,
                         match: { numeric_tolerance: 1e-9 })).to be false
    end

    it "compares leading zeros numerically" do
      expect(equivalent?("<a>01</a>", "<a>1</a>",
                         match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("<a>01</a>", "<a>1</a>")).to be false
    end

    it "treats negative zero as zero" do
      expect(equivalent?("<a>-0</a>", "<a>0</a>",
                         match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("<a>-0</a>", "<a>0</a>")).to be false
      expect(equivalent?("-0.0", "0", format: :json,
                                      match: { numeric_tolerance: 1e-9 })).to be true
    end

    it "keeps huge integers exact (no float collapse)" do
      expect(equivalent?("<a>9007199254740993</a>", "<a>9007199254740992</a>",
                         match: { numeric_tolerance: 0.5 })).to be false
      expect(equivalent?("<a>9007199254740993</a>", "<a>9007199254740992</a>",
                         match: { numeric_tolerance: 1 })).to be true
      expect(equivalent?("9007199254740993", "9007199254740992.0",
                         format: :json,
                         match: { numeric_tolerance: 0.5 })).to be false
      expect(equivalent?("9007199254740993", "9007199254740992.0",
                         format: :json,
                         match: { numeric_tolerance: 1 })).to be true
    end

    it "does not treat locale digits as numeric literals" do
      expect(equivalent?("<a>١٢٣</a>", "<a>123</a>",
                         match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?("<a>１２３</a>", "<a>123</a>",
                         match: { numeric_tolerance: 1e-9 })).to be false
    end

    it "requires strict text to be a bare numeric literal" do
      expect(equivalent?("<a> 1.0 </a>", "<a>1.0000000001</a>",
                         match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?("<a> 1.0 </a>", "<a>1.0000000001</a>",
                         match: { numeric_tolerance: 1e-9,
                                  text_content: :normalize })).to be true
    end

    it "handles NaN and Infinity in YAML" do
      expect(equivalent?("a: .nan", "a: .NaN", format: :yaml,
                                               match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?("a: .inf", "a: .Inf", format: :yaml,
                                               match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("a: .inf", "a: -.inf", format: :yaml,
                                                match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?("a: .inf", "a: 1.0", format: :yaml,
                                              match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?("a: .nan", "a: .NaN", format: :yaml,
                                               diff_algorithm: :semantic,
                                               match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?("a: .inf", "a: .Inf", format: :yaml,
                                               diff_algorithm: :semantic,
                                               match: { numeric_tolerance: 1e-9 })).to be true
    end

    it "is symmetric on equivalent and non-equivalent pairs" do
      expect(symmetric?("<a>1.0000000001</a>", "<a>1.0</a>",
                        match: { numeric_tolerance: 1e-9 })).to be true
      expect(symmetric?("<a>1.1</a>", "<a>1.0</a>",
                        match: { numeric_tolerance: 1e-9 })).to be false
      expect(symmetric?(%({"a":1.0}), %({"a":1.0000000001}),
                        format: :json,
                        match: { numeric_tolerance: 1e-9 })).to be true
    end
  end

  describe "semantic_types" do
    it "equates numeric spellings with equal value in XML text" do
      %w[1.0 1e0 1.00].each do |spelling|
        expect(equivalent?("<a>1</a>", "<a>#{spelling}</a>",
                           match: { semantic_types: true })).to be true
      end
      expect(equivalent?("<a>1</a>", "<a>2</a>",
                         match: { semantic_types: true })).to be false
      expect(equivalent?(%(<a x="1.0"/>), %(<a x="1.00"/>),
                         match: { semantic_types: true })).to be true
      expect(equivalent?(%(<a x="1">t</a>), %(<a x="1.0">t</a>),
                         diff_algorithm: :semantic,
                         match: { semantic_types: true })).to be true
    end

    it "keeps untyped XML text distinct (true vs 1, case spelling)" do
      expect(equivalent?("<a>true</a>", "<a>1</a>",
                         match: { semantic_types: true })).to be false
      expect(equivalent?("<a>true</a>", "<a>TRUE</a>",
                         match: { semantic_types: true })).to be false
    end

    it "equates JSON integer and float representations (DOM)" do
      expect(equivalent?("1", "1.0", format: :json,
                                     match: { semantic_types: true })).to be true
      expect(equivalent?("1", "1e0", format: :json,
                                     match: { semantic_types: true })).to be true
      expect(equivalent?("1.0", "1e0", format: :json,
                                       match: { semantic_types: true })).to be true
      expect(equivalent?("-0.0", "0", format: :json,
                                      match: { semantic_types: true })).to be true
      expect(equivalent?("1", "2", format: :json,
                                   match: { semantic_types: true })).to be false
    end

    it "equates JSON integer and float representations (semantic)" do
      expect(equivalent?("1", "1.0", format: :json,
                                     diff_algorithm: :semantic,
                                     match: { semantic_types: true })).to be true
      expect(equivalent?(%({"a":1}), %({"a":1.0}), format: :json,
                                                   diff_algorithm: :semantic,
                                                   match: { semantic_types: true })).to be true
      expect(equivalent?("1", "1.0", format: :json,
                                     diff_algorithm: :semantic)).to be false
    end

    it "keeps JSON strings, booleans, and null distinct from other types" do
      expect(equivalent?(%({"a":1}), %({"a":"1"}), format: :json,
                                                   match: { semantic_types: true })).to be false
      expect(equivalent?(%({"a":1}), %({"a":"1"}), format: :json,
                                                   diff_algorithm: :semantic,
                                                   match: { semantic_types: true })).to be false
      expect(equivalent?(%({"a":true}), %({"a":"true"}), format: :json,
                                                         match: { semantic_types: true })).to be false
      expect(equivalent?(%({"a":null}), %({"a":"null"}), format: :json,
                                                         match: { semantic_types: true })).to be false
      expect(equivalent?(%({"a":"1"}), %({"a":"1.0"}), format: :json,
                                                       match: { semantic_types: true })).to be false
    end

    it "equates YAML integer/float and keeps YAML typedness distinct" do
      expect(equivalent?("a: 1", "a: 1.0", format: :yaml,
                                           match: { semantic_types: true })).to be true
      expect(equivalent?("1", "1.0", format: :yaml,
                                     match: { semantic_types: true })).to be true
      expect(equivalent?("a: 1", "a: 1.0", format: :yaml,
                                           diff_algorithm: :semantic,
                                           match: { semantic_types: true })).to be true
      expect(equivalent?("a: 1", "a: \"1\"", format: :yaml,
                                             match: { semantic_types: true })).to be false
      expect(equivalent?("a: true", "a: \"true\"", format: :yaml,
                                                   match: { semantic_types: true })).to be false
    end

    it "keeps huge integers exact across integer/float spellings" do
      expect(equivalent?("9007199254740992", "9007199254740992.0",
                         format: :json,
                         match: { semantic_types: true })).to be true
      expect(equivalent?("9007199254740993", "9007199254740992.0",
                         format: :json,
                         match: { semantic_types: true })).to be false
      expect(equivalent?("9007199254740993", "9007199254740992.0",
                         format: :json, diff_algorithm: :semantic,
                         match: { semantic_types: true })).to be false
      expect(equivalent?("9007199254740992", "9007199254740992.0",
                         format: :json, diff_algorithm: :semantic,
                         match: { semantic_types: true })).to be true
    end

    it "applies to JSON/YAML semantic string values via unicode normalization" do
      expect(equivalent?(%({"a":"#{nfc_text}"}), %({"a":"#{nfd_text}"}),
                         format: :json, diff_algorithm: :semantic,
                         match: { unicode_normalization: :nfc,
                                  semantic_types: true })).to be true
    end

    it "is symmetric" do
      expect(symmetric?("1", "1.0", format: :json,
                                    match: { semantic_types: true })).to be true
      expect(symmetric?(%({"a":1}), %({"a":"1"}), format: :json,
                                                  match: { semantic_types: true })).to be false
    end
  end

  describe "combined options" do
    it "combines Unicode normalization and numeric tolerance on XML nodes" do
      xml1 = "<r><a>#{nfc_text}</a><b>1.0000000001</b></r>"
      xml2 = "<r><a>#{nfd_text}</a><b>1.0</b></r>"
      expect(equivalent?(xml1, xml2,
                         match: { unicode_normalization: :nfc,
                                  numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?(xml1, xml2,
                         match: { unicode_normalization: :nfc })).to be false
      expect(equivalent?(xml1, xml2,
                         match: { numeric_tolerance: 1e-9 })).to be false
      expect(equivalent?(xml1, xml2,
                         diff_algorithm: :semantic,
                         match: { unicode_normalization: :nfc,
                                  numeric_tolerance: 1e-9 })).to be true
    end

    it "combines :nfkc with numeric tolerance on fullwidth numbers" do
      expect(equivalent?("<a>１.５</a>", "<a>1.5000000001</a>",
                         match: { unicode_normalization: :nfkc,
                                  numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?("<a>１.５</a>", "<a>1.5000000001</a>",
                         match: { numeric_tolerance: 1e-9 })).to be false
    end

    it "combines all three options on JSON objects (DOM and semantic)" do
      json1 = %({"a":"#{nfc_text}","b":1.0,"c":1})
      json2 = %({"a":"#{nfd_text}","b":1.0000000001,"c":1.0})
      opts = { unicode_normalization: :nfc, numeric_tolerance: 1e-9,
               semantic_types: true }
      expect(equivalent?(json1, json2, { format: :json, match: opts }))
        .to be true
      expect(equivalent?(json1, json2, { format: :json,
                                         diff_algorithm: :semantic,
                                         match: opts })).to be true
    end

    it "combines all three options on YAML mappings" do
      yaml1 = "a: #{nfc_text}\nb: 1.0000000001\n"
      yaml2 = "a: #{nfd_text}\nb: 1.0\n"
      opts = { unicode_normalization: :nfc, numeric_tolerance: 1e-9,
               semantic_types: true }
      expect(equivalent?(yaml1, yaml2, { format: :yaml, match: opts }))
        .to be true
      expect(equivalent?(yaml1, yaml2, { format: :yaml,
                                         diff_algorithm: :semantic,
                                         match: opts })).to be true
    end

    it "does not numerically compare YAML strings that look like numbers" do
      expect(equivalent?("a: '１２'", "a: '12'",
                         { format: :yaml,
                           match: { unicode_normalization: :nfkc } }))
        .to be true
      expect(equivalent?("a: １２", "a: 12",
                         { format: :yaml,
                           match: { unicode_normalization: :nfkc,
                                    numeric_tolerance: 1e-9 } }))
        .to be false
      expect(equivalent?("a: '1.5'", "a: '1.5000000001'",
                         { format: :yaml,
                           match: { numeric_tolerance: 1e-9 } })).to be false
    end

    it "applies depth options to Ruby Array/Hash scalar leaves" do
      expect(equivalent?([nfc_text], [nfd_text],
                         match: { unicode_normalization: :nfc })).to be true
      expect(equivalent?({ "a" => nfc_text }, { "a" => nfd_text },
                         match: { unicode_normalization: :nfc })).to be true
      expect(equivalent?({ "a" => 1.0 }, { "a" => 1.0000000001 },
                         match: { numeric_tolerance: 1e-9 })).to be true
      expect(equivalent?({ "a" => 1.0 }, { "a" => 1.0000000001 }))
        .to be false
      expect(equivalent?({ "a" => 1 }, { "a" => "1" },
                         match: { semantic_types: true })).to be false
    end
  end

  describe "option wiring" do
    it "resolves options from match: hashes" do
      resolved = Canon::Comparison::MatchOptions::Xml.resolve(
        format: :xml,
        match: { unicode_normalization: :nfc, numeric_tolerance: 1e-9,
                 semantic_types: true },
      )
      expect(resolved).to include(unicode_normalization: :nfc,
                                  numeric_tolerance: 1e-9,
                                  semantic_types: true)
    end

    it "resolves options from profile kwargs (profile hash)" do
      expect(equivalent?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>",
                         profile: { unicode_normalization: :nfc })).to be true
      expect(equivalent?(%({"a":"#{nfc_text}"}), %({"a":"#{nfd_text}"}),
                         format: :json,
                         profile: { unicode_normalization: :nfc })).to be true
    end

    it "resolves options from global_options" do
      expect(equivalent?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>",
                         global_options: { unicode_normalization: :nfc }))
        .to be true
    end

    it "lets match: override a preset profile's inert depth defaults" do
      expect(equivalent?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>",
                         match_profile: :strict,
                         match: { unicode_normalization: :nfc })).to be true
    end

    it "flows through the RSpec matchers" do
      expect("<a>#{nfc_text}</a>").to be_xml_equivalent_to(
        "<a>#{nfd_text}</a>",
      ).with_match(unicode_normalization: :nfc)
      expect("<a>1.0000000001</a>").to be_xml_equivalent_to(
        "<a>1.0</a>",
      ).with_options(numeric_tolerance: 1e-9)
      expect(%({"a":1.0000000001})).to be_json_equivalent_to(
        %({"a":1.0}),
      ).with_match(numeric_tolerance: 1e-9)
    end

    it "supports the profile DSL setters" do
      definition = Canon::Comparison::ProfileDefinition.define(:depth_test) do
        unicode_normalization :nfc
        numeric_tolerance 1e-9
        semantic_types
      end
      expect(definition).to eq(unicode_normalization: :nfc,
                               numeric_tolerance: 1e-9,
                               semantic_types: true)
    end

    it "raises ProfileError for invalid DSL values" do
      expect do
        Canon::Comparison::ProfileDefinition.define(:bad_form) do
          unicode_normalization :bogus
        end
      end.to raise_error(Canon::Comparison::ProfileError,
                         /unicode_normalization/)
    end

    it "rejects invalid unicode_normalization values" do
      expect do
        equivalent?("<a>1</a>", "<a>2</a>",
                    match: { unicode_normalization: :bogus })
      end.to raise_error(Canon::Error, /Invalid unicode_normalization: :bogus/)
    end

    it "rejects invalid numeric_tolerance values" do
      [
        { numeric_tolerance: -1 },
        { numeric_tolerance: { absolute: -1 } },
        { numeric_tolerance: { relative: Float::NAN } },
        { numeric_tolerance: Float::INFINITY },
        { numeric_tolerance: :tiny },
        { numeric_tolerance: { foo: 1 } },
      ].each do |bad|
        expect { equivalent?("<a>1</a>", "<a>2</a>", match: bad) }
          .to raise_error(Canon::Error, /numeric_tolerance/)
      end
    end

    it "rejects invalid semantic_types values" do
      expect do
        equivalent?("<a>1</a>", "<a>2</a>", match: { semantic_types: :yes })
      end.to raise_error(Canon::Error, /Invalid semantic_types: :yes/)
    end

    it "validates depth options in a custom profile hash" do
      expect do
        equivalent?("<a>1</a>", "<a>2</a>",
                    profile: { unicode_normalization: :bogus })
      end.to raise_error(Canon::Error, /Invalid unicode_normalization/)
    end
  end

  describe Canon::Comparison::MatchOptions::ValueRules do
    it "parses ASCII decimal literals exactly" do
      expect(described_class.parse_numeric_literal("1")).to eq(Rational(1))
      expect(described_class.parse_numeric_literal("+1.5")).to eq(
        Rational(3, 2),
      )
      expect(described_class.parse_numeric_literal("-.5")).to eq(
        Rational(-1, 2),
      )
      expect(described_class.parse_numeric_literal("1e-3")).to eq(
        Rational(1, 1000),
      )
      expect(described_class.parse_numeric_literal("12.5E+2")).to eq(
        Rational(1250),
      )
      expect(described_class.parse_numeric_literal("0001.50")).to eq(
        Rational(3, 2),
      )
      expect(described_class.parse_numeric_literal("-0")).to eq(Rational(0))
    end

    it "rejects non-literals and locale digits" do
      ["1.", "1e", "0x10", "١٢٣", "１２", " 1", "1 ", "NaN", "Infinity",
       "1,5", "", "1_000", ".", "+"].each do |text|
        expect(described_class.parse_numeric_literal(text)).to be_nil,
                                                               "#{text.inspect} should not parse"
      end
    end

    it "accepts Arabic-Indic digits only after :nfkc would fold them" do
      expect(described_class.normalize_unicode("１２", :nfkc)).to eq("12")
      expect(described_class.normalize_unicode("caf\u00E9", :nfkd)).to eq(
        "cafe\u0301",
      )
      expect(described_class.normalize_unicode("１２", :none)).to eq("１２")
    end

    it "bounds hostile exponent literals" do
      expect(described_class.parse_numeric_literal("1e1001")).to be_nil
      expect(described_class.parse_numeric_literal("1e#{'9' * 50}")).to be_nil
      expect(described_class.parse_numeric_literal("1e1000")).not_to be_nil
    end

    it "validates tolerance component keys as symbols or strings" do
      expect do
        described_class.validate_numeric_tolerance!({ "absolute" => 1e-9 })
      end.not_to raise_error
      expect do
        described_class.validate_numeric_tolerance!({ "bogus" => 1e-9 })
      end.to raise_error(Canon::Error, /Unknown numeric_tolerance component/)
    end

    it "treats NaN as never equivalent and Infinity by sign" do
      nan = Float::NAN
      inf = Float::INFINITY
      expect(described_class.numeric_equivalent?(nan, nan, 1e-9)).to be false
      expect(described_class.numeric_equivalent?(nan, 1.0, 1e-9)).to be false
      expect(described_class.numeric_equivalent?(inf, inf, 1e-9)).to be true
      expect(described_class.numeric_equivalent?(inf, -inf, 1e-9)).to be false
      expect(described_class.numeric_equivalent?(inf, 1.0, 1e-9)).to be false
    end
  end

  describe "canonical forms and digests are untouched" do
    it "leaves canonical output and digests byte-stable" do
      xml_nfc = "<a>#{nfc_text}</a>"
      xml_nfd = "<a>#{nfd_text}</a>"
      expect(Canon.digest_xml(xml_nfc)).not_to eq(Canon.digest_xml(xml_nfd))
      expect(Canon.format_xml("<a>1</a>")).not_to eq(
        Canon.format_xml("<a>1.0</a>"),
      )
      # Comparison options never feed canonicalization or digests
      expect(equivalent?(xml_nfc, xml_nfd,
                         match: { unicode_normalization: :nfc })).to be true
      expect(Canon.digest_xml(xml_nfc)).not_to eq(Canon.digest_xml(xml_nfd))
    end
  end

  describe "verbose diff output" do
    it "records an informative (formatting) diff for unicode-equivalent XML" do
      result = equivalent?("<a>#{nfc_text}</a>", "<a>#{nfd_text}</a>",
                           verbose: true,
                           match: { unicode_normalization: :nfc })
      expect(result.equivalent?).to be true
      expect(result.differences.size).to eq(1)
      diff = result.differences.first
      expect(diff.dimension).to eq(:text_content)
      expect(diff.normative?).to be false
      expect(diff.formatting?).to be true
    end

    it "records an informative diff for numerically equivalent XML" do
      result = equivalent?("<a>1.0000000001</a>", "<a>1.0</a>",
                           verbose: true,
                           match: { numeric_tolerance: 1e-9 })
      expect(result.equivalent?).to be true
      expect(result.differences.first.normative?).to be false
    end

    it "keeps ignored text differences informative when depth options are on" do
      result = equivalent?("<a>x</a>", "<a>y</a>", verbose: true,
                                                   match: { text_content: :ignore,
                                                            unicode_normalization: :nfc })
      expect(result.equivalent?).to be true
      expect(result.differences.first.normative?).to be false
      expect(result.differences.first.formatting?).to be false
    end

    it "records a normative diff outside tolerance and reports non-equivalence" do
      result = equivalent?("<a>1.0</a>", "<a>2.0</a>",
                           verbose: true,
                           match: { numeric_tolerance: 1e-9 })
      expect(result.equivalent?).to be false
      expect(result.differences.any?(&:normative?)).to be true
      expect(result.summary).to start_with("Not equivalent")
    end

    it "reports Equivalent in summarize within tolerance" do
      expect(Canon::Comparison.summarize(
               "<a>1.0</a>", "<a>1.0000000001</a>",
               match: { numeric_tolerance: 1e-9 }
             )).to eq("Equivalent")
    end

    it "marks unicode-equivalent HTML verbose results equivalent" do
      result = equivalent?("<p>#{nfc_text}</p>", "<p>#{nfd_text}</p>",
                           { format: :html, verbose: true,
                             match: { unicode_normalization: :nfc } })
      expect(result.equivalent?).to be true
    end

    it "produces no JSON differences for depth-equivalent values" do
      result = equivalent?(%({"a":"#{nfc_text}"}), %({"a":"#{nfd_text}"}),
                           { format: :json, verbose: true,
                             match: { unicode_normalization: :nfc } })
      expect(result.equivalent?).to be true
      expect(result.differences).to be_empty
    end

    it "produces JSON differences with value info outside tolerance" do
      result = equivalent?(%({"a":1.0}), %({"a":2.0}),
                           { format: :json, verbose: true,
                             match: { numeric_tolerance: 1e-9 } })
      expect(result.equivalent?).to be false
      expect(result.differences.first).to include(
        path: "a", value1: 1.0, value2: 2.0,
        diff_code: Canon::Comparison::UNEQUAL_PRIMITIVES
      )
    end

    it "produces no semantic operations for depth-equivalent values" do
      result = equivalent?("<a>1.0000000001</a>", "<a>1.0</a>",
                           verbose: true, diff_algorithm: :semantic,
                           match: { numeric_tolerance: 1e-9 })
      expect(result.equivalent?).to be true
      expect(result.operations).to be_empty
      expect(result.differences).to be_empty
    end

    it "produces a semantic update outside tolerance" do
      result = equivalent?("<a>1.0</a>", "<a>2.0</a>",
                           verbose: true, diff_algorithm: :semantic,
                           match: { numeric_tolerance: 1e-9 })
      expect(result.equivalent?).to be false
      expect(result.operations.map(&:type)).to include(:update)
      expect(result.differences).not_to be_empty
    end
  end
end
