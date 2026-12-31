# frozen_string_literal: true

require "spec_helper"
require "canon/commands/digest_command"
require "tmpdir"
require "fileutils"
require "stringio"

RSpec.describe Canon::Commands::DigestCommand do
  let(:temp_dir) { Dir.mktmpdir }

  after { FileUtils.rm_rf(temp_dir) }

  def write(name, content)
    path = File.join(temp_dir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def capture_stdout
    old_stdout = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = old_stdout
  end

  describe "file mode" do
    it "prints the canonical digest of a file" do
      path = write("a.json", '{"b":2,"a":1}')
      output = capture_stdout { described_class.new.run(path) }
      expect(output.strip).to eq(Canon.digest_json('{"b":2,"a":1}'))
    end

    it "accepts format and algorithm options" do
      path = write("data.txt", '{"a":1}')
      output = capture_stdout do
        described_class.new(format: "json", algorithm: "sha512").run(path)
      end
      expect(output.strip)
        .to eq(Canon.digest_json('{"a":1}', algorithm: "sha512"))
    end

    it "emits a JSON report with json: true" do
      path = write("a.xml", '<r b="2" a="1"/>')
      output = capture_stdout do
        described_class.new(json: true).run(path)
      end
      parsed = Canon::JsonParsing.parse(output)
      expect(parsed["path"]).to eq(path)
      expect(parsed["format"]).to eq("xml")
      expect(parsed["algorithm"]).to eq("sha256")
      expect(parsed["digest"]).to eq(Canon.digest_xml('<r b="2" a="1"/>'))
    end

    it "aborts on an unknown extension without --format" do
      path = write("data.txt", '{"a":1}')
      expect { described_class.new.run(path) }
        .to raise_error(SystemExit) do |error|
          expect(error.status).to eq(1)
        end
    end

    it "aborts on an unsupported algorithm" do
      path = write("a.json", '{"a":1}')
      expect { described_class.new(algorithm: "nope").run(path) }
        .to output(/Unsupported digest algorithm/).to_stderr.and(
          raise_error(SystemExit),
        )
    end
  end

  describe "tree mode" do
    it "digests a directory argument recursively" do
      write("nested/a.xml", '<r b="2" a="1"/>')
      write("b.json", '{"a":1}')
      output = capture_stdout { described_class.new.run(temp_dir) }
      expect(output.strip).to eq(Canon.digest_tree(temp_dir))
    end

    it "digests a directory given with --tree" do
      write("a.json", '{"a":1}')
      output = capture_stdout do
        described_class.new(tree: temp_dir).run
      end
      expect(output.strip).to eq(Canon.digest_tree(temp_dir))
    end

    it "excludes ignore patterns" do
      write("a.json", '{"a":1}')
      write("skip.tmp", "x")
      write("logs/a.log", "log")
      output = capture_stdout do
        described_class.new(tree: temp_dir, ignore: [["*.tmp"], ["logs"]])
          .run
      end
      expect(output.strip)
        .to eq(Canon.digest_tree(temp_dir, ignore: ["*.tmp", "logs"]))
    end

    it "emits the manifest JSON with json: true" do
      write("nested/a.xml", "<a/>")
      write("b.json", '{"a":1}')
      write("note.txt", "raw")
      output = capture_stdout do
        described_class.new(tree: temp_dir, json: true).run
      end
      parsed = Canon::JsonParsing.parse(output)
      manifest = Canon.digest_tree(temp_dir, manifest: true)
      expect(parsed["digest"]).to eq(manifest[:digest])
      expect(parsed["algorithm"]).to eq("sha256")
      expect(parsed["files"].map { |file| file["path"] })
        .to eq(["b.json", "nested/a.xml", "note.txt"])
      expect(parsed["files"].map { |file| file["format"] })
        .to eq(%w[json xml raw])
    end

    it "applies an explicit format to every file" do
      write("a.dat", '{"b":2,"a":1}')
      output = capture_stdout do
        described_class.new(tree: temp_dir, format: "json").run
      end
      expect(output.strip).to eq(Canon.digest_tree(temp_dir, format: :json))
    end

    it "aborts when both FILE and --tree are given" do
      path = write("a.json", '{"a":1}')
      expect { described_class.new(tree: temp_dir).run(path) }
        .to output(/Specify either FILE or --tree DIR/).to_stderr.and(
          raise_error(SystemExit),
        )
    end

    it "aborts when neither FILE nor --tree is given" do
      expect { described_class.new.run }
        .to output(/Specify FILE or --tree DIR/).to_stderr.and(
          raise_error(SystemExit),
        )
    end
  end
end
