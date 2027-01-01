# frozen_string_literal: true

require "spec_helper"

RSpec.describe "policies document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/policies.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:fixture_dir) { File.expand_path("../../fixtures/einvoice", __dir__) }

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  it "exists and cites the policy API tokens" do
    expect(File.exist?(doc_path)).to be(true)
    %w[
      Canon::Policy.new Canon::Policy.register Canon::Policy.fetch
      Canon::Policy.registered? Canon::Policy.names
      Canon::Policy.unregister derive
      identity select_identity identity_names identity_definitions
      comparator compare_values comparator_names
      Canon::Policy::Comparator
      ignore_paths include_paths allowed_path? ignored? included?
      classifier clear_classifiers set_default_classification classify
      Canon::Policy::Change Canon::Policy::ChangeClassification
      Canon::Policy::Identity Canon::Policy::SchemaVersion
      ingest_validation validation_ingester validation_report
      Canon::Policy::ValidationIssue Canon::Policy::ValidationReport
      schema_version direction_for allowed_direction? schema_versions
      Canon::Profiles::Einvoice.policy
      Canon::Profiles::Einvoice::PolicyDefinition
      Canon::Profiles::Einvoice.compare
      Canon::Profiles::Einvoice.equivalent?
      Canon::Profiles::Einvoice.validate
      Canon::Profiles::Einvoice.classify
      classified_differences ClassifiedDifference
      to_h call(item) allows?(direction)
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites built-in names, severities and directions" do
    %w[
      :string :decimal :svrl :xsd :json_schema
      :source :target :both :info :warning :error
    ].each do |token|
      expect(doc).to include(token)
    end
    %w[
      UnknownPolicyError DuplicatePolicyError InvalidPolicyError
      UnknownIdentityError UnknownComparatorError InvalidComparatorError
      InvalidToleranceError InvalidPathError InvalidChangeError
      InvalidClassificationError UnknownSchemaVersionError
      InvalidSchemaVersionError InvalidValidationError
      UnsupportedValidationFormatError
    ].each do |error_name|
      expect(doc).to include(error_name)
      expect(Canon::Policy.const_defined?(error_name)).to be(true)
    end
  end

  it "cites the boundary and the no-tax-law-rule-engine statement" do
    expect(doc).to include("schema-level")
    expect(doc).to include("Domain rules")
    expect(doc).to include("tax-law")
    expect(doc).to include("OpenAPI compatibility policy")
    expect(doc).to include("spec/canon/policy_spec.rb")
    expect(doc).to include("spec/canon/profiles/einvoice/policy_spec.rb")
  end

  it "exercises the documented ingestion, classification and direction API" do
    policy = Canon::Policy.new(:doc_policy_spec) do |p|
      p.identity(:line_id) { |line| line[:id] }
      p.ignore_paths "header/notes"
      p.classifier do |change|
        { label: "doc removal", severity: :error } if change.kind == :removed
      end
      p.schema_version(:v1, direction: :both)
      p.schema_version(:v2, direction: :target)
    end
    expect(policy.select_identity(:line_id, id: "L-1")).to eq("L-1")
    expect(policy.allowed_path?("header/notes")).to be(false)
    expect(policy.compare_values(:decimal, "1.00", "1.0")).to be(true)
    expect(policy.classify(Canon::Policy::Change.new(path: "x",
                                                     kind: :removed)).to_h)
      .to eq(label: "doc removal", severity: :error, explanation: nil)
    expect(policy.direction_for(:v2)).to eq(:target)
    expect(policy.allowed_direction?(:v2, :target)).to be(true)
    expect(policy.allowed_direction?(:v2, :source)).to be(false)

    svrl = policy.ingest_validation(
      :svrl, fixture("schematron-failed.svrl.xml"), source: :schematron
    )
    expect(svrl.map(&:severity)).to eq(%i[error warning info])
    report = policy.validation_report(
      xsd: { valid: true },
      json_schema: { valid: false,
                     errors: [{ keywordLocation: "#/type",
                                instanceLocation: "/x",
                                error: "is not a number" }] },
    )
    expect(report.sources).to eq(%i[xsd json_schema])
    expect(report.valid?).to be(false)
    expect(report.issues.first.location).to eq("/x")
  ensure
    Canon::Policy.unregister(:doc_policy_spec)
  end
end
