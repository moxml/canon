# frozen_string_literal: true

require "spec_helper"
require "canon/commands/merge_command"
require "tmpdir"
require "fileutils"
require "stringio"

RSpec.describe Canon::Commands::MergeCommand do
  let(:temp_dir) { Dir.mktmpdir }

  after { FileUtils.rm_rf(temp_dir) }

  def write(name, content)
    path = File.join(temp_dir, name)
    File.write(path, content)
    path
  end

  # Runs the command capturing stdout, stderr and the exit status
  # (`exit(1)` on conflicts and `exit(2)` on errors raise SystemExit).
  def invoke(options)
    stdout = StringIO.new
    stderr = StringIO.new
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = stdout
    $stderr = stderr
    status = 0
    begin
      described_class.new(options).run
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = old_stdout
      $stderr = old_stderr
    end
    [stdout.string, stderr.string, status]
  end

  def base_files(base, ours, theirs, ext = ".json")
    {
      base: write("base#{ext}", base),
      ours: write("ours#{ext}", ours),
      theirs: write("theirs#{ext}", theirs),
    }
  end

  describe "clean merge" do
    it "prints the canonical merged document and exits 0" do
      files = base_files('{"a":1,"b":2}', '{"a":9,"b":2}', '{"a":1,"b":8}')
      stdout, stderr, status = invoke(files)
      expect(status).to eq(0)
      expect(stdout).to eq("{\"a\":9,\"b\":8}\n")
      expect(stderr).to eq("")
    end

    it "writes the merged document to --output" do
      files = base_files('{"a":1,"b":2}', '{"a":9,"b":2}', '{"a":1,"b":8}')
      output = File.join(temp_dir, "merged.json")
      stdout, _stderr, status = invoke(files.merge(output: output))
      expect(status).to eq(0)
      expect(stdout).to eq("")
      expect(File.read(output)).to eq('{"a":9,"b":8}')
    end

    it "detects YAML from the file extension" do
      files = base_files("a: 1\nb: 2\n", "a: 9\nb: 2\n", "a: 1\nb: 8\n", ".yml")
      stdout, _stderr, status = invoke(files)
      expect(status).to eq(0)
      expect(stdout).to eq("---\na: 9\nb: 8\n")
    end

    it "honors --format for extensionless inputs" do
      files = base_files("a: 1\nb: 2\n", "a: 9\nb: 2\n", "a: 1\nb: 8\n", ".txt")
      stdout, _stderr, status = invoke(files.merge(format: "yaml"))
      expect(status).to eq(0)
      expect(stdout).to eq("---\na: 9\nb: 8\n")
    end

    it "uses --path as a format detection hint (git %P)" do
      files = base_files("a: 1\nb: 2\n", "a: 9\nb: 2\n", "a: 1\nb: 8\n", ".txt")
      stdout, _stderr, status = invoke(files.merge(path: "config.yaml"))
      expect(status).to eq(0)
      expect(stdout).to eq("---\na: 9\nb: 8\n")
    end

    it "merges XML files and exits 0" do
      files = base_files("<doc><a>1</a><b>2</b></doc>",
                         "<doc><a>10</a><b>2</b></doc>",
                         "<doc><a>1</a><b>20</b></doc>", ".xml")
      stdout, stderr, status = invoke(files)
      expect(status).to eq(0)
      expect(stderr).to eq("")
      expect(stdout).to eq("<doc><a>10</a><b>20</b></doc>\n")
    end

    it "merges HTML files with conflicts, markers and exit 1" do
      files = base_files('<p id="a">one</p>',
                         '<p id="a">ours</p>',
                         '<p id="a">theirs</p>', ".html")
      stdout, stderr, status = invoke(files.merge(conflict_style: "markers"))
      expect(status).to eq(1)
      expect(stderr).to eq("Conflict at html/body/p/text()[1] (value)\n")
      expect(stdout).to include("<<<<<<< ours \"html/body/p/text()[1]\" (value)\n")
      expect(stdout).to include("<html><head></head><body><p id=\"a\">ours</p></body></html>")
    end

    it "honors --format xml for extensionless XML inputs" do
      files = base_files("<doc><a>1</a></doc>", "<doc><a>2</a></doc>",
                         "<doc><a>1</a></doc>", ".txt")
      stdout, _stderr, status = invoke(files.merge(format: "xml"))
      expect(status).to eq(0)
      expect(stdout).to eq("<doc><a>2</a></doc>\n")
    end

    it "emits the JSON report with --conflict-style json" do
      files = base_files('{"a":1,"b":2}', '{"a":9,"b":2}', '{"a":1,"b":8}')
      stdout, stderr, status = invoke(files.merge(conflict_style: "json"))
      expect(status).to eq(0)
      expect(stderr).to eq("")
      parsed = Canon::JsonParsing.parse(stdout)
      expect(parsed["merged"]).to eq('{"a":9,"b":8}')
      expect(parsed["clean"]).to be(true)
      expect(parsed["conflicts"]).to eq([])
    end
  end

  describe "conflicted merge" do
    it "exits 1, prints the best-effort document and reports conflicts on stderr" do
      files = base_files('{"a":1,"b":2}', '{"a":9,"b":2}', '{"a":7,"b":8}')
      stdout, stderr, status = invoke(files)
      expect(status).to eq(1)
      expect(stdout).to eq("{\"a\":9,\"b\":8}\n")
      expect(stderr).to eq("Conflict at /a (value)\n")
    end

    it "writes conflict markers to --output and exits 1" do
      files = base_files('{"a":1,"b":2}', '{"a":9,"b":2}', '{"a":7,"b":8}')
      output = File.join(temp_dir, "merged.json")
      stdout, stderr, status = invoke(
        files.merge(output: output, conflict_style: "markers"),
      )
      expect(status).to eq(1)
      expect(stdout).to eq("")
      expect(stderr).to eq("Conflict at /a (value)\n")
      expect(File.read(output)).to eq(<<~MARKERS)
        {"a":9,"b":8}
        <<<<<<< ours "/a" (value)
        9
        ||||||| base
        1
        =======
        7
        >>>>>>> theirs
      MARKERS
    end

    it "honors --marker-size" do
      files = base_files('{"a":1}', '{"a":2}', '{"a":3}')
      stdout, _stderr, status = invoke(
        files.merge(conflict_style: "markers", marker_size: 5),
      )
      expect(status).to eq(1)
      expect(stdout).to include("<<<<< ours \"/a\" (value)\n")
      expect(stdout).to include(">>>>> theirs\n")
    end

    it "emits a JSON report for tooling" do
      files = base_files('{"a":1}', '{"a":2}', '{"a":3}')
      stdout, stderr, status = invoke(files.merge(conflict_style: "json"))
      expect(status).to eq(1)
      expect(stderr).to eq("")
      parsed = Canon::JsonParsing.parse(stdout)
      expect(parsed).to eq(
        "merged" => '{"a":2}',
        "clean" => false,
        "conflicts" => [{
          "path" => "/a", "base" => 1, "ours" => 2, "theirs" => 3,
          "reason" => "value"
        }],
      )
    end
  end

  describe "errors" do
    it "aborts on a missing required option" do
      files = base_files('{"a":1}', '{"a":2}', '{"a":3}')
      stdout, stderr, status = invoke(base: files[:base], ours: files[:ours])
      expect(status).to eq(2)
      expect(stdout).to eq("")
      expect(stderr).to include("Missing required option --theirs")
    end

    it "aborts on an unsupported merge format" do
      files = base_files('{"a":1}', '{"a":2}', '{"a":3}')
      _stdout, stderr, status = invoke(files.merge(format: "string"))
      expect(status).to eq(2)
      expect(stderr).to include("Unsupported merge format: string")
    end

    it "aborts when the format cannot be detected" do
      files = base_files("a", "b", "c", ".txt")
      _stdout, stderr, status = invoke(files)
      expect(status).to eq(2)
      expect(stderr).to include("Cannot detect format")
    end

    it "aborts on a missing input file" do
      files = base_files('{"a":1}', '{"a":2}', '{"a":3}')
      options = files.merge(theirs: File.join(temp_dir, "missing.json"))
      _stdout, stderr, status = invoke(options)
      expect(status).to eq(2)
      expect(stderr).to include("No such file or directory")
    end

    it "aborts on malformed input" do
      files = base_files("{", "{}", "{}")
      _stdout, stderr, status = invoke(files)
      expect(status).to eq(2)
      expect(stderr).to include("Error:")
    end

    it "aborts on an invalid marker size" do
      files = base_files('{"a":1}', '{"a":2}', '{"a":3}')
      _stdout, stderr, status = invoke(
        files.merge(conflict_style: "markers", marker_size: 0),
      )
      expect(status).to eq(2)
      expect(stderr).to include("Invalid marker size")
    end
  end
end
