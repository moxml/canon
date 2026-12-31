# frozen_string_literal: true

require "spec_helper"
require "canon/cli"
require "tempfile"
require "tmpdir"

RSpec.describe Canon::Cli do
  describe "format command" do
    it "canonicalizes an XML file" do
      with_temp_file("<root><b>2</b><a>1</a></root>", ".xml") do |input|
        output = capture_stdout do
          described_class.start(["format", input])
        end

        expect(output).to include("<root>")
        expect(output).to include("<a>1</a>")
        expect(output).to include("<b>2</b>")
      end
    end

    it "canonicalizes a JSON file" do
      with_temp_file('{"z":3,"a":1}', ".json") do |input|
        output = capture_stdout do
          described_class.start(["format", input])
        end

        expect(output).to include('"a"')
        expect(output).to include('"z"')
      end
    end

    it "canonicalizes a YAML file" do
      with_temp_file("z: 3\na: 1", ".yaml") do |input|
        output = capture_stdout do
          described_class.start(["format", input])
        end

        expect(output).to include("a:")
        expect(output).to include("z:")
      end
    end

    it "writes output to file when --output specified" do
      with_temp_file("<root><b>2</b><a>1</a></root>", ".xml") do |input|
        Tempfile.create(["output", ".xml"]) do |output_file|
          capture_stdout do
            described_class.start(["format", input, "--output",
                                   output_file.path])
          end

          result = File.read(output_file.path)
          expect(result).to include("<root>")
        end
      end
    end

    it "respects --format option" do
      with_temp_file("<root><a>1</a></root>", ".txt") do |input|
        output = capture_stdout do
          described_class.start(["format", input, "--format", "xml"])
        end

        expect(output).to include("<root>")
      end
    end

    it "uses pretty mode by default" do
      with_temp_file("<root><b>2</b><a>1</a></root>", ".xml") do |input_file|
        output = capture_stdout do
          described_class.start(["format", input_file])
        end

        # Default is now pretty mode with indentation
        expect(output).to include("<root>")
        expect(output).to include("  <b>2</b>")
        expect(output).to include("  <a>1</a>")
      end
    end

    it "uses pretty mode when specified" do
      with_temp_file("<root><b>2</b><a>1</a></root>", ".xml") do |input|
        output = capture_stdout do
          described_class.start(["format", input, "--mode", "pretty"])
        end

        # Pretty mode includes indentation
        expect(output).to include("  <a>")
        expect(output).to include("  <b>")
      end
    end

    it "respects --indent option in pretty mode" do
      with_temp_file("<root><a>1</a></root>", ".xml") do |input|
        output = capture_stdout do
          described_class.start(["format", input, "--mode", "pretty",
                                 "--indent", "4"])
        end

        # Should have 4 spaces of indentation
        expect(output).to include("    <a>")
      end
    end

    it "uses tab indentation for XML when indent_type is tab" do
      with_temp_file("<root><a>1</a></root>", ".xml") do |input|
        output = capture_stdout do
          described_class.start(["format", input, "--mode", "pretty",
                                 "--indent-type", "tab"])
        end

        # Should have tab indentation
        expect(output).to include("\t<a>")
      end
    end

    it "uses space indentation for XML by default" do
      with_temp_file("<root><a>1</a></root>", ".xml") do |input|
        output = capture_stdout do
          described_class.start(["format", input, "--mode", "pretty"])
        end

        # Should have space indentation (2 spaces default)
        expect(output).to include("  <a>")
        expect(output).not_to include("\t<a>")
      end
    end

    it "uses tab indentation for JSON when indent_type is tab" do
      with_temp_file('{"z":3,"a":1}', ".json") do |input|
        output = capture_stdout do
          described_class.start(["format", input, "--mode", "pretty",
                                 "--indent-type", "tab"])
        end

        # Should have tab indentation
        expect(output).to include("\t\"a\"")
      end
    end

    it "uses custom space indentation for JSON" do
      with_temp_file('{"a":{"b":1}}', ".json") do |input|
        output = capture_stdout do
          described_class.start(["format", input, "--mode", "pretty",
                                 "--indent", "4"])
        end

        # Should have 4-space indentation
        expect(output).to include("    \"a\"")
        expect(output).to include("        \"b\"")
      end
    end
  end

  describe "diff command" do
    it "reports files as equivalent when they are" do
      with_temp_file("<root><a>1</a></root>", ".xml") do |file1|
        with_temp_file("<root><a>1</a></root>", ".xml") do |file2|
          output = capture_stdout do
            expect do
              described_class.start(["diff", file1, file2])
            end.to raise_error(SystemExit) do |error|
              expect(error.status).to eq(0)
            end
          end

          expect(output).to include("semantically equivalent")
        end
      end
    end

    it "shows diff when files differ" do
      with_temp_file("<root><a>1</a></root>", ".xml") do |file1|
        with_temp_file("<root><a>2</a></root>", ".xml") do |file2|
          output = capture_stdout do
            expect do
              described_class.start(["diff", file1, file2, "--verbose"])
            end.to raise_error(SystemExit) do |error|
              expect(error.status).to eq(1)
            end
          end

          expect(output).to include("Visual Diff:")
        end
      end
    end
  end

  describe "explain command" do
    it "prints the summary and exits 0 when files are equivalent" do
      with_temp_file("<doc><a>1</a></doc>", ".xml") do |file1|
        with_temp_file("<doc><a>1</a></doc>", ".xml") do |file2|
          output = capture_stdout do
            expect do
              described_class.start(["explain", file1, file2])
            end.to raise_error(SystemExit) do |error|
              expect(error.status).to eq(0)
            end
          end

          expect(output).to include("The two xml documents are equivalent.")
        end
      end
    end

    it "prints the summary and exits 1 when files differ" do
      with_temp_file("<doc><a>1</a></doc>", ".xml") do |file1|
        with_temp_file("<doc><a>2</a></doc>", ".xml") do |file2|
          output = capture_stdout do
            expect do
              described_class.start(["explain", file1, file2])
            end.to raise_error(SystemExit) do |error|
              expect(error.status).to eq(1)
            end
          end

          expect(output)
            .to include("The two xml documents differ: 1 change (1 changed).")
          expect(output).to include("- Changed text content at ")
        end
      end
    end

    it "emits the structured summary with --json" do
      with_temp_file('{"a":1}', ".json") do |file1|
        with_temp_file('{"a":2}', ".json") do |file2|
          output = capture_stdout do
            expect do
              described_class.start(["explain", file1, file2, "--json"])
            end.to raise_error(SystemExit) do |error|
              expect(error.status).to eq(1)
            end
          end

          expect(output).to include('"equivalent": false')
          expect(output).to include('"kind": "changed"')
        end
      end
    end
  end

  describe "digest command" do
    it "prints the canonical digest of a file" do
      with_temp_file('{"b":2,"a":1}', ".json") do |input|
        output = capture_stdout do
          described_class.start(["digest", input])
        end
        expect(output.strip).to eq(Canon.digest_json('{"b":2,"a":1}'))
      end
    end

    it "honors --algorithm and --format" do
      with_temp_file('{"a":1}', ".txt") do |input|
        output = capture_stdout do
          described_class.start(["digest", input, "--format", "json",
                                 "--algorithm", "sha512"])
        end
        expect(output.strip)
          .to eq(Canon.digest_json('{"a":1}', algorithm: "sha512"))
      end
    end

    it "digests a directory with --tree and --json" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "a.xml"), "<a/>")
        File.write(File.join(dir, "b.json"), '{"a":1}')
        output = capture_stdout do
          described_class.start(["digest", "--tree", dir, "--json"])
        end
        parsed = Canon::JsonParsing.parse(output)
        expect(parsed["digest"]).to eq(Canon.digest_tree(dir))
        expect(parsed["files"].map { |file| file["path"] })
          .to eq(["a.xml", "b.json"])
      end
    end

    it "treats a directory argument as tree mode" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "a.json"), '{"a":1}')
        output = capture_stdout do
          described_class.start(["digest", dir])
        end
        expect(output.strip).to eq(Canon.digest_tree(dir))
      end
    end

    it "accepts repeated --ignore flags" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "a.xml"), "<a/>")
        File.write(File.join(dir, "b.tmp"), "x")
        File.write(File.join(dir, "c.log"), "y")
        output = capture_stdout do
          described_class.start(["digest", "--tree", dir,
                                 "--ignore", "*.tmp", "--ignore", "*.log"])
        end
        expect(output.strip)
          .to eq(Canon.digest_tree(dir, ignore: ["*.tmp", "*.log"]))
      end
    end
  end

  describe "merge command" do
    it "merges three JSON files and prints the canonical result" do
      with_temp_file('{"a":1,"b":2}', ".json") do |base|
        with_temp_file('{"a":9,"b":2}', ".json") do |ours|
          with_temp_file('{"a":1,"b":8}', ".json") do |theirs|
            stdout, stderr, status = run_cli(
              ["merge", "--base", base, "--ours", ours, "--theirs", theirs],
            )
            expect(status).to eq(0)
            expect(stderr).to eq("")
            expect(stdout).to eq("{\"a\":9,\"b\":8}\n")
          end
        end
      end
    end

    it "writes the merged result to --output" do
      with_temp_file("a: 1\nb: 2\n", ".yaml") do |base|
        with_temp_file("a: 9\nb: 2\n", ".yaml") do |ours|
          with_temp_file("a: 1\nb: 8\n", ".yaml") do |theirs|
            Tempfile.create(["merged", ".yaml"]) do |output|
              stdout, _stderr, status = run_cli(
                ["merge", "--base", base, "--ours", ours, "--theirs", theirs,
                 "--output", output.path],
              )
              expect(status).to eq(0)
              expect(stdout).to eq("")
              expect(File.read(output.path)).to eq("---\na: 9\nb: 8\n")
            end
          end
        end
      end
    end

    it "exits 1 with conflict markers on conflicts" do
      with_temp_file('{"a":1}', ".json") do |base|
        with_temp_file('{"a":2}', ".json") do |ours|
          with_temp_file('{"a":3}', ".json") do |theirs|
            stdout, stderr, status = run_cli(
              ["merge", "--base", base, "--ours", ours, "--theirs", theirs,
               "--conflict-style", "markers"],
            )
            expect(status).to eq(1)
            expect(stderr).to include("Conflict at /a (value)")
            expect(stdout).to include("<<<<<<< ours \"/a\" (value)")
            expect(stdout).to include("{\"a\":2}")
          end
        end
      end
    end

    it "merges three XML files and prints the canonical result" do
      with_temp_file("<doc><a>1</a></doc>", ".xml") do |base|
        with_temp_file("<doc><a>2</a></doc>", ".xml") do |ours|
          with_temp_file("<doc><a>1</a></doc>", ".xml") do |theirs|
            stdout, stderr, status = run_cli(
              ["merge", "--base", base, "--ours", ours, "--theirs", theirs],
            )
            expect(status).to eq(0)
            expect(stderr).to eq("")
            expect(stdout).to eq("<doc><a>2</a></doc>\n")
          end
        end
      end
    end

    it "merges three HTML files and reports selector conflicts" do
      with_temp_file('<p id="a">one</p>', ".html") do |base|
        with_temp_file('<p id="a">ours</p>', ".html") do |ours|
          with_temp_file('<p id="a">theirs</p>', ".html") do |theirs|
            stdout, stderr, status = run_cli(
              ["merge", "--base", base, "--ours", ours, "--theirs", theirs],
            )
            expect(status).to eq(1)
            expect(stderr).to include("Conflict at html/body/p/text()[1] (value)")
            expect(stdout).to include('<p id="a">ours</p>')
          end
        end
      end
    end

    it "emits the JSON report with --conflict-style json" do
      with_temp_file('{"a":1}', ".json") do |base|
        with_temp_file('{"a":2}', ".json") do |ours|
          with_temp_file('{"a":3}', ".json") do |theirs|
            stdout, _stderr, status = run_cli(
              ["merge", "--base", base, "--ours", ours, "--theirs", theirs,
               "--conflict-style", "json"],
            )
            expect(status).to eq(1)
            parsed = Canon::JsonParsing.parse(stdout)
            expect(parsed["clean"]).to be(false)
            expect(parsed["conflicts"].first["path"]).to eq("/a")
            expect(parsed["conflicts"].first["reason"]).to eq("value")
          end
        end
      end
    end
  end

  private

  def run_cli(args)
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    status = 0
    begin
      described_class.start(args)
    rescue SystemExit => e
      status = e.status
    ensure
      stdout = $stdout.string
      stderr = $stderr.string
      $stdout = old_stdout
      $stderr = old_stderr
    end
    [stdout, stderr, status]
  end

  def with_temp_file(content, ext)
    Tempfile.create(["test", ext]) do |file|
      file.write(content)
      file.flush
      yield file.path
    end
  end

  def capture_stdout
    old_stdout = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = old_stdout
  end
end
