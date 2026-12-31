# frozen_string_literal: true

require "spec_helper"
require "rbconfig"
require "tmpdir"

RSpec.describe Canon::Profiles::Einvoice::Validation do
  let(:einvoice) { Canon::Profiles::Einvoice }
  let(:fixture_dir) { File.expand_path("../../../fixtures/einvoice", __dir__) }
  let(:ubl) { File.read(File.join(fixture_dir, "ubl-invoice.xml")) }
  let(:svrl_failed) do
    File.read(File.join(fixture_dir, "schematron-failed.svrl.xml"))
  end
  let(:svrl_pass) do
    File.read(File.join(fixture_dir, "schematron-pass.svrl.xml"))
  end

  def fixture_path(name)
    File.join(fixture_dir, name)
  end

  def ruby_command(script, *args)
    [RbConfig.ruby, "-e", script, *args]
  end

  describe "baseline report" do
    it "validates well-formedness with no external hooks" do
      report = einvoice.validate(ubl)
      expect(report.profile).to eq(:ubl_invoice)
      expect(report.sources).to eq([:xml])
      expect(report.issues).to eq([])
      expect(report.valid?).to be(true)
      expect(report.exit_code).to eq(0)
      expect(report.errors).to eq([])
      expect(report.warnings).to eq([])
      expect(report.infos).to eq([])
      expect(report.to_h).to eq(
        profile: :ubl_invoice, valid: true, exit_code: 0, sources: [:xml],
        issues: []
      )
    end

    it "reports malformed XML as a well-formedness error instead of raising" do
      report = einvoice.validate("<Invoice><a></Invoice>")
      expect(report.profile).to be_nil
      expect(report.valid?).to be(false)
      expect(report.exit_code).to eq(1)
      expect(report.sources).to eq([:xml])
      issue = report.issues.first
      expect(issue.source).to eq(:xml)
      expect(issue.severity).to eq(:error)
      expect(issue.message).to include("XML Validation Error")
      expect(issue.line).to eq(1)
      expect([Integer, NilClass]).to include(issue.column.class)
    end

    it "still ingests external results when the XML is malformed" do
      report = einvoice.validate(
        "<Invoice><a></Invoice>",
        xsd_result: { "valid" => false, "errors" => ["synthetic xsd error"] },
      )
      expect(report.sources).to eq(%i[xml xsd])
      expect(report.issues.map(&:source)).to eq(%i[xml xsd])
      expect(report.issues.last.message).to eq("synthetic xsd error")
    end

    it "accepts an already parsed Document" do
      doc = einvoice.document(ubl)
      report = einvoice.validate(doc, xsd_result: true)
      expect(report.profile).to eq(:ubl_invoice)
      expect(report.valid?).to be(true)
      expect(report.sources).to eq(%i[xml xsd])
    end
  end

  describe "Schematron SVRL ingestion" do
    it "ingests failed-assert and successful-report severities" do
      report = einvoice.validate(ubl, schematron_result: svrl_failed)
      expect(report.profile).to eq(:ubl_invoice)
      expect(report.sources).to eq(%i[xml schematron])
      expect(report.valid?).to be(false)
      expect(report.exit_code).to eq(1)
      expect(report.errors.length).to eq(1)
      expect(report.warnings.length).to eq(1)
      expect(report.infos.length).to eq(1)
      expect(report.issues.map(&:to_h)).to eq(
        [
          {
            source: :schematron, severity: :error,
            message: "Amount due for payment (BT-115) must be present.",
            location: "/*:Invoice[1]",
            line: nil, column: nil,
            test: "exists(cac:LegalMonetaryTotal/cbc:PayableAmount)",
            code: "BR-CO-25"
          },
          {
            source: :schematron, severity: :warning,
            message: "Invoice number must not be empty.",
            location: "/*:Invoice[1]/*:ID[1]",
            line: nil, column: nil,
            test: "normalize-space(cbc:ID) != ''",
            code: "SYN-001"
          },
          {
            source: :schematron, severity: :info,
            message: "Synthetic informational report.",
            location: "/*:Invoice[1]",
            line: nil, column: nil,
            test: "true()",
            code: "SYN-INFO"
          },
        ],
      )
    end

    it "accepts a clean SVRL result" do
      report = einvoice.validate(ubl, schematron_result: svrl_pass)
      expect(report.valid?).to be(true)
      expect(report.sources).to eq(%i[xml schematron])
      expect(report.issues).to eq([])
    end

    it "uses attribute fallbacks and default severities in SVRL" do
      svrl = <<~XML
        <svrl:schematron-output xmlns:svrl="http://purl.oclc.org/dsdl/svrl">
          <svrl:failed-assert test="cbc:ID = 'X'" location="/*:Invoice[1]"/>
          <svrl:successful-report location="/*:Invoice[1]">
            <svrl:text>positive notice</svrl:text>
          </svrl:successful-report>
        </svrl:schematron-output>
      XML
      report = einvoice.validate(ubl, schematron_result: svrl)
      expect(report.issues.map(&:severity)).to eq(%i[error info])
      expect(report.issues.first.message).to eq("cbc:ID = 'X'")
      expect(report.issues.last.message).to eq("positive notice")
    end

    it "ingests structured hash results with symbol or string keys" do
      result = {
        "failed_asserts" => [
          { "message" => "assert failed", "location" => "/x",
            "test" => "a = b", "severity" => "fatal", "id" => "R-1" },
        ],
        "reports" => [
          { text: "informational note", location: "/y" },
        ],
      }
      report = einvoice.validate(ubl, schematron_result: result)
      expect(report.issues.map(&:severity)).to eq(%i[error info])
      expect(report.issues.first.to_h).to include(
        source: :schematron, message: "assert failed", location: "/x",
        test: "a = b", code: "R-1"
      )
      expect(report.issues.last.message).to eq("informational note")
    end

    it "ingests issue lists, single hashes and plain messages" do
      report = einvoice.validate(
        ubl,
        schematron_result: {
          "issues" => [
            "plain issue",
            { message: "hash issue", line: 7, column: 3 },
          ],
        },
      )
      expect(report.issues.map(&:message))
        .to eq(["plain issue", "hash issue"])
      expect(report.issues.last.line).to eq(7)
      expect(report.issues.last.column).to eq(3)

      single = einvoice.validate(ubl, schematron_result: {
                                   message: "single issue",
                                 })
      expect(single.issues.first.message).to eq("single issue")

      plain = einvoice.validate(ubl, schematron_result: "tool failed")
      expect(plain.issues.first.message).to eq("tool failed")

      array = einvoice.validate(ubl, schematron_result: ["one", "two"])
      expect(array.issues.map(&:message)).to eq(%w[one two])
    end

    it "raises on malformed or non-SVRL XML results" do
      expect do
        einvoice.validate(ubl, schematron_result: "<svrl:unclosed")
      end.to raise_error(
        Canon::Profiles::Einvoice::InvalidValidationResultError,
        /Invalid Schematron SVRL result/,
      )
      expect do
        einvoice.validate(ubl, schematron_result: "<foo/>")
      end.to raise_error(
        Canon::Profiles::Einvoice::InvalidValidationResultError,
        /not SVRL/,
      )
      expect do
        einvoice.validate(ubl, schematron_result: 42)
      end.to raise_error(
        Canon::Profiles::Einvoice::InvalidValidationResultError,
      )
    end
  end

  describe "XSD result ingestion" do
    it "ingests boolean and valid-hash results" do
      expect(einvoice.validate(ubl, xsd_result: true).valid?).to be(true)
      expect(einvoice.validate(ubl, xsd_result: { "valid" => true }).issues)
        .to eq([])
      generic = einvoice.validate(ubl, xsd_result: false)
      expect(generic.valid?).to be(false)
      expect(generic.issues.first.to_h).to include(
        source: :xsd, severity: :error, message: "XSD validation failed",
      )
      invalid_hash = einvoice.validate(ubl, xsd_result: { valid: false })
      expect(invalid_hash.issues.first.message).to eq("XSD validation failed")
      expect(einvoice.validate(ubl, xsd_result: {}).issues).to eq([])
    end

    it "ingests structured error hashes with string keys" do
      parsed = Canon::JsonParsing.parse(File.read(fixture_path("xsd-errors.json")))
      report = einvoice.validate(ubl, xsd_result: parsed)
      expect(report.sources).to eq(%i[xml xsd])
      expect(report.valid?).to be(false)
      expect(report.errors.length).to eq(2)
      expect(report.errors.map(&:line)).to eq([12, 14])
      expect(report.errors.first.message)
        .to include("Element 'Invoice': Missing child element(s)")
      expect(report.errors.first.source).to eq(:xsd)
    end

    it "ingests xmllint-style error text and arrays of issues" do
      text = File.read(fixture_path("xsd-errors.txt"))
      report = einvoice.validate(ubl, xsd_result: text)
      expect(report.errors.length).to eq(2)
      expect(report.errors.map(&:line)).to eq([12, 14])
      expect(report.errors.first.message)
        .to include("Schemas validity error")
      expect(einvoice.validate(ubl, xsd_result: "  \n ").issues).to eq([])

      array = einvoice.validate(
        ubl,
        xsd_result: ["plain xsd error",
                     { message: "structured", line: 3 }],
      )
      expect(array.errors.map(&:message)).to eq(%w[plain\ xsd\ error structured])
      expect(array.errors.last.line).to eq(3)
    end

    it "raises on unsupported XSD result shapes" do
      expect { einvoice.validate(ubl, xsd_result: 42) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /Unsupported XSD result/,
        )
      expect { einvoice.validate(ubl, xsd_result: { bogus: true }) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /Unsupported XSD result hash keys/,
        )
    end
  end

  describe "validator callables" do
    it "passes the parsed Document and ingests structured issues" do
      seen = nil
      report = einvoice.validate(
        ubl,
        validators: [
          lambda do |document|
            seen = document
            [
              { severity: "warning", message: "custom warning",
                location: "/custom" },
              "custom string issue",
            ]
          end,
          ->(_document) {},
        ],
      )
      expect(seen).to be_a(Canon::Profiles::Einvoice::Document)
      expect(seen.profile).to eq(:ubl_invoice)
      expect(seen.facets[:header][:number]).to eq("INV-2027-0001")
      expect(report.sources).to eq(%i[xml custom])
      expect(report.valid?).to be(false)
      expect(report.warnings.length).to eq(1)
      expect(report.warnings.first.to_h).to include(
        source: :custom, severity: :warning, message: "custom warning",
        location: "/custom"
      )
      expect(report.errors.length).to eq(1)
      expect(report.errors.first.message).to eq("custom string issue")
      expect(report.exit_code).to eq(1)
    end

    it "ingests every supported return shape" do
      issue = Canon::Profiles::Einvoice::ValidationIssue.new(
        source: :custom, severity: :info, message: "ready-made issue",
      )
      expect(einvoice.validate(ubl, validators: [->(_) { true }]).issues)
        .to eq([])
      expect(einvoice.validate(ubl, validators: [->(_) { [] }]).issues)
        .to eq([])
      false_report = einvoice.validate(ubl, validators: [->(_) { false }])
      expect(false_report.errors.first.message)
        .to eq("validator returned false")
      hash_report = einvoice.validate(
        ubl,
        validators: [lambda do |_doc|
          { valid: false,
            errors: [{ message: "nested error", source: "audit",
                       severity: "info" }] }
        end],
      )
      expect(hash_report.infos.first.to_h).to include(
        source: :audit, message: "nested error",
      )
      issue_report = einvoice.validate(ubl, validators: [->(_) { issue }])
      expect(issue_report.infos).to eq([issue])
      single_report = einvoice.validate(
        ubl, validators: [->(_) { { message: "single custom" } }]
      )
      expect(single_report.errors.first.message).to eq("single custom")
    end

    it "raises on invalid validator callables and return values" do
      expect { einvoice.validate(ubl, validators: ["not callable"]) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /must be a callable/,
        )
      expect { einvoice.validate(ubl, validators: [->(_) { 42 }]) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /Unsupported validator result/,
        )
      expect { einvoice.validate(ubl, validators: [->(_) { { bogus: 1 } }]) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /Unsupported validator result hash keys/,
        )
    end
  end

  describe "validator commands" do
    it "runs a passing command with the XML on stdin" do
      command = ruby_command(<<~RUBY, fixture_path("schematron-pass.svrl.xml"))
        xml = STDIN.read
        abort("missing stdin") unless xml.include?("INV-2027-0001")
        print File.read(ARGV[0])
      RUBY
      report = einvoice.validate(ubl, command: command)
      expect(report.sources).to eq(%i[xml command])
      expect(report.valid?).to be(true)
      expect(report.issues).to eq([])
      string_report = einvoice.validate(
        ubl, command: "#{RbConfig.ruby} -e 'STDIN.read; exit 0'"
      )
      expect(string_report.valid?).to be(true)
    end

    it "ingests SVRL emitted by a validator command" do
      command = ruby_command(<<~RUBY, fixture_path("schematron-failed.svrl.xml"))
        STDIN.read
        print File.read(ARGV[0])
      RUBY
      report = einvoice.validate(ubl, command: command)
      expect(report.valid?).to be(false)
      expect(report.sources).to eq(%i[xml command])
      expect(report.issues.map(&:source).uniq).to eq([:command])
      expect(report.issues.map(&:severity)).to eq(%i[error warning info])
      expect(report.errors.first.message)
        .to eq("Amount due for payment (BT-115) must be present.")
    end

    it "reports non-zero exits from stderr/stdout lines" do
      failing = ruby_command(
        "STDIN.read; STDERR.puts 'synthetic command failure'; exit 2",
      )
      report = einvoice.validate(ubl, command: failing)
      expect(report.valid?).to be(false)
      expect(report.errors.map(&:to_h)).to eq(
        [
          { source: :command, severity: :error,
            message: "synthetic command failure", location: nil, line: nil,
            column: nil, test: nil, code: nil },
        ],
      )
      silent = ruby_command("STDIN.read; exit 3")
      silent_report = einvoice.validate(ubl, command: silent)
      expect(silent_report.errors.first.message)
        .to eq("validator command failed with exit status 3")
      failing_svrl = ruby_command(
        "STDIN.read; STDERR.puts 'extra detail'; " \
        "print File.read(ARGV[0]); exit 1",
        fixture_path("schematron-pass.svrl.xml"),
      )
      svrl_report = einvoice.validate(ubl, command: failing_svrl)
      expect(svrl_report.valid?).to be(false)
      expect(svrl_report.errors.map(&:message)).to eq(["extra detail"])
    end

    it "raises on unstartable, empty or callable commands" do
      expect { einvoice.validate(ubl, command: ["/nonexistent/validator"]) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /could not be started/,
        )
      expect { einvoice.validate(ubl, command: []) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /empty/,
        )
      expect { einvoice.validate(ubl, command: ->(_) { [] }) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /validators:/,
        )
      expect { einvoice.validate(ubl, command: 42) }
        .to raise_error(
          Canon::Profiles::Einvoice::InvalidValidationResultError,
          /Unsupported validator command/,
        )
    end
  end

  describe "combined hooks and report types" do
    it "runs every source in order and aggregates issues in order" do
      passing_command = ruby_command("STDIN.read; exit 0")
      clean = einvoice.validate(
        ubl,
        schematron_result: svrl_pass,
        xsd_result: { "valid" => true },
        validators: [->(_) { [] }],
        command: passing_command,
      )
      expect(clean.sources).to eq(%i[xml schematron xsd custom command])
      expect(clean.valid?).to be(true)

      failing_command = ruby_command(
        "STDIN.read; STDERR.puts 'command issue'; exit 1",
      )
      combined = einvoice.validate(
        ubl,
        schematron_result: {
          failed_asserts: [{ message: "schematron issue" }],
        },
        xsd_result: { valid: false, errors: ["xsd issue"] },
        validators: [->(_) { ["custom issue"] }],
        command: failing_command,
      )
      expect(combined.sources).to eq(%i[xml schematron xsd custom command])
      expect(combined.issues.map(&:message)).to eq(
        ["schematron issue", "xsd issue", "custom issue", "command issue"],
      )
      expect(combined.valid?).to be(false)
      expect(combined.exit_code).to eq(1)
    end

    it "does not run callables when the XML is malformed" do
      called = false
      report = einvoice.validate(
        "<Invoice><a></Invoice>",
        validators: [lambda do |_doc|
          called = true
          []
        end],
      )
      expect(called).to be(false)
      expect(report.sources).to eq(%i[xml custom])
      expect(report.issues.map(&:source)).to eq([:xml])
    end

    it "normalizes severity spellings" do
      issue_class = Canon::Profiles::Einvoice::ValidationIssue
      expect(issue_class.normalize_severity("fatal")).to eq(:error)
      expect(issue_class.normalize_severity("fatal-error")).to eq(:error)
      expect(issue_class.normalize_severity("warn")).to eq(:warning)
      expect(issue_class.normalize_severity("information")).to eq(:info)
      expect(issue_class.normalize_severity(:info)).to eq(:info)
      expect(issue_class.normalize_severity(nil)).to eq(:error)
      expect(issue_class.normalize_severity("unknown")).to eq(:error)
      expect(issue_class.normalize_severity("unknown", default: :warning))
        .to eq(:warning)
      warning_report = einvoice.validate(
        ubl,
        schematron_result: {
          failed_asserts: [{ severity: "warning", message: "warn only" }],
        },
      )
      expect(warning_report.valid?).to be(true)
      expect(warning_report.exit_code).to eq(0)
      expect(warning_report.warnings.length).to eq(1)
    end

    it "value-compares issues and reports" do
      issue_class = Canon::Profiles::Einvoice::ValidationIssue
      first = issue_class.new(source: :xml, severity: :error, message: "m",
                              line: 1)
      second = issue_class.new(source: :xml, severity: :error, message: "m",
                               line: 1)
      expect(first).to eq(second)
      expect(first.hash).to eq(second.hash)
      expect(first.to_h).to eq(
        source: :xml, severity: :error, message: "m", location: nil,
        line: 1, column: nil, test: nil, code: nil
      )
      report = einvoice.validate(ubl)
      expect(report).to eq(einvoice.validate(ubl))
      expect(report.hash).to eq(einvoice.validate(ubl).hash)
    end
  end
end
