# frozen_string_literal: true

require "spec_helper"
require "openssl"

# TOML 1.1 canonical form, canonical digest, equivalence, diff and
# patch tests (moxml/canon#444).
#
# The canonical-form vectors are the shared canon TOML contract
# (docs/_references/toml-canonical-form.adoc): the same vectors are
# asserted by canon-rs tests/toml.rs and re-derived by
# scripts/cross_runtime_identity.rb.
#
# The vendored toml-test corpus is case-counted for the published
# conformance matrix (moxml/canon#409): `TomlSuiteGate` drives the same
# fixture files the assertions below run over.
module TomlSuiteGate
  ROOT = File.expand_path("../fixtures/toml/toml-test", __dir__).freeze

  module_function

  def valid_paths
    Dir.glob(File.join(ROOT, "valid", "**", "*.toml"))
  end

  def invalid_paths
    Dir.glob(File.join(ROOT, "invalid", "**", "*.toml"))
  end

  def outcome_valid(path)
    input = File.read(path)
    canonical = Canon::Toml.canonical_form(input)
    return :failed unless Canon::Toml.canonical_form(canonical) == canonical
    return :failed unless Canon::Toml.equivalent?(input, canonical)

    # The canonical form is portable to a strict TOML 1.0 parser (the
    # moxml TOML face's strict-mode token is :toml_1_0).
    strict_mode = :toml_1_0 # rubocop:disable Naming/VariableNumber
    Moxml::TOML.parse(canonical, strict: strict_mode)
    :passed
  rescue StandardError
    :failed
  end

  def outcome_invalid(path)
    Canon::Toml.canonical_form(File.read(path))
    :failed
  rescue Canon::TomlParseError
    :passed
  rescue StandardError
    :failed
  end

  def record_conformance
    total = valid_paths.length + invalid_paths.length
    unless Canon::Toml.available?
      # teptris is an optional engine, not a gemspec dependency (owner
      # decision): the row still renders with the engine-unavailable
      # disposition so the matrix never silently drops the suite.
      ConformanceRegistry.record(
        suite: "toml-test corpus",
        lane: "toml: Canon::Toml",
        total: total,
        passed: 0,
        ledger: { "engine_unavailable" => total },
        notes: "teptris engine not loadable in this bundle (optional engine; " \
               "not a gemspec dependency) — install the teptris gem to run " \
               "the TOML source lane",
      )
      return
    end

    outcomes = valid_paths.map { |path| outcome_valid(path) } +
      invalid_paths.map { |path| outcome_invalid(path) }
    ConformanceRegistry.record(
      suite: "toml-test corpus",
      lane: "toml: Canon::Toml",
      total: outcomes.length,
      passed: outcomes.count(:passed),
      notes: "#{valid_paths.length} valid vectors (fixed point, equivalent " \
             "to the source and accepted by a strict TOML 1.0 parser) and " \
             "#{invalid_paths.length} invalid vectors (refused)",
    )
  end
end

