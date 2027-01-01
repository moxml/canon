# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- OpenAPI versions are named 3.1/3.2

require "spec_helper"

RSpec.describe Canon::Policy do
  let(:fixture_dir) { File.expand_path("../fixtures/einvoice", __dir__) }

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  after do
    %i[policy_spec_main policy_spec_derived policy_spec_base
       policy_spec_registered openapi_compat].each do |name|
      described_class.unregister(name)
    end
  end

  describe "registry" do
    it "registers, fetches, lists and unregisters policies" do
      policy = described_class.new(:policy_spec_main, label: "Main")
      expect(described_class.register(policy)).to eq(policy)
      expect(described_class.registered?(:policy_spec_main)).to be(true)
      expect(described_class.fetch("policy-spec-main")).to eq(policy)
      expect(described_class[:policy_spec_main]).to eq(policy)
      expect(described_class.names).to include(:policy_spec_main)
      expect(described_class.unregister(:policy_spec_main)).to eq(policy)
      expect(described_class.registered?(:policy_spec_main)).to be(false)
    end

    it "registers from a name, block and base policy" do
      described_class.register(:policy_spec_base, label: "Base") do |p|
        p.identity(:id) { |item| item[:id] }
        p.ignore_paths "header/notes"
        p.schema_version(:v1, direction: :both)
      end
      built = described_class.register(:policy_spec_registered,
                                       label: "Built",
                                       base: :policy_spec_base) do |p|
        p.include_paths "totals/*"
      end
      expect(built.label).to eq("Built")
      expect(built.identity_names).to eq([:id])
      expect(built.ignore_patterns).to eq(["header/notes"])
      expect(built.include_patterns).to eq(["totals/*"])
      expect(built.schema_version_names).to eq([:v1])
    end

    it "raises for unknown, duplicate and invalid names" do
      policy = described_class.new(:policy_spec_main)
      described_class.register(policy)
      expect do
        described_class.register(described_class.new(:policy_spec_main))
      end.to raise_error(Canon::Policy::DuplicatePolicyError)
      replacement = described_class.register(
        described_class.new(:policy_spec_main), replace: true
      )
      expect(described_class.fetch(:policy_spec_main)).to eq(replacement)
      expect { described_class.fetch(:missing_policy) }
        .to raise_error(Canon::Policy::UnknownPolicyError)
      expect { described_class.new("  ") }
        .to raise_error(Canon::Policy::InvalidPolicyError)
      expect { described_class.register(nil) }
        .to raise_error(Canon::Policy::InvalidPolicyError)
      expect { described_class.new(:x, base: :missing_policy) }
        .to raise_error(Canon::Policy::UnknownPolicyError)
    end
  end

  describe "identity selectors" do
    it "registers, inspects and applies selectors" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.identity(:line_id) { |line| line[:id] }
      end
      expect(policy.identity_names).to eq([:line_id])
      expect(policy.identity?("line-id")).to be(true)
      expect(policy.select_identity(:line_id, { id: "L-1" })).to eq("L-1")
      identity = policy.identity_definitions.first
      expect(identity.name).to eq(:line_id)
      expect(identity.call({ id: "L-2" })).to eq("L-2")
      expect(identity.to_h).to eq(name: :line_id)
    end

    it "rejects invalid selectors and unknown names" do
      policy = described_class.new(:policy_spec_main)
      expect { policy.identity(:bad, "not callable") }
        .to raise_error(Canon::Policy::InvalidPolicyError)
      expect { policy.identity(nil) { |x| x } }
        .to raise_error(Canon::Policy::InvalidPolicyError)
      expect { policy.select_identity(:missing, {}) }
        .to raise_error(Canon::Policy::UnknownIdentityError)
    end

    it "accepts a Method selector" do
      callable = ->(item) { item[:id].to_s.upcase }
      policy = described_class.new(:policy_spec_main) do |p|
        p.identity(:upper, callable)
      end
      expect(policy.select_identity(:upper, { id: "a" })).to eq("A")
    end
  end

  describe "comparators and tolerances" do
    it "provides exact string and decimal comparators" do
      policy = described_class.new(:policy_spec_main)
      expect(policy.comparator_names).to eq(%i[string decimal])
      expect(policy.comparator?("decimal")).to be(true)
      expect(policy.compare_values(:string, "A", "A")).to be(true)
      expect(policy.compare_values(:string, "A", "a")).to be(false)
      expect(policy.compare_values(:decimal, "1.00", "1.0")).to be(true)
      expect(policy.compare_values(:decimal, "1.0", "1.01")).to be(false)
      expect(policy.compare_values(:decimal, "1.0", "1.01",
                                   tolerance: "0.01")).to be(true)
      expect(policy.compare_values(:decimal, "1.0", "1.011",
                                   tolerance: "0.01")).to be(false)
      expect(policy.compare_values(:decimal, "not-a-number",
                                   "not-a-number")).to be(true)
      expect(policy.compare_values(:decimal, "1", "x")).to be(false)
      expect(policy.compare_values(:decimal, nil, nil)).to be(true)
      expect(policy.compare_values(:decimal, "10.0", "10.00",
                                   tolerance: 0)).to be(true)
      expect(Canon::Policy::Comparator.decimal_string(Rational(3, 2)))
        .to eq("1.5")
      expect(Canon::Policy::Comparator.decimal_string(Rational(2, 1)))
        .to eq("2")
    end

    it "rejects invalid tolerances" do
      policy = described_class.new(:policy_spec_main)
      expect do
        policy.compare_values(:decimal, "1", "2", tolerance: "-0.1")
      end.to raise_error(Canon::Policy::InvalidToleranceError)
      expect do
        policy.compare_values(:decimal, "1", "2", tolerance: "bogus")
      end.to raise_error(Canon::Policy::InvalidToleranceError)
    end

    it "registers custom comparators and rejects invalid ones" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.comparator(:case_insensitive) do |before, after, **_options|
          before.to_s.casecmp?(after.to_s)
        end
      end
      expect(policy.comparator?(:case_insensitive)).to be(true)
      expect(policy.compare_values(:case_insensitive, "ABC", "abc"))
        .to be(true)
      expect(policy.compare_values(:case_insensitive, "ABC", "abd"))
        .to be(false)
      expect { policy.comparator(:bad, Object.new) }
        .to raise_error(Canon::Policy::InvalidComparatorError)
      expect { policy.compare_values(:missing, 1, 1) }
        .to raise_error(Canon::Policy::UnknownComparatorError)
    end
  end

  describe "ignore and include paths" do
    it "matches strings, globs, regexps and procs" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.ignore_paths "header/notes", "line/*/quantity",
                       %r{\Aparty/.+/secret\z}, ->(path) { path.end_with?("/x") }
        p.include_paths "header/*", "line/*/*", "party/*/*"
      end
      expect(policy.ignore_patterns.size).to eq(4)
      expect(policy.include_patterns.size).to eq(3)
      expect(policy.ignored?("header/notes")).to be(true)
      expect(policy.ignored?("line/L-1/quantity")).to be(true)
      expect(policy.ignored?("party/supplier/secret")).to be(true)
      expect(policy.ignored?("header/x")).to be(true)
      expect(policy.ignored?("header/number")).to be(false)
      expect(policy.included?("header/number")).to be(true)
      expect(policy.included?("totals/payable_amount")).to be(false)
      expect(policy.allowed_path?("header/number")).to be(true)
      expect(policy.allowed_path?("header/notes")).to be(false)
      expect(policy.allowed_path?("totals/payable_amount")).to be(false)
    end

    it "includes every non-ignored path when no include paths exist" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.ignore_path("notes")
      end
      expect(policy.included?("anything")).to be(true)
      expect(policy.allowed_path?("notes")).to be(false)
      expect(policy.allowed_path?("header/number")).to be(true)
    end

    it "rejects invalid patterns and paths" do
      policy = described_class.new(:policy_spec_main)
      expect { policy.ignore_paths 42 }
        .to raise_error(Canon::Policy::InvalidPathError)
      expect { policy.ignore_paths "" }
        .to raise_error(Canon::Policy::InvalidPathError)
      expect { policy.allowed_path?(nil) }
        .to raise_error(Canon::Policy::InvalidPathError)
      expect { policy.ignored?("") }
        .to raise_error(Canon::Policy::InvalidPathError)
    end

    it "returns defensive copies of pattern lists" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.ignore_paths "header/notes"
      end
      policy.ignore_patterns << "header/other"
      expect(policy.ignore_patterns).to eq(["header/notes"])
    end
  end

  describe "change classification" do
    it "builds and coerces changes" do
      change = Canon::Policy::Change.new(
        path: "line/1/amount", kind: :changed,
        before: "10.00", after: "12.00", context: { facet: :line }
      )
      expect(change.to_h).to include(path: "line/1/amount", kind: :changed)
      expect(Canon::Policy::Change.coerce(change)).to eq(change)
      from_hash = Canon::Policy::Change.coerce(
        "path" => "totals/payable_amount", "kind" => "changed",
        "before" => "1", "after" => "2"
      )
      expect(from_hash.path).to eq("totals/payable_amount")
      expect(from_hash.context).to eq({})
      expect { Canon::Policy::Change.coerce(Object.new) }
        .to raise_error(Canon::Policy::InvalidChangeError)
      expect { Canon::Policy::Change.new(path: "", kind: :changed) }
        .to raise_error(Canon::Policy::InvalidChangeError)
      expect { Canon::Policy::Change.new(path: "x", kind: nil) }
        .to raise_error(Canon::Policy::InvalidChangeError)
      expect do
        Canon::Policy::Change.new(path: "x", kind: :changed, context: [])
      end.to raise_error(Canon::Policy::InvalidChangeError)
    end

    it "normalizes classification severities and rejects invalid ones" do
      classification = Canon::Policy::ChangeClassification.new(
        label: "removed", severity: "warn", explanation: "gone",
      )
      expect(classification.severity).to eq(:warning)
      expect(classification.to_h).to eq(
        label: "removed", severity: :warning, explanation: "gone",
      )
      expect(Canon::Policy::ChangeClassification.coerce("label").label)
        .to eq("label")
      expect(Canon::Policy::ChangeClassification.coerce({ "label" => "x" }))
        .to eq(Canon::Policy::ChangeClassification.new(label: "x"))
      expect do
        Canon::Policy::ChangeClassification.new(label: "x",
                                                severity: :fatal_unknown)
      end.to raise_error(Canon::Policy::InvalidClassificationError)
      expect { Canon::Policy::ChangeClassification.new(label: "") }
        .to raise_error(Canon::Policy::InvalidClassificationError)
    end

    it "runs hooks in order and uses the first non-nil result" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.classifier do |change|
          next unless change.kind == :removed

          { label: "breaking removal", severity: :error,
            explanation: "removed" }
        end
        p.classifier do |change|
          "schema change" if change.path.start_with?("components/")
        end
        p.classifier do |change|
          if change.kind == :changed
            Canon::Policy::ChangeClassification.new(
              label: "fallback hook", severity: :warning,
            )
          end
        end
        p.set_default_classification(label: "default", severity: :info,
                                     explanation: "default explanation")
      end
      removed = Canon::Policy::Change.new(path: "paths/x", kind: :removed)
      expect(policy.classify(removed).to_h).to eq(
        label: "breaking removal", severity: :error, explanation: "removed",
      )
      schema = Canon::Policy::Change.new(path: "components/schemas/X",
                                         kind: :changed)
      expect(policy.classify(schema).to_h).to eq(
        label: "schema change", severity: :info, explanation: nil,
      )
      changed = Canon::Policy::Change.new(path: "info", kind: :changed)
      expect(policy.classify(changed).label).to eq("fallback hook")
      other = Canon::Policy::Change.new(path: "info", kind: :moved)
      expect(policy.classify(other).label).to eq("default")
    end

    it "computes a default classification and validates hooks" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.classifier { |change| "hooked" if change.path == "a" }
      end
      expect(policy.classify(Canon::Policy::Change.new(path: "b",
                                                       kind: :changed)).to_h)
        .to eq(label: "changed", severity: :info, explanation: nil)
      policy.classifier { |_change| 42 }
      expect do
        policy.classify(Canon::Policy::Change.new(path: "b",
                                                  kind: :changed))
      end
        .to raise_error(Canon::Policy::InvalidClassificationError)
      expect { policy.classifier("not callable") }
        .to raise_error(Canon::Policy::InvalidClassificationError)
    end
  end

  describe "validation-result ingestion" do
    it "ingests SVRL XML and structured Schematron results" do
      policy = described_class.new(:policy_spec_main)
      issues = policy.ingest_validation(
        :svrl, fixture("schematron-failed.svrl.xml"), source: :schematron
      )
      expect(issues.map(&:severity)).to eq(%i[error warning info])
      expect(issues.first.source).to eq(:schematron)
      expect(issues.first.code).to eq("BR-CO-25")
      structured = policy.ingest_validation(
        :svrl,
        {
          failed_asserts: [{ message: "bad", location: "/x",
                             test: "true()" }],
          reports: [{ "text" => "note" }],
        },
      )
      expect(structured.map(&:severity)).to eq(%i[error info])
      expect(structured.first.location).to eq("/x")
      expect(policy.ingest_validation(:svrl, "plain message").first.message)
        .to eq("plain message")
    end

    it "rejects invalid SVRL results" do
      policy = described_class.new(:policy_spec_main)
      expect { policy.ingest_validation(:svrl, "<not-svrl/>") }
        .to raise_error(Canon::Policy::InvalidValidationError)
      expect { policy.ingest_validation(:svrl, "<broken") }
        .to raise_error(Canon::Policy::InvalidValidationError)
      expect { policy.ingest_validation(:svrl, 42) }
        .to raise_error(Canon::Policy::InvalidValidationError)
      expect do
        policy.ingest_validation(:svrl, { unknown_key: 1 })
      end.to raise_error(Canon::Policy::InvalidValidationError)
      expect do
        policy.ingest_validation(:svrl, [{ 42 => "bad" }])
      end.to raise_error(Canon::Policy::InvalidValidationError)
    end

    it "ingests XSD boolean, text, hash and array results" do
      policy = described_class.new(:policy_spec_main)
      expect(policy.ingest_validation(:xsd, true)).to eq([])
      failed = policy.ingest_validation(:xsd, false)
      expect(failed.first.message).to eq("XSD validation failed")
      text = policy.ingest_validation(:xsd, "file.xml:12: error: bad")
      expect(text.first.line).to eq(12)
      hash = policy.ingest_validation(
        :xsd, { "valid" => false, "errors" => ["synthetic xsd error"] }
      )
      expect(hash.first.message).to eq("synthetic xsd error")
      single = policy.ingest_validation(
        :xsd, { message: "single", severity: "warning" }
      )
      expect(single.first.severity).to eq(:warning)
      array = policy.ingest_validation(:xsd, [{ message: "a" }, "b"])
      expect(array.map(&:message)).to eq(%w[a b])
      expect { policy.ingest_validation(:xsd, 42) }
        .to raise_error(Canon::Policy::InvalidValidationError)
      expect { policy.ingest_validation(:xsd, { bogus: true }) }
        .to raise_error(Canon::Policy::InvalidValidationError)
    end

    it "ingests JSON Schema output shapes" do
      policy = described_class.new(:policy_spec_main)
      expect(policy.ingest_validation(:json_schema, true)).to eq([])
      expect(policy.ingest_validation(:json_schema, false).first.to_h)
        .to include(source: :json_schema, severity: :error,
                    message: "JSON Schema validation failed")
      errors = policy.ingest_validation(
        :json_schema,
        {
          valid: false,
          errors: [
            {
              keywordLocation: "#/properties/total/type",
              instanceLocation: "/total",
              error: "is not a number",
            },
            {
              "keywordLocation" => "#/required",
              "instanceLocation" => "/",
              "message" => "missing required field",
              "severity" => "warning",
            },
          ],
        },
      )
      expect(errors.map(&:message)).to eq(
        ["is not a number", "missing required field"],
      )
      expect(errors.first.location).to eq("/total")
      expect(errors.first.test).to eq("#/properties/total/type")
      expect(errors.last.severity).to eq(:warning)
    end

    it "ingests JSON Schema boolean, single, array and invalid shapes" do
      policy = described_class.new(:policy_spec_main)
      valid_hash = policy.ingest_validation(:json_schema, { valid: true })
      expect(valid_hash).to eq([])
      failed_hash = policy.ingest_validation(:json_schema, { valid: false })
      expect(failed_hash.first.message).to eq("JSON Schema validation failed")
      single = policy.ingest_validation(
        :json_schema, { "instanceLocation" => "/x",
                        "keywordLocation" => "#/type" }
      )
      expect(single.first.message).to eq("#/type")
      array = policy.ingest_validation(
        :json_schema, [{ "error" => "one" }, "two"]
      )
      expect(array.map(&:message)).to eq(%w[one two])
      expect(policy.ingest_validation(:json_schema, "plain").first.message)
        .to eq("plain")
      expect { policy.ingest_validation(:json_schema, 42) }
        .to raise_error(Canon::Policy::InvalidValidationError)
      expect do
        policy.ingest_validation(:json_schema, { mystery: 1 })
      end.to raise_error(Canon::Policy::InvalidValidationError)
    end

    it "registers custom ingesters and builds validation reports" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.validation_ingester(:custom) do |result, source|
          [{ source: source, message: result, severity: :info }]
        end
      end
      expect(policy.validation_ingester_names).to eq([:custom])
      custom = policy.ingest_validation(:custom, "hello")
      expect(custom.first.to_h).to include(source: :custom, message: "hello")
      report = policy.validation_report(
        xsd: { valid: true },
        json_schema: { valid: false, errors: ["bad"] },
        svrl: fixture("schematron-pass.svrl.xml"),
      )
      expect(report.policy).to eq(:policy_spec_main)
      expect(report.sources).to eq(%i[xsd json_schema svrl])
      expect(report.valid?).to be(false)
      expect(report.errors.map(&:message)).to eq(["bad"])
      expect(report.exit_code).to eq(1)
      expect(report.to_h).to include(
        policy: :policy_spec_main, valid: false, exit_code: 1,
      )
      expect { policy.ingest_validation(:unknown, 1) }
        .to raise_error(Canon::Policy::UnsupportedValidationFormatError)
      expect { policy.validation_report("not a hash") }
        .to raise_error(Canon::Policy::InvalidValidationError)
      expect { policy.validation_ingester(:bad, 42) }
        .to raise_error(Canon::Policy::InvalidValidationError)
      expect { policy.validation_ingester(:bad) }
        .to raise_error(Canon::Policy::InvalidValidationError)
    end

    it "normalizes and compares issues and reports by value" do
      issue = Canon::Policy::ValidationIssue.new(
        source: :custom, message: "m", severity: "fatal",
      )
      expect(issue.severity).to eq(:error)
      expect(issue.error?).to be(true)
      expect(issue).to eq(Canon::Policy::ValidationIssue.new(
                            source: "custom", message: "m",
                          ))
      report = Canon::Policy::ValidationReport.new(
        policy: :x, sources: [:custom], issues: [issue],
      )
      expect(report.warnings).to eq([])
      expect(report.infos).to eq([])
      expect(report).to eq(Canon::Policy::ValidationReport.new(
                             policy: :x, sources: [:custom], issues: [issue],
                           ))
      expect(report.hash).to eq(Canon::Policy::ValidationReport.new(
        policy: :x, sources: [:custom], issues: [issue],
      ).hash)
    end
  end

  describe "schema versions and direction" do
    it "declares versions and checks allowed directions" do
      policy = described_class.new(:policy_spec_main) do |p|
        p.schema_version(:openapi_31, direction: :both, label: "OpenAPI 3.1")
        p.schema_version(:openapi_32, direction: :target,
                                      label: "OpenAPI 3.2")
      end
      expect(policy.schema_version_names).to eq(%i[openapi_31 openapi_32])
      expect(policy.schema_version?("openapi-31")).to be(true)
      expect(policy.direction_for(:openapi_32)).to eq(:target)
      expect(policy.allowed_direction?(:openapi_32, :target)).to be(true)
      expect(policy.allowed_direction?(:openapi_32, :source)).to be(false)
      expect(policy.allowed_direction?(:openapi_32, :both)).to be(false)
      expect(policy.allowed_direction?(:openapi_31, :source)).to be(true)
      expect(policy.allowed_direction?(:openapi_31, :target)).to be(true)
      expect(policy.allowed_direction?(:openapi_31, :both)).to be(true)
      version = policy.schema_version_for(:openapi_32)
      expect(version.to_h).to eq(
        name: :openapi_32, direction: :target, label: "OpenAPI 3.2",
      )
      expect(version.allows?(:target)).to be(true)
      expect(version.allows?(:source)).to be(false)
      expect(policy.schema_versions.map(&:name))
        .to eq(%i[openapi_31 openapi_32])
    end

    it "rejects invalid versions and directions" do
      policy = described_class.new(:policy_spec_main)
      expect { policy.schema_version(:bad, direction: :sideways) }
        .to raise_error(Canon::Policy::InvalidSchemaVersionError)
      expect { policy.schema_version("") }
        .to raise_error(Canon::Policy::InvalidSchemaVersionError)
      expect { policy.direction_for(:missing) }
        .to raise_error(Canon::Policy::UnknownSchemaVersionError)
      expect { policy.allowed_direction?(:missing, :source) }
        .to raise_error(Canon::Policy::UnknownSchemaVersionError)
      policy.schema_version(:x)
      expect { policy.allowed_direction?(:x, :other) }
        .to raise_error(Canon::Policy::InvalidSchemaVersionError)
    end
  end

  describe "derive and base copying" do
    it "copies configuration and applies overrides independently" do
      base = described_class.new(:policy_spec_base) do |p|
        p.identity(:id) { |item| item[:id] }
        p.comparator(:ci) { |a, b, **_o| a.to_s.casecmp?(b.to_s) }
        p.ignore_paths "header/notes"
        p.classifier { |change| "base:#{change.kind}" }
        p.set_default_classification(label: "base-default", severity: :info)
        p.validation_ingester(:custom) { |result, _source| [result.to_s] }
        p.schema_version(:v1, direction: :both)
      end
      derived = base.derive(:policy_spec_derived, label: "Derived") do |p|
        p.include_paths "totals/*"
        p.schema_version(:v2, direction: :target)
      end
      expect(derived.name).to eq(:policy_spec_derived)
      expect(derived.label).to eq("Derived")
      expect(derived.identity_names).to eq([:id])
      expect(derived.comparator?(:ci)).to be(true)
      expect(derived.ignore_patterns).to eq(["header/notes"])
      expect(derived.include_patterns).to eq(["totals/*"])
      expect(derived.classification_hooks.size).to eq(1)
      expect(derived.default_classification.label).to eq("base-default")
      expect(derived.ingest_validation(:custom, "x").first.message)
        .to eq("x")
      expect(derived.schema_version_names).to eq(%i[v1 v2])
      expect(base.include_patterns).to eq([])
      expect(base.schema_version_names).to eq([:v1])
      expect(derived.to_h).to include(
        name: :policy_spec_derived, label: "Derived",
        identities: [:id], comparators: %i[string decimal ci]
      )
    end

    it "registers a derived policy when requested" do
      base = described_class.new(:policy_spec_base)
      derived = base.derive(:policy_spec_derived, register: true)
      expect(described_class.fetch(:policy_spec_derived)).to eq(derived)
      expect { base.derive(:policy_spec_derived, register: true) }
        .to raise_error(Canon::Policy::DuplicatePolicyError)
    end
  end

  it "demonstrates the OpenAPI compatibility policy example" do
    openapi = described_class.register(
      :openapi_compat, label: "OpenAPI compatibility policy"
    ) do |p|
      p.identity(:operation_id) { |operation| operation[:operationId] }
      p.comparator(:case_insensitive) do |before, after, **_options|
        before.to_s.casecmp?(after.to_s)
      end
      p.ignore_paths "paths/*/x-internal", %r{\Adescription\z}
      p.classifier do |change|
        if change.kind == :removed
          { label: "breaking removal", severity: :error,
            explanation: "A documented element was removed." }
        elsif change.path.start_with?("components/schemas/")
          { label: "schema shape change", severity: :warning,
            explanation: "A component schema changed." }
        end
      end
      p.schema_version(:openapi_31, direction: :both, label: "OpenAPI 3.1")
      p.schema_version(:openapi_32, direction: :target, label: "OpenAPI 3.2")
    end
    expect(openapi.select_identity(:operation_id,
                                   { operationId: "listPets" }))
      .to eq("listPets")
    expect(openapi.compare_values(:case_insensitive, "GET", "get"))
      .to be(true)
    expect(openapi.allowed_path?("paths/~1pets/x-internal")).to be(false)
    expect(openapi.allowed_path?("description")).to be(false)
    expect(openapi.allowed_path?("paths/~1pets/get")).to be(true)
    expect(openapi.classify(Canon::Policy::Change.new(
                              path: "paths/~1pets/delete", kind: :removed,
                            )).to_h).to include(label: "breaking removal", severity: :error)
    expect(openapi.classify(Canon::Policy::Change.new(
                              path: "components/schemas/Pet", kind: :changed,
                            )).severity).to eq(:warning)
    expect(openapi.allowed_direction?(:openapi_32, :target)).to be(true)
    expect(openapi.allowed_direction?(:openapi_32, :source)).to be(false)
    expect(described_class.fetch(:openapi_compat)).to eq(openapi)
  end
end

# rubocop:enable Naming/VariableNumber
