# frozen_string_literal: true

require "spec_helper"
require "canon/cli"
require "canon/commands/format_command"
require "tmpdir"
require "fileutils"
require "stringio"

RSpec.describe Canon::Commands::FormatCommand do
  let(:temp_dir) { Dir.mktmpdir }

  after { FileUtils.rm_rf(temp_dir) }

  def write(name, content)
    path = File.join(temp_dir, name)
    FileUtils.mkdir_p(File.dirname(path))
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

  describe "--check" do
    it "exits 0 and prints nothing for canonical input" do
      canonical = Canon.format("<root><a>1</a></root>", :xml)
      path = write("a.xml", canonical)
      stdout, stderr, status = invoke({ check: true }, path)
      expect(status).to eq(0)
      expect(stdout).to eq("")
      expect(stderr).to eq("")
    end

    it "exits 1 and names the file when input is not canonical" do
      path = write("a.xml", "<root><a>1</a></root>")
      stdout, stderr, status = invoke({ check: true }, path)
      expect(status).to eq(1)
      expect(stdout).to eq("Not in canonical form: #{path}\n")
      expect(stderr).to eq("")
    end

    it "silences the message with quiet: true" do
      path = write("a.xml", "<root><a>1</a></root>")
      stdout, _stderr, status = invoke({ check: true, quiet: true }, path)
      expect(status).to eq(1)
      expect(stdout).to eq("")
    end

    it "ignores a single trailing newline difference" do
      canonical = Canon.format("<root><a>1</a></root>", :xml)
      with_newline = write("a.xml", canonical)
      without_newline = write("b.xml", canonical.chomp)
      expect(invoke({ check: true }, with_newline)[2]).to eq(0)
      expect(invoke({ check: true }, without_newline)[2]).to eq(0)
    end

    it "rejects an extra trailing blank line" do
      formatted = Canon::PrettyPrinter::Json.new(indent: 2).format('{"b":2,"a":1}')
      path = write("a.json", "#{formatted}\n\n")
      expect(invoke({ check: true, mode: "pretty" }, path)[2]).to eq(1)
    end

    it "checks the canonical form by default and pretty with mode: pretty" do
      pretty = Canon::PrettyPrinter::Json.new(indent: 2).format('{"b":2,"a":1}')
      path = write("a.json", pretty)
      expect(invoke({ check: true }, path)[2]).to eq(1)
      expect(invoke({ check: true, mode: "pretty" }, path)[2]).to eq(0)
    end

    it "checks canonical JSON" do
      path = write("a.json", Canon.format('{"b":2,"a":1}', :json))
      expect(invoke({ check: true }, path)[2]).to eq(0)
    end

    it "exits 2 on a parse error" do
      path = write("a.xml", "<root><unclosed></root>")
      stdout, stderr, status = invoke({ check: true }, path)
      expect(status).to eq(2)
      expect(stdout).to eq("")
      expect(stderr).to start_with("Error: ")
    end

    it "exits 2 on a missing file" do
      _stdout, stderr, status = invoke({ check: true }, "nope.xml")
      expect(status).to eq(2)
      expect(stderr).to include("not found")
    end
  end

  describe "--in-place" do
    it "rewrites the file in canonical form and prints a message" do
      path = write("a.xml", "<root><a>1</a></root>")
      stdout, _stderr, status = invoke({ in_place: true }, path)
      expect(status).to eq(0)
      expect(stdout).to eq("Canonicalized XML written to #{path}\n")
      expect(File.read(path)).to eq(Canon.format("<root><a>1</a></root>", :xml))
      expect(invoke({ check: true }, path)[2]).to eq(0)
    end

    it "writes the pretty form with mode: pretty" do
      path = write("a.json", '{"b":2,"a":1}')
      stdout, _stderr, status = invoke({ in_place: true, mode: "pretty" }, path)
      expect(status).to eq(0)
      expect(stdout).to start_with("Pretty-printed JSON written to")
      expect(invoke({ check: true, mode: "pretty" }, path)[2]).to eq(0)
    end

    it "silences the message with quiet: true" do
      path = write("a.xml", "<root><a>1</a></root>")
      stdout, _stderr, status = invoke({ in_place: true, quiet: true }, path)
      expect(status).to eq(0)
      expect(stdout).to eq("")
    end
  end

  describe "--recursive" do
    before do
      write("tree/a.json", '{"b":2,"a":1}')
      write("tree/sub/b.xml", "<r><a>1</a></r>")
      write("tree/note.txt", "raw")
      write("tree/skip.tmp", "x")
    end

    it "checks every recognized file, reporting relative paths sorted" do
      stdout, stderr, status = invoke({ check: true, recursive: true },
                                      File.join(temp_dir, "tree"))
      expect(status).to eq(1)
      expect(stderr).to eq("")
      expect(stdout).to eq("Not in canonical form: a.json\n" \
                           "Not in canonical form: sub/b.xml\n")
    end

    it "skips unknown extensions and ignored files" do
      stdout, _stderr, status = invoke(
        { check: true, recursive: true, ignore: ["*.json", "sub"] },
        File.join(temp_dir, "tree"),
      )
      expect(status).to eq(0)
      expect(stdout).to eq("")
    end

    it "honors quiet in recursive check" do
      stdout, _stderr, status = invoke(
        { check: true, recursive: true, quiet: true },
        File.join(temp_dir, "tree"),
      )
      expect(status).to eq(1)
      expect(stdout).to eq("")
    end

    it "refuses --ignore without --recursive" do
      _stdout, stderr, status = invoke({ check: true, ignore: ["*.tmp"] },
                                       File.join(temp_dir, "tree/a.json"))
      expect(status).to eq(2)
      expect(stderr).to include("--ignore requires --recursive")
    end

    it "refuses --recursive without --check or --in-place" do
      _stdout, stderr, status = invoke({ recursive: true },
                                       File.join(temp_dir, "tree"))
      expect(status).to eq(2)
      expect(stderr).to include("--recursive requires --check or --in-place")
    end

    it "refuses a file argument" do
      _stdout, stderr, status = invoke({ check: true, recursive: true },
                                       File.join(temp_dir, "tree/a.json"))
      expect(status).to eq(2)
      expect(stderr).to include("Not a directory")
    end

    it "rewrites recognized files in place and leaves the rest alone" do
      stdout, _stderr, status = invoke(
        { in_place: true, recursive: true, ignore: ["sub"] },
        File.join(temp_dir, "tree"),
      )
      expect(status).to eq(0)
      expect(stdout).to eq("Canonicalized JSON written to a.json\n")
      expect(File.read(File.join(temp_dir, "tree/a.json")))
        .to eq("#{Canon.format('{"b":2,"a":1}', :json)}\n")
      expect(File.read(File.join(temp_dir, "tree/sub/b.xml")))
        .to eq("<r><a>1</a></r>")
      expect(File.read(File.join(temp_dir, "tree/note.txt"))).to eq("raw")
    end

    it "reports missing directories with the error status" do
      _stdout, stderr, status = invoke({ check: true, recursive: true },
                                       File.join(temp_dir, "missing"))
      expect(status).to eq(2)
      expect(stderr).to include("Directory not found")
    end

    it "forces one format over every file with format:" do
      write("forced/data.dat", '{"b":2,"a":1}')
      dir = File.join(temp_dir, "forced")
      stdout, _stderr, status = invoke(
        { check: true, recursive: true, format: "json", quiet: true }, dir
      )
      expect(status).to eq(1)
      expect(stdout).to eq("")
      stdout, _stderr, status = invoke(
        { in_place: true, recursive: true, format: "json", quiet: true }, dir
      )
      expect(status).to eq(0)
      expect(stdout).to eq("")
      expect(File.read(File.join(dir, "data.dat")))
        .to eq("#{Canon.format('{"b":2,"a":1}', :json)}\n")
    end
  end

  describe "option validation" do
    it "rejects --check with --in-place" do
      path = write("a.xml", "<r/>")
      _stdout, stderr, status = invoke({ check: true, in_place: true }, path)
      expect(status).to eq(2)
      expect(stderr).to include("--check cannot be combined with --in-place")
    end

    it "rejects --check with --output" do
      path = write("a.xml", "<r/>")
      _stdout, stderr, status = invoke(
        { check: true, output: File.join(temp_dir, "out.xml") }, path
      )
      expect(status).to eq(2)
      expect(stderr).to include("--check cannot be combined with --output")
    end

    it "rejects --in-place with --output" do
      path = write("a.xml", "<r/>")
      _stdout, stderr, status = invoke(
        { in_place: true, output: File.join(temp_dir, "out.xml") }, path
      )
      expect(status).to eq(2)
      expect(stderr).to include("--in-place cannot be combined with --output")
    end

    it "rejects --stdout with --check, --in-place or --output" do
      path = write("a.xml", "<r/>")
      _stdout, stderr, status = invoke({ stdout: true, check: true }, path)
      expect(status).to eq(2)
      expect(stderr).to include("--stdout cannot be combined")
    end

    it "rejects a directory argument without --recursive" do
      write("dir/a.xml", "<r/>")
      _stdout, stderr, status = invoke({}, File.join(temp_dir, "dir"))
      expect(status).to eq(2)
      expect(stderr).to include("use --recursive")
    end

    it "rejects an unknown format extension" do
      path = write("a.txt", "plain")
      _stdout, stderr, status = invoke({ check: true }, path)
      expect(status).to eq(2)
      expect(stderr).to include("Cannot detect format")
    end
  end

  describe "--stdout" do
    it "writes the formatted result to stdout" do
      path = write("a.xml", "<root><b>2</b><a>1</a></root>")
      stdout, stderr, status = invoke({ stdout: true }, path)
      expect(status).to eq(0)
      expect(stderr).to eq("")
      expect(stdout).to include("<root>")
      expect(stdout).to include("  <a>1</a>")
    end
  end
end
