# frozen_string_literal: true

require "spec_helper"
require "support/json_schema_checker"
require "canon/cli"
require "canon/commands/diff_command"
require "tmpdir"
require "fileutils"
require "stringio"

RSpec.describe Canon::Commands::DiffCommand do
  let(:temp_dir) { Dir.mktmpdir }
  let(:schema) do
    Canon::JsonParsing.parse(
      File.read(File.join(__dir__, "../../../docs/schemas/diff-v1.schema.json")),
    )
  end

  after { FileUtils.rm_rf(temp_dir) }

  def write(name, content)
    path = File.join(temp_dir, name)
    File.write(path, content)
    path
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

  describe "--output-format json" do
    it "emits the diff-v1 report envelope for XML documents and validates against the schema" do
      file1 = write("a.xml", "<root><a>1</a></root>")
      file2 = write("b.xml", "<root><a>2</a></root>")
      stdout, stderr, status = invoke({ output_format: "json" }, file1, file2)
      expect(status).to eq(1)
      expect(stderr).to eq("")

      report = Canon::JsonParsing.parse(stdout)
      expect(JsonSchemaChecker.errors(report, schema)).to eq([])
      expect(report["schema"]).to eq(Canon::Cli::DiffJson::SCHEMA_URL)
      expect(report["schema_version"]).to eq(1)
      expect(report["tool"]).to eq(
        "name" => "canon", "version" => Canon::VERSION,
      )
      expect(report["mode"]).to eq("single")
      expect(report["left"]).to eq("path" => file1, "format" => "xml")
      expect(report["right"]).to eq("path" => file2, "format" => "xml")
      expect(report["algorithm"]).to eq("dom")
      expect(report["equivalent"]).to be(false)
      expect(report["summary"]).to include("Not equivalent")
      expect(report["difference_count"]).to eq(1)
    end

    it "reports each XML difference with dimension, path and values" do
      file1 = write("a.xml", "<root><a>1</a></root>")
      file2 = write("b.xml", "<root><a>2</a></root>")
      stdout, _stderr, _status = invoke({ output_format: "json" }, file1, file2)
      diff = Canon::JsonParsing.parse(stdout)["differences"].first
      expect(diff["dimension"]).to eq("text_content")
      expect(diff["severity"]).to eq("normative")
      expect(diff["path"]).to include("/root")
      expect(diff["message"]).to include("Text")
      expect(diff["before"]).to eq("1")
      expect(diff["after"]).to eq("2")
    end

    it "reports equivalent documents with an empty difference list" do
      file1 = write("a.xml", "<root><a>1</a></root>")
      file2 = write("b.xml", "<root><a>1</a></root>")
      stdout, _stderr, status = invoke({ output_format: "json" }, file1, file2)
      expect(status).to eq(0)
      report = Canon::JsonParsing.parse(stdout)
      expect(JsonSchemaChecker.errors(report, schema)).to eq([])
      expect(report["equivalent"]).to be(true)
      expect(report["difference_count"]).to eq(0)
      expect(report["differences"]).to eq([])
      expect(report["summary"]).to eq("Equivalent")
    end

    it "reports JSON differences with the value dimension and typed values" do
      file1 = write("a.json", '{"a":1,"b":2}')
      file2 = write("b.json", '{"a":9,"b":2}')
      stdout, _stderr, status = invoke({ output_format: "json" }, file1, file2)
      expect(status).to eq(1)
      report = Canon::JsonParsing.parse(stdout)
      expect(JsonSchemaChecker.errors(report, schema)).to eq([])
      diff = report["differences"].first
      expect(diff["dimension"]).to eq("value")
      expect(diff["severity"]).to eq("normative")
      expect(diff["path"]).to eq("a")
      expect(diff["before"]).to eq(1)
      expect(diff["after"]).to eq(9)
    end

    it "reports YAML differences" do
      file1 = write("a.yaml", "a: 1\nb: 2\n")
      file2 = write("b.yaml", "a: 1\nb: 3\n")
      stdout, _stderr, status = invoke({ output_format: "json" }, file1, file2)
      expect(status).to eq(1)
      report = Canon::JsonParsing.parse(stdout)
      expect(JsonSchemaChecker.errors(report, schema)).to eq([])
      expect(report["right"]["format"]).to eq("yaml")
      expect(report["differences"].first["path"]).to eq("b")
    end

    it "compares JSON against YAML with format1/format2" do
      file1 = write("a.json", '{"a":1,"b":2}')
      file2 = write("b.yaml", "a: 1\nb: 2\n")
      stdout, _stderr, status = invoke(
        { format1: "json", format2: "yaml", output_format: "json" }, file1, file2
      )
      expect(status).to eq(0)
      report = Canon::JsonParsing.parse(stdout)
      expect(report["equivalent"]).to be(true)
      expect(report["left"]["format"]).to eq("json")
      expect(report["right"]["format"]).to eq("yaml")
    end
  end

  describe "--output-format sarif" do
    let(:sarif_schema_url) { Canon::Cli::SarifReport::SCHEMA_URL }

    it "emits a SARIF 2.1.0 log with the driver and its rule descriptors" do
      file1 = write("a.xml", "<root><a>1</a></root>")
      file2 = write("b.xml", "<root><a>2</a></root>")
      stdout, _stderr, status = invoke({ output_format: "sarif" }, file1, file2)
      expect(status).to eq(1)

      log = Canon::JsonParsing.parse(stdout)
      expect(log["$schema"]).to eq(sarif_schema_url)
      expect(log["version"]).to eq("2.1.0")
      expect(log["runs"].size).to eq(1)

      driver = log["runs"].first["tool"]["driver"]
      expect(driver["name"]).to eq("canon")
      expect(driver["version"]).to eq(Canon::VERSION)
      expect(driver["informationUri"]).to eq("https://github.com/moxml/canon")
      expect(driver["rules"].map { |rule| rule["id"] })
        .to eq(["canon/text-content"])
      rule = driver["rules"].first
      expect(rule["name"]).to eq("TextContent")
      expect(rule["shortDescription"]["text"]).to eq("Documents differ in text content")
      expect(rule["defaultConfiguration"]["level"]).to eq("error")
    end

    it "emits one SARIF result per difference with its location" do
      file1 = write("a.xml", "<root><a>1</a></root>")
      file2 = write("b.xml", "<root><a>2</a></root>")
      stdout, _stderr, _status = invoke({ output_format: "sarif" }, file1, file2)

      results = Canon::JsonParsing.parse(stdout)["runs"].first["results"]
      expect(results.size).to eq(1)
      result = results.first
      expect(result["ruleId"]).to eq("canon/text-content")
      expect(result["level"]).to eq("error")
      expect(result["message"]["text"]).to include("Text")
      location = result["locations"].first
      expect(location["physicalLocation"]["artifactLocation"]["uri"]).to eq(file2)
      expect(location["logicalLocations"].first["fullyQualifiedName"]).to include("/root")
      expect(result["properties"]["dimension"]).to eq("text_content")
      expect(result["properties"]["severity"]).to eq("normative")
      expect(result["properties"]["before"]).to eq("1")
      expect(result["properties"]["after"]).to eq("2")
    end

    it "emits no results for equivalent documents" do
      file1 = write("a.xml", "<root><a>1</a></root>")
      file2 = write("b.xml", "<root><a>1</a></root>")
      stdout, _stderr, status = invoke({ output_format: "sarif" }, file1, file2)
      expect(status).to eq(0)
      log = Canon::JsonParsing.parse(stdout)
      expect(log["version"]).to eq("2.1.0")
      expect(log["runs"].first["results"]).to eq([])
      expect(log["runs"].first["tool"]["driver"]["rules"]).to eq([])
    end

    it "maps JSON value differences to the canon/value rule" do
      file1 = write("a.json", '{"a":1}')
      file2 = write("b.json", '{"a":2}')
      stdout, _stderr, status = invoke({ output_format: "sarif" }, file1, file2)
      expect(status).to eq(1)
      log = Canon::JsonParsing.parse(stdout)
      result = log["runs"].first["results"].first
      expect(result["ruleId"]).to eq("canon/value")
      expect(log["runs"].first["tool"]["driver"]["rules"].first["id"])
        .to eq("canon/value")
      expect(result["properties"]["before"]).to eq(1)
      expect(result["properties"]["after"]).to eq(2)
    end

    it "percent-encodes paths with spaces in artifact locations" do
      file1 = write("a file.xml", "<root><a>1</a></root>")
      file2 = write("b file.xml", "<root><a>2</a></root>")
      stdout, _stderr, _status = invoke({ output_format: "sarif" }, file1, file2)
      log = Canon::JsonParsing.parse(stdout)
      uri = log["runs"].first["results"].first["locations"]
        .first["physicalLocation"]["artifactLocation"]["uri"]
      expect(uri).to eq(file2.gsub(" ", "%20"))
    end

    it "maps diff severities to SARIF levels" do
      expect(Canon::Cli::SarifReport.level_for("normative")).to eq("error")
      expect(Canon::Cli::SarifReport.level_for("informative")).to eq("warning")
      expect(Canon::Cli::SarifReport.level_for("formatting")).to eq("note")
    end
  end

  describe "--output-format unified" do
    it "emits a unified diff of the pretty-printed XML documents" do
      file1 = write("a.xml", "<root><a>1</a></root>")
      file2 = write("b.xml", "<root><a>2</a></root>")
      stdout, _stderr, status = invoke({ output_format: "unified" }, file1, file2)
      expect(status).to eq(1)
      expect(stdout).to start_with("--- #{file1}\n+++ #{file2}\n@@ ")
      expect(stdout).to include("-  <a>1</a>\n")
      expect(stdout).to include("+  <a>2</a>\n")
      expect(stdout).to include(" <root>\n")
    end

    it "emits nothing for equivalent documents" do
      file1 = write("a.xml", "<root><a>1</a></root>")
      file2 = write("b.xml", "<root>  <a>1</a> </root>")
      stdout, _stderr, status = invoke({ output_format: "unified" }, file1, file2)
      expect(status).to eq(0)
      expect(stdout).to eq("")
    end

    it "emits a unified diff for JSON documents" do
      file1 = write("a.json", '{"a":1,"b":2}')
      file2 = write("b.json", '{"a":1,"b":3}')
      stdout, _stderr, status = invoke({ output_format: "unified" }, file1, file2)
      expect(status).to eq(1)
      expect(stdout).to start_with("--- #{file1}\n+++ #{file2}\n@@ ")
      expect(stdout).to include('-  "b": 2')
      expect(stdout).to include('+  "b": 3')
    end
  end

  describe "--exit-code / --no-exit-code" do
    it "exits 1 on differences by default and with exit_code: true" do
      file1 = write("a.json", '{"a":1}')
      file2 = write("b.json", '{"a":2}')
      expect(invoke({}, file1, file2)[2]).to eq(1)
      expect(invoke({ exit_code: true }, file1, file2)[2]).to eq(1)
    end

    it "exits 0 on differences with exit_code: false" do
      file1 = write("a.json", '{"a":1}')
      file2 = write("b.json", '{"a":2}')
      stdout, _stderr, status = invoke({ exit_code: false }, file1, file2)
      expect(status).to eq(0)
      expect(stdout).to include("Visual Diff:")
    end

    it "still exits 0 for equivalent documents with exit_code: false" do
      file1 = write("a.json", '{"a":1}')
      file2 = write("b.json", '{"a":1}')
      expect(invoke({ exit_code: false }, file1, file2)[2]).to eq(0)
    end
  end

  describe "errors" do
    it "exits 2 for an unknown output format" do
      file1 = write("a.xml", "<r/>")
      file2 = write("b.xml", "<r/>")
      _stdout, stderr, status = invoke({ output_format: "bogus" }, file1, file2)
      expect(status).to eq(2)
      expect(stderr).to include("Unknown output format")
    end

    it "exits 2 for a missing file" do
      file2 = write("b.xml", "<r/>")
      _stdout, stderr, status = invoke({}, File.join(temp_dir, "missing.xml"), file2)
      expect(status).to eq(2)
      expect(stderr).to start_with("Error: ")
    end

    it "exits 2 for an undetectable format" do
      file1 = write("a.txt", "a")
      file2 = write("b.txt", "b")
      _stdout, stderr, status = invoke({}, file1, file2)
      expect(status).to eq(2)
      expect(stderr).to include("Cannot detect format")
    end

    it "exits 2 for malformed JSON" do
      file1 = write("a.json", "{")
      file2 = write("b.json", "{}")
      _stdout, stderr, status = invoke({}, file1, file2)
      expect(status).to eq(2)
      expect(stderr).to include("Error parsing JSON")
    end
  end
end
