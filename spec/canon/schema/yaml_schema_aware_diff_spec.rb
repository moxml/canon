# frozen_string_literal: true

# rubocop:disable RSpec/SpecFilePathFormat, RSpec/DescribeMethod

require "spec_helper"

RSpec.describe Canon::Schema::AwareDiff, "YAML native schema-aware diff" do
  def fixture(name)
    File.read(File.join(__dir__, "../../fixtures/schema_aware", name))
  end

  def diff_fixture(left, right, schema_name, **options)
    described_class.diff(fixture(left), fixture(right),
                         schema: fixture(schema_name), format: :yaml,
                         **options)
  end

  def diff_node(result, path, dimension = nil)
    result.differences.find do |diff|
      diff.path == path && (dimension.nil? || diff.dimension == dimension)
    end
  end

  it "compares native YAML tags and explicit tag resolution" do
    result = diff_fixture("yaml_scalars_a.yaml", "yaml_scalars_b.yaml",
                          "yaml_scalars.schema.json")
    expect(result.format).to eq(:yaml)
    tag_count = diff_node(result, "/count", :yaml_tag)
    expect(tag_count.reason).to include("!!int", "!!str")
    expect(tag_count.schema_change_kind).to eq(:yaml_tag)
    custom = diff_node(result, "/custom", :yaml_tag)
    expect(custom.reason).to include("!Foo", "!Bar")
    validation = result.differences.select { |d| d.dimension == :schema_validation }
    expect(validation.map(&:path)).to include("/count")
    expect(result.differences.map(&:path)).not_to include("/issued", "/label")
  end

  it "attaches JSON Schema facet validation annotations" do
    result = diff_fixture("yaml_facets_a.yaml", "yaml_facets_b.yaml",
                          "yaml_facets.schema.json")
    validation = result.differences.select { |d| d.dimension == :schema_validation }
    expect(validation.map(&:path)).to include("/code", "/status")
    expect(validation.map(&:schema_change_kind))
      .to all(eq(:facet_violation))
  end

  it "resolves anchors, aliases and merge keys to equivalent data" do
    result = diff_fixture("yaml_anchors_a.yaml", "yaml_anchors_b.yaml",
                          "yaml_scalars.schema.json")
    expect(result.equivalent?).to be(true)
  end

  it "treats anchor names as presentation unless identity selects them" do
    schema = { "type" => "object" }
    plain = described_class.diff("a: &one 1\n", "a: &two 1\n",
                                 schema: schema, format: :yaml)
    anchor_schema = {
      "type" => "array",
      "items" => {
        "type" => "object",
        "x-key" => { "name" => "by-anchor", "fields" => ["$anchor"] },
        "properties" => { "v" => { "type" => "integer" } },
      },
    }
    keyed = described_class.diff(
      "- &a {v: 1}\n- &b {v: 2}\n", "- &b {v: 2}\n- &a {v: 9}\n",
      schema: anchor_schema, format: :yaml
    )
    expect(plain.equivalent?).to be(true)
    value = keyed.differences.find { |diff| diff.dimension == :typed_value }
    expect(value.identity_key).to eq("$anchor=a")
    expect(value.path).to eq("/$anchor=a/v")
  end

  it "compares multi-document streams per document with alignment" do
    result = diff_fixture("yaml_stream_a.yaml", "yaml_stream_b.yaml",
                          "yaml_stream.schema.json")
    value = diff_node(result, "/documents/1/id", :typed_value)
    expect(value).not_to be_nil
    expect(value.schema_type).to eq("xs:integer")
    expect(result.differences.map(&:path)).not_to include("/documents/0/id")
  end

  it "reports document count and document alignment differences" do
    schema = fixture("yaml_stream.schema.json")
    single = "---\nid: 1\nname: first\n"
    shorter = described_class.diff(fixture("yaml_stream_a.yaml"), single,
                                   schema: schema, format: :yaml)
    expect(shorter.differences.map(&:schema_change_kind))
      .to include(:document_count, :missing_document)
    missing = diff_node(shorter, "/documents/1")
    expect(missing).not_to be_nil
    empty_stream = described_class.diff("# comment\n", "---\n\n",
                                        schema: { "type" => "object" },
                                        format: :yaml)
    expect(empty_stream.equivalent?).to be(false)
    expect(empty_stream.differences.map(&:schema_change_kind))
      .to include(:document_count, :unexpected_document)
  end

  it "prefixes validation violations for stream documents" do
    schema = fixture("yaml_stream.schema.json")
    result = described_class.diff("---\nid: 1\n---\nid: nope\n",
                                  "---\nid: 1\n---\nid: 2\n",
                                  schema: schema, format: :yaml)
    validation = result.differences.select { |d| d.dimension == :schema_validation }
    expect(validation.map(&:path)).to include("/documents/1/id")
    expect(validation.map(&:schema_change_kind)).to include(:type_mismatch)
  end

  it "applies the selected YAML schema for implicit resolution" do
    schema = { "type" => "object" }
    core = described_class.diff("a: 1\n", "a: \"1\"\n",
                                schema: schema, format: :yaml)
    failsafe = described_class.diff("a: 1\n", "a: \"1\"\n",
                                    schema: schema, format: :yaml,
                                    yaml_schema: :failsafe)
    expect(core.differences.map(&:dimension)).to include(:yaml_tag)
    expect(failsafe.equivalent?).to be(true)
    numeric = described_class.diff(
      "amount: 1\n", "amount: 1.0\n",
      schema: { "type" => "object",
                "properties" => { "amount" => { "type" => "number" } } },
      format: :yaml, yaml_schema: :json
    )
    expect(numeric.equivalent?).to be(true)
  end

  it "refuses cyclic and unknown alias inputs cleanly" do
    schema = { "type" => "array" }
    expect do
      described_class.diff(fixture("yaml_cyclic.yaml"), "[]\n",
                           schema: schema, format: :yaml)
    end.to raise_error(Canon::Schema::InvalidInstanceError, /cyclic/)
    expect do
      described_class.diff(fixture("yaml_unknown_alias.yaml"), "a: 1\n",
                           schema: { "type" => "object" }, format: :yaml)
    end.to raise_error(Canon::Schema::InvalidInstanceError, /unknown YAML alias/)
  end

  it "leaves the canonical YAML wire form unchanged" do
    source = fixture("yaml_anchors_a.yaml")
    before = Canon.digest_yaml(source)
    described_class.diff(source, fixture("yaml_anchors_b.yaml"),
                         schema: fixture("yaml_scalars.schema.json"),
                         format: :yaml)
    expect(Canon.digest_yaml(source)).to eq(before)
    expect(Canon::YamlParsing.safe_load(source))
      .to eq(Canon::YamlParsing.safe_load(fixture("yaml_anchors_b.yaml")))
  end
end

# rubocop:enable RSpec/SpecFilePathFormat, RSpec/DescribeMethod
