# frozen_string_literal: true

require "spec_helper"
require "yaml"
require "tmpdir"
require_relative "../../../scripts/conformance_report"

# Review gate for the published conformance matrix (docs/_references/
# conformance-matrix.adoc, moxml/canon#409): the page exists with the
# reference-run header, every vendored suite has a row, every ledgered
# family on the page carries a posture line, and the renderer keeps its
# contract on a synthetic report.
RSpec.describe "conformance-matrix document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/conformance-matrix.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists with the reference-run header and the regenerate command" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("= Conformance matrix")
    expect(doc).to include("== Reference run")
    expect(doc).to include("| Generated |")
    expect(doc).to include("| Ruby |")
    expect(doc).to include("| Engines |")
    expect(doc).to include("== The matrix")
    expect(doc).to include("rake conformance:report")
  end

  it "carries a row for every vendored suite" do
    ConformanceReport::SUITE_SPECS.each_key do |suite|
      expect(doc).to include("| #{suite} |")
    end
    ConformanceReport::EXAMPLE_SUITES.each_value do |suite|
      expect(doc).to include("| #{suite} |")
    end
  end

  it "states a posture for every ledgered family the matrix names" do
    pattern = /^\| (?:XML Conformance[^|]+|JSONTestSuite|yaml-test-suite) \| [^|]+ \| \d+ \| \d+ \| ([^|]+) \|/
    cells = doc.scan(pattern).flatten
    families = cells.flat_map do |cell|
      cell.split("; ").map { |part| part.split(":").first.strip }
    end
    expect(families).not_to be_empty
    families.uniq.each do |family|
      expect(doc).to include("| #{family} |")
    end
  end

  it "renders a synthetic report with one row per suite and its posture" do
    report = {
      "generated_at" => "2026-12-28T00:00:00Z",
      "ruby" => "4.0.0",
      "platform" => "test",
      "engines" => { "moxml" => "1.0.0" },
      "xml_backend" => "moxml",
      "xml_adapter" => "leptris",
      "yaml_backend" => "yeptris",
      "records" => [
        { "suite" => "XML Conformance (libxml2 instance corpus)",
          "lane" => "xml: moxml", "total" => 10, "passed" => 8,
          "ledger" => { "inequivalent" => 2 }, "notes" => "none" },
      ],
      "examples" => {
        "xml_conformance_spec.rb" => { "passed" => 3, "failed" => 0, "pending" => 0 },
      },
    }
    Dir.mktmpdir do |dir|
      file = File.join(dir, "report.yml")
      File.write(file, YAML.dump(report))
      rendered = ConformanceReport.render(file)
      expect(rendered).to include(
        "| XML Conformance (libxml2 instance corpus) | xml: moxml | 10 | 8 | " \
        "inequivalent: 2 | 3/3 | none\n",
      )
      expect(rendered).to include(
        ConformanceReport::POSTURES[["XML Conformance (libxml2 instance corpus)",
                                     "inequivalent"]],
      )
    end
  end
end
