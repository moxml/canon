# frozen_string_literal: true

require "spec_helper"
require "canon/commands/patch_command"
require "tmpdir"
require "fileutils"

RSpec.describe Canon::Commands::PatchCommand do
  let(:temp_dir) { Dir.mktmpdir }

  after { FileUtils.rm_rf(temp_dir) }

  def write(name, content)
    path = File.join(temp_dir, name)
    File.write(path, content)
    path
  end

  describe "JSON" do
    it "emits an RFC 6902 JSON Patch" do
      from = write("a.json", '{"a":1}')
      to = write("b.json", '{"a":2}')

      expect { described_class.new.generate(from, to) }
        .to output(/"op": "replace"/).to_stdout
    end

    it "applies a patch document and prints the canonical result" do
      document = write("a.json", '{"b":2,"a":1}')
      patch = write("p.json", '[{"op":"replace","path":"/a","value":9}]')

      expect { described_class.new.apply(document, patch) }
        .to output(/"a": 9/).to_stdout
    end

    it "emits an RFC 7396 merge patch with merge: true" do
      from = write("a.json", '{"a":1,"b":2}')
      to = write("b.json", '{"a":1}')

      expect { described_class.new(merge: true).generate(from, to) }
        .to output(/"b": null/).to_stdout
    end
  end

  describe "YAML" do
    it "emits an RFC 6902 JSON Patch over the YAML data model" do
      from = write("a.yml", "a: 1\n")
      to = write("b.yml", "a: 2\n")

      expect { described_class.new.generate(from, to) }
        .to output(/"path": "\/a"/).to_stdout
    end
  end

  describe "XML" do
    it "emits an RFC 5261 XML diff document" do
      from = write("a.xml", "<doc><a>1</a></doc>")
      to = write("b.xml", "<doc><a>2</a></doc>")

      expect { described_class.new.generate(from, to) }
        .to output(%r{<replace sel="doc/a/text\(\)\[1\]">2</replace>}).to_stdout
    end

    it "applies an XML diff document and prints the canonical result" do
      document = write("a.xml", "<doc><a>1</a></doc>")
      patch = write("p.xml", '<diff><replace sel="doc/a/text()[1]">2</replace></diff>')

      expect { described_class.new.apply(document, patch) }
        .to output(%r{<a>2</a>}).to_stdout
    end
  end

  it "writes the patch to the --output file" do
    from = write("a.xml", "<doc><a>1</a></doc>")
    to = write("b.xml", "<doc><a>2</a></doc>")
    target = File.join(temp_dir, "out.xml")

    expect do
      described_class.new(output: target).generate(from, to)
    end.not_to output.to_stdout
    expect(File.read(target)).to include("<replace sel=\"doc/a/text()[1]\">2</replace>")
  end

  it "uses --format when the extension is unknown" do
    from = write("a.txt", "<doc><a>1</a></doc>")
    to = write("b.txt", "<doc><a>2</a></doc>")

    expect { described_class.new(format: "xml").generate(from, to) }
      .to output(/<replace sel="doc\/a\/text\(\)\[1\]">2<\/replace>/).to_stdout
  end
end
