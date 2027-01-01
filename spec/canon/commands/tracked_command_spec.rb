# frozen_string_literal: true

require "spec_helper"
require "canon/cli"
require "support/docx_fixtures"
require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe Canon::Commands::TrackedCommand do
  let(:command_class) { described_class }
  let(:dir) { Dir.mktmpdir }
  let(:tracked_path) { File.join(dir, "contract.docx") }
  let(:author) { "A. Reviewer" }
  let(:date) { "2027-01-15T00:00:00Z" }

  before do
    docx = Canon::Package::Docx.tracked_changes(
      DocxFixtures.before_docx, DocxFixtures.after_docx,
      author: author, date: date
    )
    File.binwrite(tracked_path, docx.to_docx)
  end

  after do
    FileUtils.rm_rf(dir)
  end

  def invoke(options, file = tracked_path)
    stdout = StringIO.new
    stderr = StringIO.new
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = stdout
    $stderr = stderr
    status = 0
    begin
      command_class.new(options).run(file)
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = old_stdout
      $stderr = old_stderr
    end
    [stdout.string, stderr.string, status]
  end

  it "prints tab-separated tracked change lines" do
    out, err, status = invoke({})
    expect(status).to eq(0)
    expect(err).to eq("")
    lines = out.lines.map(&:chomp)
    expect(lines.length).to eq(7)
    expect(lines.first).to eq(
      "insert\t#{author}\t#{date}\t" \
      "/w:document/w:body/w:p[3]/w:ins[1]\t " \
      "and in accordance with the agreed schedule",
    )
    expect(lines[3]).to eq(
      "delete\t#{author}\t#{date}\t" \
      "/w:document/w:body/w:p[5]/w:pPr/w:rPr/w:del[1]\t",
    )
    expect(lines.last).to eq(
      "insert\t#{author}\t#{date}\t" \
      "/w:document/w:body/w:p[7]/w:ins[1]\t" \
      "Governing law: England and Wales.",
    )
  end

  it "emits the structured JSON report with --json" do
    out, err, status = invoke(json: true)
    expect(status).to eq(0)
    expect(err).to eq("")
    parsed = Canon::JsonParsing.parse(out)
    expect(parsed["path"]).to eq(tracked_path)
    expect(parsed["entries"].length).to eq(7)
    expect(parsed["entries"].first).to include(
      "path" => "/w:document/w:body/w:p[3]/w:ins[1]",
      "kind" => "insert",
      "text" => " and in accordance with the agreed schedule",
      "author" => author,
      "date" => date,
      "revision_id" => 1,
      "paragraph_index" => 3,
      "scope" => "run",
      "name" => nil,
    )
    expect(parsed["summary"]).to eq(
      "total" => 7,
      "insertions" => 4,
      "deletions" => 3,
      "moves_from" => 0,
      "moves_to" => 0,
      "paragraph_marks" => 2,
    )
  end

  it "exits 2 on missing, malformed or non-DOCX input" do
    _out, err, status = invoke({}, File.join(dir, "missing.docx"))
    expect(status).to eq(2)
    expect(err).to include("Error:")
    bad_path = File.join(dir, "bad.docx")
    File.binwrite(bad_path, "not a zip")
    _out, err, status = invoke({}, bad_path)
    expect(status).to eq(2)
    expect(err).to include("Error:")
    _out, err, status = invoke({}, nil)
    expect(status).to eq(2)
    expect(err).to include("Specify FILE")
  end

  it "is registered as the canon tracked CLI command" do
    expect(Canon::Cli.tasks["tracked"]).not_to be_nil
    expect(Canon::Cli.tasks["tracked"].options.keys).to include(:json)
  end
end