RSpec.describe Canon::Toml do
  def canonical_vectors
    [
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
        "plain = 1\n\"a b\" = 2\n'c.d' = 3\n\"\" = 4\n\"a'b\" = 5\n_x = 6\n-a-b = 7\n",
        "\"\" = 4\n-a-b = 7\n_x = 6\n\"a b\" = 2\n\"a'b\" = 5\n\"c.d\" = 3\nplain = 1\n",
      ],
      [
        "tables",
        "[z]\ny = 3\n[z.x]\nw = 1\n[a]\nb = 2\n[empty]\n",
        "[a]\nb = 2\n\n[empty]\n\n[z]\ny = 3\n\n[z.x]\nw = 1\n",
      ],
      [
        "dotted",
        "fruit.apple.color = \"red\"\nfruit.apple.taste.sweet = true\nfruit.orange = 2\n",
        "[fruit]\norange = 2\n\n[fruit.apple]\ncolor = \"red\"\n\n" \
        "[fruit.apple.taste]\nsweet = true\n",
      ],
      [
        "arrays-of-tables",
        "[[fruit]]\nname = \"apple\"\n[fruit.physical]\ncolor = \"red\"\n" \
        "[[fruit.variety]]\nname = \"red delicious\"\n[[fruit.variety]]\nname = \"granny smith\"\n" \
        "[[fruit]]\nname = \"banana\"\n[[fruit.variety]]\nname = \"plantain\"\n",
        "[[fruit]]\nname = \"apple\"\n\n[fruit.physical]\ncolor = \"red\"\n\n" \
        "[[fruit.variety]]\nname = \"red delicious\"\n\n" \
        "[[fruit.variety]]\nname = \"granny smith\"\n\n" \
        "[[fruit]]\nname = \"banana\"\n\n" \
        "[[fruit.variety]]\nname = \"plantain\"\n",
      ],
      [
        "inline-normalization",
        "point = { x = 1, y = 2 }\nnested = { a = { b = 1 }, c = [1, { d = 2 }] }\n" \
        "arr = [{ z = 1 }, { a = 2 }]\nmixed = [1, \"two\", true, { k = 'v' }]\n" \
        "empty_t = {}\nempty_a = []\n",
        "empty_a = []\nmixed = [1, \"two\", true, {k = \"v\"}]\n\n" \
        "[[arr]]\nz = 1\n\n[[arr]]\na = 2\n\n" \
        "[empty_t]\n\n[nested]\nc = [1, {d = 2}]\n\n" \
        "[nested.a]\nb = 1\n\n" \
        "[point]\nx = 1\ny = 2\n",
      ],
      [
        "datetimes",
        "odt1 = 1979-05-27T07:32:00Z\nodt2 = 1979-05-27T07:32:00-07:00\n" \
        "odt3 = 1979-05-27T00:32:00.999999-07:00\nodt4 = 1979-05-27 07:32:00z\n" \
        "ldt1 = 1979-05-27T07:32:00\nldt2 = 1979-05-27T00:32:00.999999\n" \
        "ld1 = 1979-05-27\nlt1 = 07:32:00\nlt2 = 00:32:00.999999\nshort = 07:32\n",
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
        "a = \"\\e[0m\"\nb = \"\\x41\\x7f\"\nc = 07:32\nd = { x = 1,\n  y = 2, }\n",
        "a = \"\\u001B[0m\"\nb = \"A\\u007F\"\nc = 07:32:00\n\n[d]\nx = 1\ny = 2\n",
      ],
    ]
  end

  describe "Datetime" do
    def datetime(kind: :offset, year: 1979, month: 5, day: 27, hour: 7,
                 minute: 32, second: 0, nanosecond: 0, offset_seconds: 0)
      described_class::Datetime.new(
        kind: kind, year: year, month: month, day: day, hour: hour,
        minute: minute, second: second, nanosecond: nanosecond,
        offset_seconds: offset_seconds
      )
    end

    it "spells each kind canonically" do
      expect(datetime(offset_seconds: 19_800, nanosecond: 500_000_000).to_s)
        .to eq("1979-05-27T07:32:00.5+05:30")
      expect(datetime(offset_seconds: 0).to_s).to eq("1979-05-27T07:32:00Z")
      expect(datetime(kind: :local, nanosecond: 123_456_789).to_s)
        .to eq("1979-05-27T07:32:00.123456789")
      expect(datetime(kind: :date).to_s).to eq("1979-05-27")
      expect(datetime(kind: :time, nanosecond: 100_000_000).to_s)
        .to eq("07:32:00.1")
    end

    it "compares structurally and hashes by value" do
      a = datetime(offset_seconds: 0)
      b = datetime(offset_seconds: 0)
      expect(a).to eq(b)
      expect(a.hash).to eq(b.hash)
      expect(a).not_to eq(datetime(kind: :local))
      expect(a).not_to eq(datetime(offset_seconds: 3600))
      expect(a).not_to eq(datetime(offset_seconds: 0, nanosecond: 1))
    end
  end

  describe "Reader and Emitter (canonical form machinery)" do
    it "re-emits every canonical vector from its parsed tree (fixed point)" do
      canonical_vectors.each do |name, _input, expected|
        tree = Canon::Toml::Reader.parse(expected)
        expect(described_class.format(tree)).to eq(expected), name
      end
    end

    it "normalizes engine-emission surface syntax" do
      tree = Canon::Toml::Reader.parse(
        "point = {x = 1, y = 'v'}\nb = [1, 2.0, 3e2]\n[[arr]]\nz = 1\n",
      )
      expect(described_class.format(tree)).to eq(
        "b = [1, 2.0, 300.0]\n\n[[arr]]\nz = 1\n\n[point]\nx = 1\ny = \"v\"\n",
      )
    end

    it "reads engine-emitted date-times, escapes and quoted keys" do
      tree = Canon::Toml::Reader.parse(
        "'a b' = \"line\\nnext\"\nd = 1979-05-27T07:32:00.5+05:30\nn = -0.0\n",
      )
      expect(described_class.format(tree)).to eq(
        "\"a b\" = \"line\\nnext\"\nd = 1979-05-27T07:32:00.5+05:30\nn = 0.0\n",
      )
    end

    it "rejects malformed emission text with TomlError" do
      ["a = {", "a = [1, 2", "a = \"unterminated", "[a\n",
       "a = 1 trailing\n", "a = 1\nb = {c = }\n"].each do |text|
        expect { Canon::Toml::Reader.parse(text) }
          .to raise_error(Canon::TomlError), text.inspect
      end
    end

    it "enforces the node limit in the reader" do
      expect { Canon::Toml::Reader.parse("a = 1\nb = 2\n", max_nodes: 2) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:toml_nodes)
          expect(error.limit).to eq(2)
        }
      expect(Canon::Toml::Reader.parse("a = 1\nb = 2\n", max_nodes: 3))
        .to eq("a" => 1, "b" => 2)
    end

    it "rejects unsupported values in format" do
      expect { described_class.format([1, 2]) }
        .to raise_error(Canon::TomlError, /must be a table/)
      expect { described_class.format("a" => nil) }
        .to raise_error(Canon::TomlError, /no null value/)
      expect { described_class.format("a" => :sym) }
        .to raise_error(Canon::TomlError, /unsupported TOML value/)
    end

    it "diffs parsed trees without the engine" do
      a = Canon::Toml::Reader.parse("a = 1\nb = [1, 2]\n[t]\nx = true\n")
      b = Canon::Toml::Reader.parse("a = 2\nb = [1, 3]\n[t]\nx = true\n")
      result = Canon::Toml::Comparison.diff_trees(a, b)
      expect(result.differences.map { |d| [d.path, d.kind] })
        .to eq([["a", :unequal_primitives], ["b[1]", :unequal_primitives]])
      expect(Canon::Toml::Comparison.diff_trees(a, a)).to be_equivalent
      strict = Canon::Toml::Comparison.diff_trees(
        Canon::Toml::Reader.parse("b = 1\na = 2\n"),
        Canon::Toml::Reader.parse("a = 2\nb = 1\n"),
        strict_key_order: true,
      )
      expect(strict.differences.map { |d| [d.path, d.kind] })
        .to eq([["(key order)", :unequal_hash_key_order]])
    end
  end

  # The engine-free machinery (Reader/Emitter/Datetime/Comparison over
  # parsed trees) always runs; the source-level API needs the teptris
  # engine gem, which is not a gemspec dependency of canon (owner
  # decision), so the engine-backed examples are skipped with an
  # explicit pending message when the gem is not in the bundle.
  context "with the teptris engine" do
    before do
      skip "teptris gem not available in this bundle" unless described_class.available?
    end

    describe ".canonical_form" do
      it "emits the shared canonical-form vectors" do
        canonical_vectors.each do |name, input, expected|
          expect(described_class.canonical_form(input)).to eq(expected), name
        end
      end

      it "is idempotent over every vector" do
        canonical_vectors.each do |name, input, expected|
          canonical = described_class.canonical_form(input)
          expect(canonical).to eq(expected), name
          expect(described_class.canonical_form(canonical)).to eq(canonical), name
        end
      end

      it "keeps only TOML 1.0-compatible syntax in the canonical form" do
        canonical = described_class.canonical_form(
          "a = \"\\e\"\nb = \"\\x41\"\nc = 07:32\nd = {\n  x = 1, # c\n  y = 2,\n}\n",
        )
        expect(canonical).to eq(
          "a = \"\\u001B\"\nb = \"A\"\nc = 07:32:00\n\n[d]\nx = 1\ny = 2\n",
        )
      end

      it "rejects non-String input and malformed TOML with typed errors" do
        expect { described_class.canonical_form(42) }
          .to raise_error(Canon::TomlError, /must be a String/)

        {
          "a = " => "expected value",
          "a = 1\na = 2\n" => "duplicate key",
          "a = \"unterminated\n" => "unterminated string",
          "a = 99999999999999999999\n" => "integer out of range",
          "a = 1979-13-45T99:00:00Z\n" => "invalid month",
          "[a\n" => "expected ']'",
          "a = {b = 1}\n[a]\nc = 2\n" => "defined more than once",
        }.each do |input, needle|
          expect { described_class.canonical_form(input) }
            .to raise_error(Canon::TomlParseError) { |error|
              expect(error.message).to include(needle)
              expect(error.message).to match(/\(line \d+, column \d+\)/)
              expect(error.line).to be_a(Integer)
              expect(error.column).to be_a(Integer)
            }
        end
      end
    end

    describe ".canonical_digest" do
      it "is the SHA-256 hex digest of the canonical form" do
        input = "b = 2\na = 1\n"
        canonical = described_class.canonical_form(input)
        expect(described_class.canonical_digest(input))
          .to eq(OpenSSL::Digest::SHA256.hexdigest(canonical))
      end

      it "accepts the algorithm keyword and matches the top-level wrapper" do
        input = "b = 2\na = 1\n"
        canonical = described_class.canonical_form(input)
        expect(described_class.canonical_digest(input, algorithm: "sha512"))
          .to eq(OpenSSL::Digest::SHA512.hexdigest(canonical))
        expect(Canon.toml_canonical_digest(input))
          .to eq(described_class.canonical_digest(input))
      end
    end

    describe ".equivalent?" do
      it "treats surface forms of the same data as equivalent" do
        [
          ["a = {b = 1, c = 2}\n", "[a]\nc = 2\nb = 1\n"],
          ["a.b = 1\n", "[a]\nb = 1\n"],
          ["a = [{x = 1}, {y = 2}]\n", "[[a]]\nx = 1\n[[a]]\ny = 2\n"],
          ["s = 'raw'\n", "s = \"raw\"\n"],
          ["s = \"\\u0041\"\n", "s = \"A\"\n"],
          ["s = \"\"\"\nline\\nnext\"\"\"\n", "s = \"line\\nnext\"\n"],
          ["i = 0x10\n", "i = 16\n"],
          ["i = 1_000\n", "i = 1000\n"],
          ["f = 3e2\n", "f = 300.0\n"],
          ["f = -0.0\n", "f = 0.0\n"],
          ["f = nan\n", "f = +nan\n"],
          ["t = 1979-05-27T07:32:00Z\n", "t = 1979-05-27T07:32:00+00:00\n"],
          ["t = 1979-05-27t07:32:00z\n", "t = 1979-05-27 07:32:00Z\n"],
          ["t = 1979-05-27T07:32:00.5\n", "t = 1979-05-27T07:32:00.500\n"],
          ["t = 07:32\n", "t = 07:32:00\n"],
          ["a = \"\\e\"\n", "a = \"\\u001B\"\n"],
          ["a = \"\\x41\"\n", "a = \"A\"\n"],
          ["# c\nb = 2\na = 1\n", "a = 1\nb = 2\n"],
        ].each do |first, second|
          expect(described_class.equivalent?(first, second))
            .to be(true), "#{first.inspect} vs #{second.inspect}"
          expect(described_class.canonical_form(first))
            .to eq(described_class.canonical_form(second))
        end
      end

      it "keeps type-distinct values inequivalent" do
        [
          ["a = 1\n", "a = 1.0\n"],
          ["a = \"1\"\n", "a = 1\n"],
          ["a = true\n", "a = \"true\"\n"],
          ["t = 1979-05-27T07:32:00+05:30\n", "t = 1979-05-27T02:02:00Z\n"],
          ["t = 1979-05-27\n", "t = 1979-05-27T00:00:00\n"],
          ["t = 07:32:00\n", "t = \"07:32:00\"\n"],
          ["a = []\n", "a = [{x = 1}]\n"],
          ["a = [1, 2]\n", "a = [1, 2, 3]\n"],
          ["a = 1\nb = 2\n", "a = 1\n"],
        ].each do |first, second|
          expect(described_class.equivalent?(first, second))
            .to be(false), "#{first.inspect} vs #{second.inspect}"
        end
      end

      it "is exposed through the top-level wrapper" do
        expect(Canon.toml_equivalent?("a = 1\n", "a = 1\n")).to be(true)
      end
    end

    describe ".parse and .format" do
      it "parses into the value tree with typed date-times and document order" do
        tree = described_class.parse(
          "b = 2\n[t]\nz = 1979-05-27\nx = 1.5\na = [1, \"two\", true]\n" \
          "od = 1979-05-27T07:32:00.5+05:30\nlt = 07:32\n",
        )
        expect(tree.keys).to eq(%w[b t])
        expect(tree["b"]).to eq(2)
        table = tree["t"]
        expect(table.keys).to eq(%w[z x a od lt])
        expect(table["z"]).to be_a(Canon::Toml::Datetime)
        expect(table["z"].kind).to eq(:date)
        expect(table["z"].to_s).to eq("1979-05-27")
        expect(table["od"].kind).to eq(:offset)
        expect(table["od"].nanosecond).to eq(500_000_000)
        expect(table["od"].offset_seconds).to eq(19_800)
        expect(table["od"].to_s).to eq("1979-05-27T07:32:00.5+05:30")
        expect(table["lt"].kind).to eq(:time)
        expect(table["lt"].to_s).to eq("07:32:00")
        expect(table["a"]).to eq([1, "two", true])
        expect(table["x"]).to eq(1.5)
      end

      it "formats a parsed tree back to canonical TOML" do
        source = "point = { x = 1, y = 2 }\n[[arr]]\nz = 1\n"
        tree = described_class.parse(source)
        expect(described_class.format(tree)).to eq(described_class.canonical_form(source))
      end

      it "round-trips date-time kinds and precision through parse/format" do
        source = "od = 1979-05-27T07:32:00.123456+05:30\nld = 1979-05-27T07:32:00\n" \
                 "d = 1979-05-27\nt = 07:32:00.5\n"
        canonical = "d = 1979-05-27\nld = 1979-05-27T07:32:00\n" \
                    "od = 1979-05-27T07:32:00.123456+05:30\nt = 07:32:00.5\n"
        expect(described_class.canonical_form(source)).to eq(canonical)
        expect(described_class.equivalent?(source, described_class.canonical_form(source)))
          .to be(true)
      end

      it "rejects non-table roots and unsupported values in format" do
        expect { described_class.format([1, 2]) }
          .to raise_error(Canon::TomlError, /must be a table/)
        expect { described_class.format("a" => nil) }
          .to raise_error(Canon::TomlError, /no null value/)
        expect { described_class.format("a" => :sym) }
          .to raise_error(Canon::TomlError, /unsupported TOML value/)
      end
    end

    describe ".diff" do
      it "reports structured differences with the canon diff vocabulary" do
        result = described_class.diff("a = 1\n", "a = 2\n")
        expect(result).not_to be_equivalent
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["a", :unequal_primitives]])
        expect(result.differences[0].value_a).to eq("1")
        expect(result.differences[0].value_b).to eq("2")

        result = described_class.diff("a = 1\n", "a = 1.0\n")
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["a", :unequal_types]])

        result = described_class.diff("a = 1\nb = 2\n", "a = 1\nc = 3\n")
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["b", :missing_hash_key], ["c", :missing_hash_key]])
        expect(result.differences[0].value_a).to eq("2")
        expect(result.differences[0].value_b).to be_nil
        expect(result.differences[1].value_a).to be_nil
        expect(result.differences[1].value_b).to eq("3")

        result = described_class.diff("a = [1, 2]\n", "a = [1, 2, 3]\n")
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["a", :unequal_array_lengths]])

        result = described_class.diff("a = [1, 2, 3]\n", "a = [1, 9, 3]\n")
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["a[1]", :unequal_primitives]])

        result = described_class.diff("[t]\nx = 1\n", "[t]\nx = \"one\"\n")
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["t.x", :unequal_types]])

        result = described_class.diff("t = 1979-05-27\n", "t = 1979-05-27T00:00:00\n")
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["t", :unequal_types]])

        expect(described_class.diff("f = nan\n", "f = nan\n")).to be_equivalent
      end

      it "supports strict table key order" do
        result = described_class.diff("b = 1\na = 2\n", "a = 2\nb = 1\n",
                                      strict_key_order: true)
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["(key order)", :unequal_hash_key_order]])

        result = described_class.diff("[t]\nb = 1\na = 2\n", "[t]\na = 2\nb = 1\n",
                                      strict_key_order: true)
        expect(result.differences.map { |d| [d.path, d.kind] })
          .to eq([["t.(key order)", :unequal_hash_key_order]])

        # default profile ignores key order
        expect(described_class.diff("b = 1\na = 2\n", "a = 2\nb = 1\n"))
          .to be_equivalent
      end

      it "is exposed through the top-level wrapper" do
        result = Canon.toml_diff("a = 1\n", "a = 2\n")
        expect(result).to be_a(Canon::Toml::DiffResult)
        expect(result).not_to be_equivalent
      end
    end

    describe "toml-test corpus" do
      it "canonicalizes every valid vector and refuses every invalid vector" do
        root = File.expand_path("../fixtures/toml/toml-test", __dir__)
        valid = Dir.glob(File.join(root, "valid", "**", "*.toml"))
        invalid = Dir.glob(File.join(root, "invalid", "**", "*.toml"))
        expect(valid.size).to be >= 20
        expect(invalid.size).to be >= 10
        valid.each do |path|
          input = File.read(path)
          canonical = described_class.canonical_form(input)
          expect(described_class.canonical_form(canonical)).to eq(canonical), path
          expect(described_class.equivalent?(input, canonical)).to be(true), path
          # The canonical form is portable to a strict TOML 1.0 parser
          # (the moxml TOML face's strict-mode token is :toml_1_0).
          # rubocop:disable-next Naming/VariableNumber
          strict_mode = :toml_1_0
          expect { Moxml::TOML.parse(canonical, strict: strict_mode) }
            .not_to raise_error
        end
        invalid.each do |path|
          expect { described_class.canonical_form(File.read(path)) }
            .to raise_error(Canon::TomlParseError), path
        end
      end
    end

    describe "hazard limits" do
      it "refuses nesting deeper than MAX_DEPTH with :toml_depth" do
        expect(described_class::MAX_DEPTH).to eq(512)
        deep = "a = #{'[' * (described_class::MAX_DEPTH + 20)}0" \
               "#{']' * (described_class::MAX_DEPTH + 20)}\n"
        expect { described_class.canonical_form(deep) }
          .to raise_error(Canon::SizeLimitExceededError) { |error|
            expect(error.limit_type).to eq(:toml_depth)
            expect(error.limit).to eq(described_class::MAX_DEPTH)
          }
      end

      it "enforces MAX_NODES with :toml_nodes" do
        expect(described_class::MAX_NODES).to eq(1_000_000)
        expect { Canon::Toml::Reader.parse("a = 1\nb = 2\n", max_nodes: 2) }
          .to raise_error(Canon::SizeLimitExceededError) { |error|
            expect(error.limit_type).to eq(:toml_nodes)
            expect(error.limit).to eq(2)
          }
        # under the limit the same document parses
        expect(Canon::Toml::Reader.parse("a = 1\nb = 2\n", max_nodes: 3))
          .to eq("a" => 1, "b" => 2)
      end
    end

    describe "patch over the TOML data model" do
      it "generates and applies RFC 6902 operations round-trip" do
        from = "a = 1\nb = 2\n[t]\nx = \"one\"\narr = [1, 2]\n"
        to = "a = 1\nb = 3\n[t]\nx = \"one\"\narr = [1, 2, 3]\n[c]\nd = true\n"

        ops = Canon::Patch.generate(from, to, format: :toml)
        expect(ops).not_to be_empty
        text = Canon::Patch.serialize(ops, pretty: false)
        applied = Canon::Patch.apply(from, text, format: :toml)
        expect(applied).to eq(described_class.canonical_form(to))

        expect(Canon::Patch.generate(from, from, format: :toml)).to eq([])
      end

      it "refuses to carry a date-time in an operation and preserves it otherwise" do
        expect { Canon::Patch.generate("t = 1979-05-27\n", "t = 1980-01-01\n", format: :toml) }
          .to raise_error(Canon::PatchUnrepresentableError, /date-time/)
        expect { Canon::Patch.generate("a = 1\n", "[t]\nwhen = 1979-05-27\n", format: :toml) }
          .to raise_error(Canon::PatchUnrepresentableError, /date-time/)

        applied = Canon::Patch.apply("t = 1979-05-27\na = 1\n",
                                     '[{"op":"replace","path":"/a","value":2}]',
                                     format: :toml)
        expect(applied).to eq("a = 2\nt = 1979-05-27\n")
      end

      it "refuses null values and out-of-range integers" do
        expect do
          Canon::Patch.apply("a = 1\n",
                             '[{"op":"replace","path":"/a","value":null}]',
                             format: :toml)
        end.to raise_error(Canon::PatchUnrepresentableError, /no null value/)
        expect do
          Canon::Patch.apply("a = 1\n",
                             '[{"op":"replace","path":"/a","value":18446744073709551616}]',
                             format: :toml)
        end.to raise_error(Canon::PatchUnrepresentableError, /64-bit/)
      end
    end

    describe "top-level wrappers" do
      it "exposes the canonical form, digest, equivalence and diff" do
        source = "b = 2\na = 1\n"
        expect(Canon.toml_canonical_form(source))
          .to eq(described_class.canonical_form(source))
        expect(Canon.toml_canonical_digest(source))
          .to eq(described_class.canonical_digest(source))
        expect(Canon.toml_equivalent?("a = 1\n", "a = 1\n")).to be(true)
        expect(Canon.toml_diff("a = 1\n", "a = 2\n")).not_to be_equivalent
      end
    end
  end

  it "records the toml-test conformance matrix row" do
    expect(TomlSuiteGate.valid_paths.length +
           TomlSuiteGate.invalid_paths.length).to eq(39)
    TomlSuiteGate.record_conformance if ConformanceRegistry.enabled?
  end
end
