# frozen_string_literal: true

require "spec_helper"

# Review gate for docs/_references/toml-canonical-form.adoc: the law
# tokens asserted here read the implementation's own constants and
# methods, so a TOML-lane change without a doc update fails.
RSpec.describe "toml-canonical-form document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/toml-canonical-form.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists and cites the standards anchors" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("TOML 1.1")
    expect(doc).to include("TOML 1.0")
    expect(doc).to include("RFC 3339")
    expect(doc).to include("RFC 8785")
    expect(doc).to include("U+007F")
    expect(doc).to include("-0.0")
    expect(doc).to include("1e+300")
  end

  it "cites the module entry points and the top-level wrappers" do
    %w[
      Canon::Toml.canonical_form Canon::Toml.canonical_digest
      Canon::Toml.equivalent? Canon::Toml.diff Canon::Toml.parse
      Canon::Toml.format Canon::Toml.value_text Canon::Toml.available?
      Moxml::TOML Moxml::FormatParseError Canon.toml_canonical_form
      Canon.toml_canonical_digest Canon.toml_equivalent? Canon.toml_diff
    ].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
  end

  it "cites the default algorithm and hazard limits from the implementation" do
    expect(doc).to include(Canon::Toml::DEFAULT_ALGORITHM)
    expect(Canon::Toml::DEFAULT_ALGORITHM).to eq("sha256")
    expect(doc).to include("Canon::Toml::MAX_DEPTH")
    expect(doc).to include("Canon::Toml::MAX_NODES")
    expect(doc).to include(Canon::Toml::MAX_DEPTH.to_s)
    expect(doc).to include("1,000,000")
    expect(Canon::Toml::MAX_DEPTH).to eq(512)
    expect(Canon::Toml::MAX_NODES).to eq(1_000_000)
  end

  it "cites the error classes and the limit kinds" do
    %w[
      Canon::TomlError Canon::TomlParseError Canon::TomlUnavailableError
      Canon::SizeLimitExceededError :toml_depth :toml_nodes
      Canon::PatchUnrepresentableError
    ].each do |token|
      expect(doc).to include(token), "error token #{token} not documented"
    end
  end

  it "cites the data model and diff surface" do
    %w[
      Canon::Toml::Datetime Canon::Toml::Reader Canon::Toml::Emitter
      Canon::Toml::DiffResult Canon::Toml::Difference
      :offset :local :date :time nanosecond offset_seconds
      :missing_hash_key :unequal_hash_key_order :unequal_array_lengths
      :unequal_types :unequal_primitives
    ].each do |token|
      expect(doc).to include(token), "model token #{token} not documented"
    end
  end

  it "exercises the canonical form the doc states" do
    # Engine-free: the reader consumes the engine's canonical emission
    # (literal strings, header sections) and the emitter reproduces the
    # canonical bytes the doc example states.
    expected = "a = 1\nb = 2\n\n[t]\nx = 16\ny = \"v\"\n"
    expect(doc).to include('"a = 1\nb = 2\n\n[t]\nx = 16\ny = \"v\"\n"')
    tree = Canon::Toml::Reader.parse("b = 2\na = 1\n\n[t]\ny = 'v'\nx = 16\n")
    canonical = Canon::Toml.format(tree)
    expect(canonical).to eq(expected)
    expect(Canon::Toml.format(Canon::Toml::Reader.parse(canonical)))
      .to eq(canonical)
  end

  it "exercises the equivalence and diff laws the doc states" do
    expect(Canon::Toml.value_text("a" => { "b" => 1 })).to eq("{a = {b = 1}}")
    expect(Canon::Toml.value_text([1, "x"])).to eq('[1, "x"]')
    inline = Canon::Toml::Reader.parse("a = {b = 1}\n")
    section = Canon::Toml::Reader.parse("[a]\nb = 1\n")
    expect(Canon::Toml.format(inline)).to eq(Canon::Toml.format(section))
    result = Canon::Toml::Comparison.diff_trees(
      Canon::Toml::Reader.parse("a = 1\n"),
      Canon::Toml::Reader.parse("a = \"one\"\n"),
    )
    expect(result).not_to be_equivalent
    expect(result.differences.first.path).to eq("a")
    expect(result.differences.first.kind).to eq(:unequal_types)
  end
end
