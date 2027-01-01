# frozen_string_literal: true

require "spec_helper"
require "canon/cli"
require "stringio"
require "tmpdir"
require "fileutils"

RSpec.describe "canon diff RDF Patch and SPARQL Update output" do
  let(:first_nq) do
    "<http://example.org/s> <http://example.org/p> \"old\" .\n" \
      "<http://example.org/s2> <http://example.org/p> <http://example.org/o> .\n"
  end
  let(:second_nq) do
    "<http://example.org/s> <http://example.org/p> \"new\" .\n" \
      "<http://example.org/s2> <http://example.org/p> <http://example.org/o> .\n" \
      "<http://example.org/s3> <http://example.org/p> " \
      "<http://example.org/o> <http://example.org/g> .\n"
  end

  def capture_streams
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    yield
    [$stdout.string, $stderr.string]
  ensure
    $stdout = old_stdout
    $stderr = old_stderr
  end

  def run_cli(*args)
    status = 0
    out, err = capture_streams do
      Canon::Cli.start(args.flatten)
    rescue SystemExit => e
      status = e.status
    end
    [out, err, status]
  end

  def with_nq_files
    Dir.mktmpdir("canon-rdf-patch") do |dir|
      first = File.join(dir, "first.nq")
      second = File.join(dir, "second.nq")
      File.write(first, first_nq)
      File.write(second, second_nq)
      yield dir, first, second
    end
  end

  it "emits RDF Patch with --output-format rdf-patch and exits 1" do
    with_nq_files do |_dir, first, second|
      out, err, status = run_cli(
        "diff", first, second, "--output-format", "rdf-patch"
      )
      expect(status).to eq(1)
      expect(err).to eq("")
      expect(out).to eq(Canon::Rdfc::Patch.rdf_patch(first_nq, second_nq))
      expect(out).to start_with("TX .\n")
      expect(out).to include("D <http://example.org/s>")
      expect(out).to include("A <http://example.org/s3>")
      expect(Canon::Rdfc.equivalent?(
               second_nq,
               Canon::Rdfc.apply_patch(out, first_nq),
             )).to be(true)
    end
  end

  it "emits SPARQL Update with --output-format sparql-update" do
    with_nq_files do |_dir, first, second|
      out, err, status = run_cli(
        "diff", first, second, "--output-format", "sparql-update"
      )
      expect(status).to eq(1)
      expect(err).to eq("")
      expect(out).to start_with("DELETE DATA {\n")
      expect(out).to include("INSERT DATA {")
      expect(out).to include("GRAPH <http://example.org/g> {")
    end
  end

  it "prints nothing and exits 0 for equivalent datasets" do
    with_nq_files do |_dir, first, _second|
      out, err, status = run_cli(
        "diff", first, first, "--output-format", "rdf-patch"
      )
      expect(status).to eq(0)
      expect(err).to eq("")
      expect(out).to eq("")
    end
  end

  it "honors --no-exit-code for differing datasets" do
    with_nq_files do |_dir, first, second|
      out, _err, status = run_cli(
        "diff", first, second, "--output-format", "rdf-patch",
        "--no-exit-code"
      )
      expect(status).to eq(0)
      expect(out).to start_with("TX .\n")
    end
  end

  it "accepts --format nquads for non-.nq file names" do
    with_nq_files do |dir, first, _second|
      txt1 = File.join(dir, "first.txt")
      txt2 = File.join(dir, "second.txt")
      File.write(txt1, first_nq)
      File.write(txt2, second_nq)
      out, _err, status = run_cli(
        "diff", txt1, txt2, "--format", "nquads",
        "--output-format", "rdf-patch"
      )
      expect(status).to eq(1)
      expect(out).to eq(Canon::Rdfc::Patch.rdf_patch(first_nq, second_nq))
      expect(first).to end_with(".nq")
    end
  end

  it "refuses non-N-Quads inputs for RDF output formats" do
    Dir.mktmpdir("canon-rdf-cli") do |dir|
      xml1 = File.join(dir, "a.xml")
      xml2 = File.join(dir, "b.xml")
      File.write(xml1, "<r/>")
      File.write(xml2, "<r/>")
      _out, err, status = run_cli(
        "diff", xml1, xml2, "--output-format", "rdf-patch"
      )
      expect(status).to eq(2)
      expect(err).to include("require N-Quads inputs")
    end
  end

  it "reports malformed N-Quads errors with exit status 2" do
    Dir.mktmpdir("canon-rdf-cli") do |dir|
      bad = File.join(dir, "bad.nq")
      good = File.join(dir, "good.nq")
      File.write(bad, "not n-quads\n")
      File.write(good, first_nq)
      _out, err, status = run_cli(
        "diff", good, bad, "--output-format", "rdf-patch"
      )
      expect(status).to eq(2)
      expect(err).to include("Error:")
    end
  end

  it "documents the RDF output formats in CLI help" do
    out, _err, _status = run_cli("help", "diff")
    expect(out).to include("rdf-patch")
    expect(out).to include("sparql-update")
  end
end
