# frozen_string_literal: true

# rubocop:disable RSpec/SpecFilePathFormat, RSpec/DescribeMethod

require "spec_helper"
require "support/json_schema_checker"
require "canon/cli"
require "canon/commands/diff_command"
require "stringio"
require "tmpdir"

RSpec.describe Canon::Commands::DiffCommand, "schema-aware mode" do
  let(:fixture_dir) do
    File.join(__dir__, "../../fixtures/schema_aware")
  end
  let(:report_schema) do
    Canon::JsonParsing.parse(
      File.read(File.join(__dir__, "../../../docs/schemas/diff-v1.schema.json")),
    )
  end

  def invoke(options, *args)
    stdout = StringIO.new
    stderr = StringIO.new
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = stdout
    $stderr = stderr
    status = 0
    begin
      described_class.new(options).run(*args)
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = old_stdout
      $stderr = old_stderr
    end
    [stdout.string, stderr.string, status]
  end

  def fixture(name)
    File.join(fixture_dir, name)
  end

  it "treats reordered xs:all XML documents as equivalent" do
    stdout, stderr, status = invoke(
      { schema: fixture("all_order.xsd"), color: false },
      fixture("order_a.xml"), fixture("order_b.xml")
    )
    expect(status).to eq(0)
    expect(stderr).to eq("")
    expect(stdout).to include("semantically equivalent")
  end

  it "renders schema annotations for sequence order differences" do
    stdout, _stderr, status = invoke(
      { schema: fixture("sequence_order.xsd"), color: false },
      fixture("order_a.xml"), fixture("order_b.xml")
    )
    expect(status).to eq(1)
    expect(stdout).to include("schema:")
    expect(stdout).to include("schema_path=")
    expect(stdout).to include("kind=order")
  end

  it "emits diff-v1 JSON with schema annotations and validates" do
    stdout, _stderr, status = invoke(
      { schema: fixture("order.schema.json"), output_format: "json" },
      fixture("order_a.json"), fixture("order_b.json")
    )
    expect(status).to eq(1)
    report = Canon::JsonParsing.parse(stdout)
    expect(JsonSchemaChecker.errors(report, report_schema)).to eq([])
    annotated = report["differences"].find { |diff| diff["schema"] }
    expect(annotated["schema"]).to include(
      "schema_path", "schema_type", "schema_required",
      "schema_change_kind"
    )
    keyed = report["differences"].find do |diff|
      diff["schema"] && diff["schema"]["identity_key"] == "no=1"
    end
    expect(keyed).not_to be_nil
  end

  it "supports the semantic algorithm through the CLI" do
    stdout, _stderr, status = invoke(
      { schema: fixture("order.schema.json"), diff_algorithm: "semantic",
        output_format: "json" },
      fixture("order_a.json"), fixture("order_b.json")
    )
    expect(status).to eq(1)
    report = Canon::JsonParsing.parse(stdout)
    expect(report["algorithm"]).to eq("semantic")
    dimensions = report["differences"].map { |diff| diff["dimension"] }
    expect(dimensions).to include("moved")
  end

  it "supports YAML fixtures and the schema-dialect override" do
    stdout, _stderr, status = invoke(
      { schema: fixture("order.schema.json"),
        schema_dialect: "json_schema", output_format: "json" },
      fixture("order_a.yaml"), fixture("order_b.yaml")
    )
    expect(status).to eq(1)
    report = Canon::JsonParsing.parse(stdout)
    expect(report["left"]["format"]).to eq("yaml")
    expect(report["differences"].map { |diff| diff["dimension"] })
      .to include("typed_value")
  end

  it "reports missing schema files as an error status" do
    _stdout, stderr, status = invoke(
      { schema: "/nonexistent/schema.json", color: false },
      fixture("order_a.json"), fixture("order_b.json")
    )
    expect(status).to eq(2)
    expect(stderr).to include("Error:")
  end

  it "compares TOML fixtures when the TOML engine is available" do
    skip "teptris gem not available in this bundle" unless Canon::Toml.available?

    stdout, _stderr, status = invoke(
      { schema: fixture("order.schema.json"), output_format: "json" },
      fixture("order_a.toml"), fixture("order_b.toml")
    )
    expect(status).to eq(1)
    report = Canon::JsonParsing.parse(stdout)
    expect(report["left"]["format"]).to eq("toml")
  end

  it "renders TOML native type and array-of-tables annotations" do
    skip "teptris gem not available in this bundle" unless Canon::Toml.available?

    stdout, _stderr, status = invoke(
      { schema: fixture("toml_types.schema.json"), output_format: "json" },
      fixture("toml_types_a.toml"), fixture("toml_types_b.toml")
    )
    expect(status).to eq(1)
    report = Canon::JsonParsing.parse(stdout)
    expect(report["left"]["format"]).to eq("toml")
    expect(report["differences"].map { |diff| diff["dimension"] })
      .to include("typed_value", "element_order")
    keyed = report["differences"].find do |diff|
      diff["schema"] && diff["schema"]["identity_key"] == "id=a"
    end
    expect(keyed).not_to be_nil
    expect(JsonSchemaChecker.errors(report, report_schema)).to eq([])
  end

  it "compares multi-document YAML streams and selects the YAML schema" do
    stdout, _stderr, status = invoke(
      { schema: fixture("yaml_stream.schema.json"),
        output_format: "json" },
      fixture("yaml_stream_a.yaml"), fixture("yaml_stream_b.yaml")
    )
    expect(status).to eq(1)
    report = Canon::JsonParsing.parse(stdout)
    paths = report["differences"].map { |diff| diff["path"] }
    expect(paths).to include("/documents/1/id")
    core, _err, core_status = invoke(
      { schema: fixture("order.schema.json"),
        yaml_schema: "failsafe", color: false },
      fixture("order_a.yaml"), fixture("order_b.yaml")
    )
    expect(core_status).to eq(1)
    expect(core).to include("typed_value")
  end

  it "accepts numeric tolerance and unicode normalization options" do
    left = File.join(Dir.mktmpdir, "left.json")
    right = File.join(Dir.mktmpdir, "right.json")
    File.write(left, '{"amount":1.0,"name":"caf\\u00e9"}')
    File.write(right, '{"amount":1.005,"name":"cafe\\u0301"}')
    schema = File.join(Dir.mktmpdir, "schema.json")
    File.write(schema, '{"type":"object","properties":{' \
                       '"amount":{"type":"number"},"name":{"type":"string"}}}')
    stdout, _stderr, status = invoke(
      { schema: schema, numeric_tolerance: "0.01",
        unicode_normalization: "nfc", color: false },
      left, right
    )
    expect(status).to eq(0)
    expect(stdout).to include("semantically equivalent")
  end
end

# rubocop:enable RSpec/SpecFilePathFormat, RSpec/DescribeMethod
