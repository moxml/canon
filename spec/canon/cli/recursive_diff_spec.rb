# frozen_string_literal: true

require "spec_helper"
require "support/json_schema_checker"
require "canon/cli"
require "canon/commands/diff_command"
require "tmpdir"
require "fileutils"
require "stringio"

RSpec.describe Canon::Cli::RecursiveDiff do
  let(:temp_dir) { Dir.mktmpdir }
  let(:left) { File.join(temp_dir, "left") }
  let(:right) { File.join(temp_dir, "right") }
  let(:schema) do
    Canon::JsonParsing.parse(
      File.read(File.join(__dir__, "../../../docs/schemas/diff-v1.schema.json")),
    )
  end

  after { FileUtils.rm_rf(temp_dir) }

  def write(root, name, content)
    path = File.join(root, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def invoke(options, dir1 = left, dir2 = right)
    stdout = StringIO.new
    stderr = StringIO.new
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = stdout
    $stderr = stderr
    status = 0
    begin
      described_class.new(options).run(dir1, dir2)
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = old_stdout
      $stderr = old_stderr
    end
    [stdout.string, stderr.string, status]
  end

  def build_trees
    write(left, "a.xml", "<r><a>1</a></r>")
    write(right, "a.xml", "<r><a>1</a></r>")
    write(left, "sub/b.json", '{"a":1}')
    write(right, "sub/b.json", '{"a":2}')
  end

  describe "text output" do
    it "reports equivalent, different and missing files with tree digests" do
      build_trees
      write(left, "only1.txt", "old")
      write(right, "only2.txt", "new")
      stdout, stderr, status = invoke({})

      expect(status).to eq(1)
      expect(stderr).not_to include("Error")
      expect(stdout).to include("equivalent    a.xml\n")
      expect(stdout).to include("different     sub/b.json\n")
      expect(stdout).to include("only-in-left  only1.txt\n")
      expect(stdout).to include("only-in-right only2.txt\n")
      expect(stdout).to include(
        "files: 2 compared (1 equivalent, 1 different), 1 only in left, " \
        "1 only in right\n",
      )
      expect(stdout).to include(
        "tree digest left  (#{left}): #{Canon.digest_tree(left)}\n",
      )
      expect(stdout).to include(
        "tree digest right (#{right}): #{Canon.digest_tree(right)}",
      )
    end

    it "exits 0 when the trees are equivalent" do
      write(left, "a.xml", "<r><a>1</a></r>")
      write(right, "a.xml", "<r>\n  <a>1</a>\n</r>")
      stdout, _stderr, status = invoke({})
      expect(status).to eq(0)
      expect(stdout).to include("equivalent    a.xml\n")
      expect(stdout).to include("files: 1 compared (1 equivalent, 0 different)")
    end

    it "compares unknown extensions as raw bytes" do
      write(left, "notes.txt", "same")
      write(right, "notes.txt", "same")
      expect(invoke({})[2]).to eq(0)

      write(right, "notes.txt", "changed")
      stdout, _stderr, status = invoke({})
      expect(status).to eq(1)
      expect(stdout).to include("different     notes.txt\n")
    end

    it "sorts paths in byte order with / separators" do
      write(left, "z.xml", "<r/>")
      write(right, "z.xml", "<r/>")
      write(left, "sub/a.xml", "<r/>")
      write(right, "sub/a.xml", "<r/>")
      write(left, "b.xml", "<r/>")
      write(right, "b.xml", "<r/>")
      stdout, _stderr, _status = invoke({})
      paths = stdout.lines.grep(/^(equivalent|different)/)
        .map { |line| line.split.last }
      expect(paths).to eq(["b.xml", "sub/a.xml", "z.xml"])
    end

    it "excludes --ignore patterns from both trees" do
      build_trees
      write(left, "skip.tmp", "x")
      write(right, "skip.tmp", "y")
      stdout, _stderr, status = invoke({ ignore: ["*.tmp"] })
      expect(status).to eq(1)
      expect(stdout).not_to include("skip.tmp")
      expect(stdout).to include("tree digest left  (#{left}): " \
                                "#{Canon.digest_tree(left, ignore: ['*.tmp'])}")
    end
  end

  describe "json output" do
    it "emits the recursive diff-v1 report envelope validated against the schema" do
      build_trees
      write(right, "only2.txt", "new")
      stdout, stderr, status = invoke({ output_format: "json" })
      expect(status).to eq(1)
      expect(stderr).not_to include("Error")

      report = Canon::JsonParsing.parse(stdout)
      expect(JsonSchemaChecker.errors(report, schema)).to eq([])
      expect(report["mode"]).to eq("recursive")
      expect(report["equivalent"]).to be(false)
      expect(report["left"]).to eq(
        "path" => left,
        "tree_digest" => Canon.digest_tree(left),
        "digest_algorithm" => "sha256",
        "file_count" => 2,
      )
      expect(report["summary"]).to eq(
        "compared" => 2, "equivalent" => 1, "different" => 1,
        "only_in_left" => 0, "only_in_right" => 1
      )
    end

    it "reports one file entry per relative path with its status and differences" do
      build_trees
      write(right, "only2.txt", "new")
      stdout, _stderr, _status = invoke({ output_format: "json" })
      report = Canon::JsonParsing.parse(stdout)
      files = report["files"].to_h { |file| [file["path"], file] }
      expect(files.keys).to eq(["a.xml", "only2.txt", "sub/b.json"])
      expect(files["a.xml"]["status"]).to eq("equivalent")
      expect(files["a.xml"]["equivalent"]).to be(true)
      expect(files["only2.txt"]["status"]).to eq("only_in_right")
      expect(files["only2.txt"]["format"]).to eq("raw")
      expect(files["only2.txt"]["differences"]).to eq([])
      different = files["sub/b.json"]
      expect(different["status"]).to eq("different")
      expect(different["equivalent"]).to be(false)
      expect(different["summary"]).to include("Not equivalent")
      diff = different["differences"].first
      expect(diff["dimension"]).to eq("value")
      expect(diff["before"]).to eq(1)
      expect(diff["after"]).to eq(2)
    end

    it "reports equivalent trees with equivalent true" do
      write(left, "a.xml", "<r/>")
      write(right, "a.xml", "<r/>")
      stdout, _stderr, status = invoke({ output_format: "json" })
      expect(status).to eq(0)
      report = Canon::JsonParsing.parse(stdout)
      expect(JsonSchemaChecker.errors(report, schema)).to eq([])
      expect(report["equivalent"]).to be(true)
      expect(report["summary"]["different"]).to eq(0)
    end
  end

  describe "unified output" do
    it "emits per-file unified diffs, including added and removed files" do
      build_trees
      write(left, "only1.txt", "old\n")
      write(right, "only2.txt", "new\n")
      stdout, _stderr, status = invoke({ output_format: "unified" })
      expect(status).to eq(1)
      expect(stdout).to include("--- #{File.join(left, 'sub/b.json')}\n" \
                                "+++ #{File.join(right, 'sub/b.json')}\n@@ ")
      expect(stdout).to include('-  "a": 1')
      expect(stdout).to include('+  "a": 2')
      expect(stdout).to include("--- #{File.join(left, 'only1.txt')}\n" \
                                "+++ /dev/null\n")
      expect(stdout).to include("-old\n")
      expect(stdout).to include("--- /dev/null\n" \
                                "+++ #{File.join(right, 'only2.txt')}\n")
      expect(stdout).to include("+new\n")
      expect(stdout).not_to include("a.xml")
    end

    it "emits nothing for equivalent trees" do
      write(left, "a.xml", "<r/>")
      write(right, "a.xml", "<r/>")
      stdout, _stderr, status = invoke({ output_format: "unified" })
      expect(status).to eq(0)
      expect(stdout).to eq("")
    end
  end

  describe "sarif output" do
    it "emits one result per difference and per missing file" do
      build_trees
      write(left, "only1.txt", "old")
      write(right, "only2.txt", "new")
      write(left, "raw.bin", "left")
      write(right, "raw.bin", "right")
      stdout, _stderr, status = invoke({ output_format: "sarif" })
      expect(status).to eq(1)

      log = Canon::JsonParsing.parse(stdout)
      expect(log["version"]).to eq("2.1.0")
      run = log["runs"].first
      expect(run["properties"]["equivalent"]).to be(false)
      expect(run["properties"]["summary"]["different"]).to eq(2)
      expect(run["tool"]["driver"]["rules"].map { |rule| rule["id"] })
        .to contain_exactly(
          "canon/value", "canon/file-only-in-left",
          "canon/file-only-in-right", "canon/raw-difference"
        )
      results = run["results"]
      expect(results.size).to eq(4)
      value = results.find { |result| result["ruleId"] == "canon/value" }
      expect(value["locations"].first["physicalLocation"]["artifactLocation"]["uri"])
        .to eq(File.join(right, "sub/b.json"))
      expect(value["properties"]["before"]).to eq(1)
      only_right = results.find do |result|
        result["ruleId"] == "canon/file-only-in-right"
      end
      right_loc = only_right["locations"].first["physicalLocation"]
      expect(right_loc["artifactLocation"]["uri"])
        .to eq(File.join(right, "only2.txt"))
      only_left = results.find do |result|
        result["ruleId"] == "canon/file-only-in-left"
      end
      expect(only_left["message"]["text"]).to include("only1.txt")
      raw = results.find { |result| result["ruleId"] == "canon/raw-difference" }
      expect(raw["message"]["text"]).to include("raw.bin")
    end

    it "emits no results for equivalent trees" do
      write(left, "a.xml", "<r/>")
      write(right, "a.xml", "<r/>")
      stdout, _stderr, status = invoke({ output_format: "sarif" })
      expect(status).to eq(0)
      log = Canon::JsonParsing.parse(stdout)
      expect(log["runs"].first["results"]).to eq([])
    end
  end

  describe "exit codes and errors" do
    it "exits 0 on differences with exit_code: false" do
      build_trees
      expect(invoke({ exit_code: false })[2]).to eq(0)
    end

    it "exits 2 when a directory is missing" do
      write(left, "a.xml", "<r/>")
      _stdout, stderr, status = invoke({}, left, File.join(temp_dir, "nope"))
      expect(status).to eq(2)
      expect(stderr).to include("Directory not found")
    end

    it "exits 2 when an argument is not a directory" do
      file = write(left, "a.xml", "<r/>")
      _stdout, stderr, status = invoke({}, file, right)
      expect(status).to eq(2)
      expect(stderr).to include("Not a directory")
    end

    it "exits 2 for a parse error, naming the file" do
      write(left, "broken.json", "{")
      write(right, "broken.json", "{}")
      _stdout, stderr, status = invoke({})
      expect(status).to eq(2)
      expect(stderr).to include("broken.json")
    end

    it "exits 2 for --format1/--format2" do
      build_trees
      _stdout, stderr, status = invoke({ format1: "json" })
      expect(status).to eq(2)
      expect(stderr).to include("--format1/--format2 cannot be used")
    end

    it "exits 2 for an unknown output format" do
      build_trees
      _stdout, stderr, status = invoke({ output_format: "bogus" })
      expect(status).to eq(2)
      expect(stderr).to include("Unknown output format")
    end

    it "forces one format over every file with format:" do
      write(left, "data.dat", '{"a":1}')
      write(right, "data.dat", '{"a":2}')
      stdout, _stderr, status = invoke({ format: "json" })
      expect(status).to eq(1)
      expect(stdout).to include("different     data.dat\n")
    end
  end
end
