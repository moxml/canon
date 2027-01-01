# frozen_string_literal: true

# rubocop:disable RSpec/InstanceVariable

require "spec_helper"
require "canon/cli"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe Canon::Commands::SchemaDiffCommand do
  around do |example|
    Dir.mktmpdir("canon-schema-diff") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_file(name, content)
    path = File.join(@dir, name)
    File.write(path, content)
    path
  end

  def capture_io
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    result = yield
    [result, $stdout.string, $stderr.string]
  ensure
    $stdout = old_stdout
    $stderr = old_stderr
  end

  let(:old_json) do
    write_file("old.json",
               '{"type":"object","properties":{"id":{"type":"string"}},' \
               '"required":["id"],"additionalProperties":false}')
  end
  let(:compatible_json) do
    write_file("new.json",
               '{"type":"object","properties":{"id":{"type":"string"},' \
               '"note":{"type":"string","minLength":1}},' \
               '"required":["id"],"additionalProperties":false}')
  end
  let(:incompatible_json) do
    write_file("bad.json",
               '{"type":"object","properties":{"id":{"type":"integer"}},' \
               '"required":["id"],"additionalProperties":false}')
  end

  it "returns SUCCESS for a backward-compatible schema change" do
    code, out, = capture_io do
      described_class.new({}).run(old_json, compatible_json)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::SUCCESS)
    expect(out).to include("Compatibility: compatible")
    expect(out).to include("Backward (old instances -> new schema): compatible")
    expect(out).to include("property_added")
  end

  it "returns DIFFERENCES for an incompatible change" do
    code, out, = capture_io do
      described_class.new({}).run(old_json, incompatible_json)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::DIFFERENCES)
    expect(out).to include("Compatibility: incompatible")
    expect(out).to include("type_changed")
    expect(out).to include("/id")
  end

  it "emits JSON output with granular changes" do
    code, out, = capture_io do
      described_class.new(format: "json").run(old_json, incompatible_json)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::DIFFERENCES)
    data = JSON.parse(out)
    expect(data["dialect"]).to eq("json_schema")
    expect(data["backward"]).to eq("incompatible")
    expect(data["forward"]).to eq("incompatible")
    expect(data["compatible"]).to be(false)
    expect(data["changes"].first["kind"]).to eq("type_changed")
  end

  it "emits SARIF output with warning level for unknown changes" do
    old_schema = write_file(
      "old-pattern.json",
      '{"type":"string","pattern":"^A"}',
    )
    new_schema = write_file(
      "new-pattern.json",
      '{"type":"string","pattern":"^B"}',
    )
    code, out, = capture_io do
      described_class.new(format: "sarif").run(old_schema, new_schema)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::DIFFERENCES)
    sarif = JSON.parse(out)
    expect(sarif["version"]).to eq("2.1.0")
    run = sarif["runs"].first
    expect(run["properties"]["backward"]).to eq("unknown")
    expect(run["results"].first["level"]).to eq("warning")
    expect(run["results"].first["ruleId"])
      .to eq("canon/schema-compatibility/pattern-changed")
  end

  it "writes output to a file with --output" do
    output_path = File.join(@dir, "report.json")
    code, out, = capture_io do
      described_class.new(format: "json", output: output_path)
        .run(old_json, incompatible_json)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::DIFFERENCES)
    expect(out).to eq("")
    expect(File.read(output_path)).to include('"kind": "type_changed"')
  end

  it "auto-detects XSD schemas and compares them" do
    old_xsd = write_file(
      "old.xsd",
      '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
      '<xs:element name="a" type="xs:integer"/></xs:schema>',
    )
    new_xsd = write_file(
      "new.xsd",
      '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
      '<xs:element name="a" type="xs:decimal"/></xs:schema>',
    )
    code, out, = capture_io do
      described_class.new(format: "json").run(old_xsd, new_xsd)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::SUCCESS)
    data = JSON.parse(out)
    expect(data["dialect"]).to eq("xsd")
    expect(data["changes"].map { |c| c["kind"] })
      .to include("datatype_widened")
  end

  it "supports explicit --dialect and unified output" do
    old_dtd = write_file(
      "old.dtd", "<!ELEMENT a (#PCDATA)><!ELEMENT b (#PCDATA)>"
    )
    new_dtd = write_file(
      "new.dtd", "<!ELEMENT a (b)><!ELEMENT b (#PCDATA)>"
    )
    code, out, = capture_io do
      described_class.new(dialect: "dtd").run(old_dtd, new_dtd)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::DIFFERENCES)
    expect(out).to include("Compatibility:")
    expect(out).to include("element_added")
    expect(out).to include("text_removed")
  end

  it "returns ERROR for missing files and malformed schemas" do
    missing = File.join(@dir, "missing.json")
    code, _, err = capture_io do
      described_class.new({}).run(missing, old_json)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::ERROR)
    expect(err).to include("Error:")

    malformed = write_file("bad.json.schema", "{not json")
    code, _, err = capture_io do
      described_class.new({}).run(malformed, old_json)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::ERROR)
    expect(err).to include("Error:")
  end

  it "returns ERROR for unsupported output formats and dialects" do
    code, _, err = capture_io do
      described_class.new(format: "yaml").run(old_json, old_json)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::ERROR)
    expect(err).to include("format")

    code, _, err = capture_io do
      described_class.new(dialect: "parquet").run(old_json, old_json)
    end
    expect(code).to eq(Canon::Cli::ExitCodes::ERROR)
    expect(err).to include("dialect")
  end

  it "is wired as the canon schema-diff CLI command" do
    output_path = File.join(@dir, "cli-report.json")
    status = nil
    capture_io do
      Canon::Cli.start(
        ["schema-diff", old_json, compatible_json,
         "--format", "json", "--output", output_path],
      )
    rescue SystemExit => e
      status = e.status
    end
    expect(status).to eq(Canon::Cli::ExitCodes::SUCCESS)
    expect(JSON.parse(File.read(output_path))["compatible"]).to be(true)
  end
end
# rubocop:enable RSpec/InstanceVariable
