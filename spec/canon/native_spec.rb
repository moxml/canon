# frozen_string_literal: true

require "spec_helper"
require "digest"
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
      expect(described_class).to respond_to(:canonical_form)
      expect(described_class).to respond_to(:canonical_bytes)
      expect(described_class).to respond_to(:canonical_digest)
      expect(described_class).to respond_to(:ruby_canonical_form)
      expect(described_class).to respond_to(:ruby_canonical_digest)
      expect(described_class).to respond_to(:jcs_canonicalize)
      expect(described_class).to respond_to(:equivalent)
      expect(described_class).to respond_to(:diff)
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
      RUBY
      env = { "CANON_NATIVE_LIB" => File.join(Dir.tmpdir, "missing-canon-native.bundle") }
      out, status = Open3.capture2e(env, RbConfig.ruby, "-I", lib, "-e", script)
      expect(status.success?).to be(true), out
      expect(out).to include("not-built-ok")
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
