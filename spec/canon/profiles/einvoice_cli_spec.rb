# frozen_string_literal: true

require "spec_helper"
require "canon/cli"
require "rbconfig"
require "stringio"
require "tmpdir"
require "fileutils"

RSpec.describe "canon e-invoicing CLI" do
  let(:einvoice) { Canon::Profiles::Einvoice }
  let(:fixture_dir) { File.expand_path("../../fixtures/einvoice", __dir__) }

  def fixture_path(name)
    File.join(fixture_dir, name)
  end

  def fixture(name)
    File.read(fixture_path(name))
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

  describe "canon digest --profile" do
    it "prints the profile digest of a single file" do
      out, err, status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice"
      )
      expect(status).to eq(0)
      expect(err).to eq("")
      expect(out.strip).to eq(einvoice.digest(fixture("ubl-invoice.xml")))
      expect(out.strip)
        .to eq("04f758fdf76de419331cf6a0141d46c7284bc413cccbcfa1da82e496757371a3")

      auto_out, = run_cli(
        "digest", fixture_path("cii-invoice.xml"), "--profile", "auto"
      )
      expect(auto_out.strip).to eq(einvoice.digest(fixture("cii-invoice.xml")))
    end

    it "emits a JSON report with --json" do
      out, _, status = run_cli(
        "digest", fixture_path("cii-invoice.xml"),
        "--profile", "cii", "--json"
      )
      expect(status).to eq(0)
      parsed = Canon::JsonParsing.parse(out)
      expect(parsed).to eq(
        "path" => fixture_path("cii-invoice.xml"),
        "profile" => "cii",
        "format" => "xml",
        "algorithm" => "sha256",
        "digest" => einvoice.digest(fixture("cii-invoice.xml")),
      )
    end

    it "honors --algorithm" do
      out, _, status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice", "--algorithm", "sha512"
      )
      expect(status).to eq(0)
      expect(out.strip).to eq(
        einvoice.digest(fixture("ubl-invoice.xml"), algorithm: "sha512"),
      )
      expect(out.strip).to have_attributes(length: 128)
    end

    it "recursively digests a batch directory" do
      Dir.mktmpdir do |dir|
        FileUtils.cp(fixture_path("ubl-invoice.xml"), "#{dir}/a.xml")
        FileUtils.cp(fixture_path("cii-invoice.xml"), "#{dir}/b.xml")
        File.write("#{dir}/notes.txt", "ignored")
        out, _, status = run_cli(
          "digest", "--tree", dir, "--profile", "auto", "--json"
        )
        expect(status).to eq(0)
        manifest = Canon::JsonParsing.parse(out)
        expect(manifest["digest"]).to eq(einvoice.digest_tree(dir))
        expect(manifest["files"].map { |file| file["path"] })
          .to eq(%w[a.xml b.xml])
        expect(manifest["files"].map { |file| file["profile"] })
          .to eq(%w[ubl_invoice cii])

        text_out, _, text_status = run_cli(
          "digest", dir, "--profile", "auto"
        )
        expect(text_status).to eq(0)
        expect(text_out.strip).to eq(einvoice.digest_tree(dir))

        ignored, _, ignored_status = run_cli(
          "digest", "--tree", dir, "--profile", "auto", "--ignore", "b.xml"
        )
        expect(ignored_status).to eq(0)
        expect(ignored.strip)
          .to eq(einvoice.digest_tree(dir, ignore: ["b.xml"]))
      end
    end

    it "ingests Schematron results and exits 1 when invalid" do
      out, err, status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice",
        "--schematron-result", fixture_path("schematron-failed.svrl.xml")
      )
      expect(status).to eq(1)
      expect(out).to eq("")
      expect(err).to include("validation (ubl_invoice): invalid")
      expect(err).to include("BT-115")
      expect(err).to include("[warning]")
      expect(err).to include("[info]")

      clean_out, clean_err, clean_status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice",
        "--schematron-result", fixture_path("schematron-pass.svrl.xml")
      )
      expect(clean_status).to eq(0)
      expect(clean_err).to eq("")
      expect(clean_out.strip).to eq(einvoice.digest(fixture("ubl-invoice.xml")))
    end

    it "ingests XSD result files and validator commands" do
      out, err, status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice",
        "--xsd-result", fixture_path("xsd-errors.json")
      )
      expect(status).to eq(1)
      expect(out).to eq("")
      expect(err).to include("Missing child element")

      Dir.mktmpdir do |dir|
        ok_file = File.join(dir, "ok.json")
        File.write(ok_file, '{"valid": true}')
        ok_out, _, ok_status = run_cli(
          "digest", fixture_path("ubl-invoice.xml"),
          "--profile", "ubl-invoice", "--xsd-result", ok_file, "--json"
        )
        expect(ok_status).to eq(0)
        parsed = Canon::JsonParsing.parse(ok_out)
        expect(parsed["validation"]["valid"]).to be(true)
        expect(parsed["validation"]["sources"]).to eq(%w[xml xsd])
      end

      failing = "#{RbConfig.ruby} -e 'STDIN.read; " \
                "STDERR.puts \"cli command failure\"; exit 1'"
      cmd_out, cmd_err, cmd_status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice", "--validator-command", failing
      )
      expect(cmd_status).to eq(1)
      expect(cmd_out).to eq("")
      expect(cmd_err).to include("cli command failure")

      passing = "#{RbConfig.ruby} -e 'STDIN.read; exit 0'"
      pass_out, _, pass_status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice", "--validator-command", passing
      )
      expect(pass_status).to eq(0)
      expect(pass_out.strip).to eq(einvoice.digest(fixture("ubl-invoice.xml")))
    end

    it "reports CLI usage and input errors" do
      _, err, status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice", "--algorithm", "nope"
      )
      expect(status).to eq(1)
      expect(err).to include("Unsupported digest algorithm")

      _, bad_err, bad_status = run_cli(
        "digest", fixture_path("ubl-invoice.xml"), "--profile", "bogus"
      )
      expect(bad_status).to eq(1)
      expect(bad_err).to include("Unsupported e-invoicing profile")

      Dir.mktmpdir do |dir|
        bad_xml = File.join(dir, "bad.xml")
        File.write(bad_xml, "<Invoice><a></Invoice>")
        _, xml_err, xml_status = run_cli(
          "digest", bad_xml, "--profile", "auto"
        )
        expect(xml_status).to eq(1)
        expect(xml_err).to include("XML Validation Error")

        _, tree_err, tree_status = run_cli(
          "digest", "--tree", dir, "--profile", "auto",
          "--validator-command", "true"
        )
        expect(tree_status).to eq(1)
        expect(tree_err).to include(
          "Validation options are not supported with --tree",
        )

        _, missing_err, missing_status = run_cli(
          "digest", "--tree", File.join(dir, "nope"), "--profile", "auto"
        )
        expect(missing_status).to eq(1)
        expect(missing_err).to include("Directory not found")
      end
    end

    it "leaves the default digest path unchanged without --profile" do
      out, _, status = run_cli(
        "digest", fixture_path("cii-invoice.xml"), "--format", "xml"
      )
      expect(status).to eq(0)
      expect(out.strip).to eq(Canon.digest(fixture("cii-invoice.xml"), :xml))
      expect(out.strip).not_to eq(einvoice.digest(fixture("cii-invoice.xml")))
    end
  end

  describe "canon diff --profile" do
    it "reports equivalent invoices and exits 0" do
      out, err, status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-reformatted.xml"),
        "--format", "xml", "--profile", "ubl-invoice"
      )
      expect(status).to eq(0)
      expect(err).to eq("")
      expect(out).to include("Invoice diff (ubl_invoice): equivalent")
      expect(out).to include("Tolerance: 0")

      cii_out, _, cii_status = run_cli(
        "diff", fixture_path("cii-invoice.xml"),
        fixture_path("cii-invoice-reformatted.xml"),
        "--format", "xml", "--profile", "cii"
      )
      expect(cii_status).to eq(0)
      expect(cii_out).to include("Invoice diff (cii): equivalent")
    end

    it "reports line and totals changes and exits 1" do
      out, _, status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-changed.xml"),
        "--format", "xml", "--profile", "ubl-invoice"
      )
      expect(status).to eq(1)
      expect(out).to include("Invoice diff (ubl_invoice): different")
      expect(out).to include("Lines:")
      expect(out).to include("changed line 1:")
      expect(out).to include('quantity: "2" -> "3"')
      expect(out).to include('amount: "100.00" -> "150.00"')
      expect(out).to include("Totals:")
      expect(out).to include('payable_amount: "166.60" -> "226.10"')

      swap_out, _, swap_status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-line-swap.xml"),
        "--format", "xml", "--profile", "ubl-invoice"
      )
      expect(swap_status).to eq(1)
      expect(swap_out).to include("added line 3")
      expect(swap_out).to include("removed line 2")
    end

    it "applies --tolerance and emits structured --json" do
      out, _, status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-tolerance.xml"),
        "--profile", "ubl-invoice"
      )
      expect(status).to eq(1)
      expect(out).to include('tax_amount: "26.60" -> "26.61"')

      tolerated_out, _, tolerated_status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-tolerance.xml"),
        "--profile", "ubl-invoice", "--tolerance", "0.01"
      )
      expect(tolerated_status).to eq(0)
      expect(tolerated_out).to include("equivalent")
      expect(tolerated_out).to include("Tolerance: 0.01")

      json_out, _, json_status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-changed.xml"),
        "--profile", "ubl-invoice", "--json"
      )
      expect(json_status).to eq(1)
      parsed = Canon::JsonParsing.parse(json_out)
      expect(parsed).to include(
        "equivalent" => false,
        "profile" => "ubl_invoice",
        "tolerance" => "0",
      )
      expect(parsed["diff"]["lines"]["changed"].first["id"]).to eq("1")
      expect(parsed["diff"]["totals"].map { |c| c["field"] })
        .to include("payable_amount")
      expect(parsed).not_to have_key("validation")
    end

    it "reports validator command results alongside the diff" do
      failing = "#{RbConfig.ruby} -e 'STDIN.read; " \
                "STDERR.puts \"diff command failure\"; exit 1'"
      out, _, status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-reformatted.xml"),
        "--format", "xml", "--profile", "ubl-invoice",
        "--validator-command", failing
      )
      expect(status).to eq(1)
      expect(out).to include("Invoice diff (ubl_invoice): equivalent")
      expect(out).to include("first: validation (ubl_invoice): invalid")
      expect(out).to include("second: validation (ubl_invoice): invalid")
      expect(out).to include("diff command failure")

      passing = "#{RbConfig.ruby} -e 'STDIN.read; exit 0'"
      json_out, _, json_status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-reformatted.xml"),
        "--profile", "ubl-invoice", "--json",
        "--validator-command", passing
      )
      expect(json_status).to eq(0)
      parsed = Canon::JsonParsing.parse(json_out)
      expect(parsed["equivalent"]).to be(true)
      expect(parsed["validation"]["first"]["valid"]).to be(true)
      expect(parsed["validation"]["second"]["sources"])
        .to eq(%w[xml command])
    end

    it "reports CLI usage and input errors" do
      _, format_err, format_status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice-changed.xml"),
        "--format", "json", "--profile", "ubl-invoice"
      )
      expect(format_status).to eq(1)
      expect(format_err).to include("--profile diff requires XML input")

      _, cross_err, cross_status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("cii-invoice.xml"), "--profile", "auto"
      )
      expect(cross_status).to eq(1)
      expect(cross_err).to include("Cannot compare ubl_invoice with cii")

      _, tol_err, tol_status = run_cli(
        "diff", fixture_path("ubl-invoice.xml"),
        fixture_path("ubl-invoice.xml"),
        "--profile", "ubl-invoice", "--tolerance", "abc"
      )
      expect(tol_status).to eq(1)
      expect(tol_err).to include("Invalid tolerance")

      Dir.mktmpdir do |dir|
        bad_xml = File.join(dir, "bad.xml")
        File.write(bad_xml, "<Invoice><a></Invoice>")
        _, xml_err, xml_status = run_cli(
          "diff", bad_xml, fixture_path("ubl-invoice.xml"),
          "--profile", "ubl-invoice"
        )
        expect(xml_status).to eq(1)
        expect(xml_err).to include("XML Validation Error")
      end
    end
  end
end
