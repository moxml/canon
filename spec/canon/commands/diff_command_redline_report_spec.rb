# frozen_string_literal: true

require "spec_helper"
require "canon/commands/diff_command"
require "canon/cli"
require "tmpdir"
require "fileutils"

RSpec.describe Canon::Commands::DiffCommand do
  let(:temp_dir) { Dir.mktmpdir }
  let(:file1_path) { File.join(temp_dir, "before.xml") }
  let(:file2_path) { File.join(temp_dir, "after.xml") }
  let(:output_path) { File.join(temp_dir, "report.html") }

  after do
    FileUtils.rm_rf(temp_dir)
  end

  def write_xml_pair(before, after)
    File.write(file1_path, before)
    File.write(file2_path, after)
  end

  def run_command(options)
    described_class.new(options).run(file1_path, file2_path)
  end

  context "when files differ" do
    before do
      write_xml_pair(
        "<root><item>Hello world</item></root>",
        "<root><item>Hello brave world</item></root>",
      )
    end

    it "writes a self-contained HTML report and exits 1" do
      expect do
        run_command(report: "redline", output: output_path, color: false)
      end.to raise_error(SystemExit) do |error|
        expect(error.status).to eq(1)
      end

      html = File.read(output_path)
      expect(html).to start_with("<!DOCTYPE html>\n")
      expect(html).to include("<style>")
      expect(html).to include("<ins>brave </ins>")
      expect(html).to include("<table class=\"unified\">")
      expect(html).not_to include("\e[")
      expect(html.downcase).not_to include("<script")
    end

    it "accepts the html report alias and the side-by-side view" do
      expect do
        run_command(
          report: "html", side_by_side: true, output: output_path,
          color: false
        )
      end.to raise_error(SystemExit)

      html = File.read(output_path)
      expect(html).to include("data-view=\"side_by_side\"")
      expect(html).to include("<table class=\"side-by-side\">")
      expect(html).to include("<th scope=\"col\" class=\"col-old\">Before</th>")
      expect(html).not_to include("<table class=\"unified\">")
    end

    it "prints the report to stdout when no output file is given" do
      expect do
        run_command(report: "redline", color: false)
      end.to output(/<!DOCTYPE html>/).to_stdout.and raise_error(SystemExit) do |error|
        expect(error.status).to eq(1)
      end
    end
  end

  context "when files are equivalent" do
    before do
      write_xml_pair("<root><a>1</a></root>", "<root><a>1</a></root>")
    end

    it "writes an equivalent report and exits 0" do
      expect do
        run_command(report: "redline", output: output_path, color: false)
      end.to raise_error(SystemExit) do |error|
        expect(error.status).to eq(0)
      end

      html = File.read(output_path)
      expect(html).to include("data-equivalent=\"true\"")
      expect(html).to include("No structured changes to display.")
    end
  end

  context "with JSON input" do
    let(:json_files) do
      json1 = File.join(temp_dir, "before.json")
      json2 = File.join(temp_dir, "after.json")
      File.write(json1, '{"a":{"b":"hello world"}}')
      File.write(json2, '{"a":{"b":"hello brave world"}}')
      [json1, json2]
    end

    it "emits JSON pointer paths and keys" do
      expect do
        described_class.new(report: "redline", output: output_path,
                            color: false).run(*json_files)
      end.to raise_error(SystemExit)

      html = File.read(output_path)
      expect(html).to include("data-format=\"json\"")
      expect(html).to include("data-path=\"/a/b\"")
      expect(html).to include("data-key=\"b\"")
    end
  end

  context "with show_diffs filtering" do
    before do
      write_xml_pair(
        "<root><!-- A --><x>v</x></root>",
        "<root><!-- B --><x>v</x></root>",
      )
    end

    it "passes show_diffs to the report" do
      expect do
        run_command(
          report: "redline", output: output_path, comments: "ignore",
          show_diffs: "normative", color: false
        )
      end.to raise_error(SystemExit)

      html = File.read(output_path)
      expect(html).to include("Showing: <strong>normative</strong>")
      expect(html).to include("No structured changes to display.")
    end
  end

  context "with --output but no --report" do
    before do
      write_xml_pair("<root><a>1</a></root>", "<root><a>2</a></root>")
    end

    it "aborts with an actionable error" do
      expect do
        run_command(output: output_path, color: false)
      end.to output(/--output requires --report/).to_stderr.and raise_error(SystemExit) do |error|
        expect(error.status).to eq(1)
      end
    end
  end

  context "with --side-by-side but no --report" do
    before do
      write_xml_pair("<root><a>1</a></root>", "<root><a>2</a></root>")
    end

    it "aborts with an actionable error" do
      expect do
        run_command(side_by_side: true, color: false)
      end.to output(/--side-by-side requires --report/).to_stderr.and raise_error(SystemExit) do |error|
        expect(error.status).to eq(1)
      end
    end
  end

  context "with an unknown report format" do
    before do
      write_xml_pair("<root><a>1</a></root>", "<root><a>2</a></root>")
    end

    it "aborts" do
      expect do
        run_command(report: "bogus", color: false)
      end.to output(/Unknown report format/).to_stderr.and raise_error(SystemExit)
    end
  end

  describe "canon diff CLI wiring" do
    it "wires --report, --side-by-side, and --output" do
      write_xml_pair(
        "<root><item>Hello world</item></root>",
        "<root><item>Hello brave world</item></root>",
      )

      expect do
        Canon::Cli.start([
                           "diff", file1_path, file2_path,
                           "--report", "redline",
                           "--side-by-side",
                           "--output", output_path
                         ])
      end.to raise_error(SystemExit) do |error|
        expect(error.status).to eq(1)
      end

      html = File.read(output_path)
      expect(html).to include("data-view=\"side_by_side\"")
      expect(html).to include("<ins>brave </ins>")
    end

    it "prints the report to stdout through the CLI" do
      write_xml_pair("<root><a>1</a></root>", "<root><a>2</a></root>")

      expect do
        Canon::Cli.start(["diff", file1_path, file2_path, "--report", "html"])
      end.to output(%r{<del>1</del><ins>2</ins>}).to_stdout
        .and raise_error(SystemExit)
    end
  end
end
