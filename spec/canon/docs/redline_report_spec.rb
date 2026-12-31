# frozen_string_literal: true

require "spec_helper"

# Review gate for the redline report document
# (docs/features/diff-formatting/redline-report.adoc): the page must cover
# the shipped API surface, views, CLI options, constants, and safety
# contract, and the documented behavior is exercised against the shipped
# implementation.
RSpec.describe "redline report document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/features/diff-formatting/redline-report.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists with the expected structure" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("= Redline HTML report")
    expect(doc).to include("grand_parent: Features")
    expect(doc).to include("== Purpose")
    expect(doc).to include("== Word-level change marking")
    expect(doc).to include("== Report structure")
    expect(doc).to include("== Document views")
    expect(doc).to include("== Escaping and safety")
    expect(doc).to include("== CLI")
    expect(doc).to include("== Determinism and limits")
  end

  it "documents every view and show_diffs mode" do
    Canon::Redline::VIEWS.each do |view|
      expect(doc).to include(view.to_s),
                     "view #{view} not documented"
    end
    Canon::Redline::SHOW_DIFFS_MODES.each do |mode|
      expect(doc).to include(mode.to_s),
                     "show_diffs mode #{mode} not documented"
    end
  end

  it "documents the CLI report values and options" do
    Canon::Redline::REPORT_FORMATS.each do |value|
      expect(doc).to include(value), "report format #{value} not documented"
    end
    expect(doc).to include("--report")
    expect(doc).to include("--side-by-side")
    expect(doc).to include("--output")
  end

  it "cites the library API constants and entry points" do
    expect(doc).to include("Canon::Redline.report")
    expect(doc).to include("Canon::Redline.word_diff")
    expect(doc).to include("Canon::Redline.mark")
    expect(doc).to include("Canon::Redline::Report")
    expect(doc).to include("Canon::Redline::ChangeEntry")
    expect(doc).to include("Canon::Redline::SequenceDiff")
    expect(doc).to include("Canon::Redline::PointerPath")
    expect(doc).to include("Canon::Redline::HtmlEscaper")
    expect(doc).to include("DEFAULT_MAX_CELLS")
    expect(doc).to include("MAX_DP_CELLS")
  end

  it "states the documented DP budgets" do
    expect(doc).to include(
      Canon::Redline::SequenceDiff::DEFAULT_MAX_CELLS.to_s.reverse
        .scan(/\d{1,3}/).join(",").reverse,
    )
    expect(doc).to include(
      Canon::Redline::LineDiff::MAX_DP_CELLS.to_s.reverse
        .scan(/\d{1,3}/).join(",").reverse,
    )
  end

  it "documents the escaping contract exercised by the renderer" do
    expect(doc).to include("HtmlEscaper")
    expect(doc).to include("&lt;")
    expect(doc).to include("&gt;")
    expect(doc).to include("U+FFFD")

    html = Canon::Redline.report(
      "<r><x>&lt;script&gt;alert(1)&lt;/script&gt;</x></r>",
      "<r><x>&lt;script&gt;alert(2)&lt;/script&gt;</x></r>",
      format: :xml,
    )
    expect(html.downcase).not_to include("<script")
    expect(html).to include("&lt;script&gt;")
  end

  it "renders the documented report structure and inline marks" do
    html = Canon::Redline.report(
      "<root><item>Hello world</item></root>",
      "<root><item>Hello brave universe</item></root>",
      format: :xml,
    )

    expect(html).to include("<ins>brave universe</ins>")
    expect(html).to include("<del>world</del>")
    expect(html).to include("canon-normative-only")
    expect(html).to include("<table class=\"unified\">")

    side = Canon::Redline.report(
      "<root><item>Hello world</item></root>",
      "<root><item>Hello brave universe</item></root>",
      format: :xml,
      view: :side_by_side,
    )
    expect(side).to include("<table class=\"side-by-side\">")
    expect(side).to include("Before")
    expect(side).to include("After")
  end
end
