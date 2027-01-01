# frozen_string_literal: true

require "spec_helper"
require_relative "../../../scripts/competitor_bench"

# Review gate for the field board (docs/_references/field-board.adoc,
# moxml/canon#408): the page exists for every operation canon sells,
# carries the reference-run context and exact commands, and the renderer
# keeps its contract on a synthetic result.
RSpec.describe "Field board document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/field-board.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists with the reference-run header, commands and the law" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("= Field board")
    expect(doc).to include("== Reference run")
    expect(doc).to include("| Generated |")
    expect(doc).to include("| Machine |")
    expect(doc).to include("| Engines |")
    expect(doc).to include("== Commands")
    expect(doc).to include("rake performance:competitors")
    expect(doc).to include("rake performance:board")
  end

  it "has one table per operation canon sells" do
    CompetitorBench::OPERATIONS.each_value do |operation|
      expect(doc).to include("== #{operation}")
    end
    expect(doc.scan(/^\| Document \|/).length).to eq(CompetitorBench::OPERATIONS.length)
  end

  it "documents the small-document C14N fast-parse update (moxml/canon#540)" do
    expect(doc).to include("Small-document fast parse update (moxml/canon#540)")
    expect(doc).to include("moxml recover parse + diagnostics gate")
    expect(doc).to include("strict: false")
    expect(doc).to include("1.247 ms")
    expect(doc).to include("0.087 ms")
  end

  it "states a verdict per row (canon leads or the page states why)" do
    expect(doc.scan(/^\* .+: canon (leads|trails)/).length).to be >= 10
    expect(doc).to include("vs best competitor")
  end

  it "renders a synthetic result with ratios, verdicts and the why note" do
    result = {
      "generated_at" => "2026-12-28T00:00:00Z",
      "machine" => { "cpu" => "test", "os" => "test" },
      "ruby" => "4.0.0",
      "engines" => { "moxml" => "1.0.0" },
      "tools" => { "ruby" => "4.0.0" },
      "documents" => { "xml" => [{ "name" => "100 KB", "bytes" => 1000 }] },
      "tables" => [{
        "operation" => "XML C14N 1.1",
        "notes" => "notes",
        "why" => "why text",
        "lanes" => ["canon", "field"],
        "headline" => "canon",
        "competitors" => ["field"],
        "rows" => [
          { "doc" => "100 KB", "canon" => 200.0, "field" => 100.0 },
          { "doc" => "1 MB", "canon" => 2.0, "field" => 8.0 },
        ],
      }],
    }
    rendered = CompetitorBench.render_adoc(result)
    expect(rendered).to include("| 100 KB | 200 | 100 | 2.00x")
    expect(rendered).to include("| 1 MB | 2.000 | 8.000 | 0.25x")
    expect(rendered).to include("canon leads (2.0x)")
    expect(rendered).to include("canon trails (0.250x of the best competitor)")
    expect(rendered).to include("why text")
  end

  it "documents the quiet-runner performance gate (moxml/canon#541)" do
    expect(doc).to include("Performance regression gate (moxml/canon#541)")
    expect(doc).to include("c14n_small", "semantic_xml",
                           "spec/support/benchmark_gate.yml")
    expect(doc).to include("moxml/canon#512")
    rendered = CompetitorBench.render_adoc(
      "generated_at" => "2026-12-28T00:00:00Z",
      "machine" => { "cpu" => "test", "os" => "test" },
      "ruby" => "4.0.0", "engines" => {}, "tools" => {},
      "documents" => {}, "tables" => []
    )
    expect(rendered).to include("Performance regression gate (moxml/canon#541)")
    expect(rendered).to include("| `c14n_small` |")
  end

  it "documents competitor availability and omitted rows" do
    expect(doc).to include("== Competitor availability (moxml/canon#542)")
    %w[xmldiff Suture Graphtage quadratic canon-only].each do |token|
      expect(doc).to include(token)
    end
    result = {
      "generated_at" => "2026-12-28T00:00:00Z",
      "machine" => { "cpu" => "test", "os" => "test" },
      "ruby" => "4.0.0",
      "engines" => {},
      "tools" => {
        "xmldiff" => "present",
        "graphtage" => "not installed",
        "suture" => "not installed",
      },
      "documents" => {},
      "tables" => [],
    }
    rendered = CompetitorBench.render_adoc(result)
    expect(rendered).to include("== Competitor availability (moxml/canon#542)")
    expect(rendered).to include("xmldiff (Python): present")
    expect(rendered)
      .to include("Suture (Rust semantic merge): not installed")
    expect(rendered).to include("Graphtage (Python tree diff): not installed")
  end
end
