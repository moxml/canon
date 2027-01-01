# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- EN 16931 editions are named 2017/2026

require "spec_helper"

RSpec.describe "Canon::Profiles::Einvoice policy integration" do
  let(:einvoice) { Canon::Profiles::Einvoice }
  let(:fixture_dir) { File.expand_path("../../../fixtures/einvoice", __dir__) }

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  def swap_parties(xml)
    supplier = xml[/<cac:AccountingSupplierParty>.*?<\/cac:AccountingSupplierParty>/m]
    customer = xml[/<cac:AccountingCustomerParty>.*?<\/cac:AccountingCustomerParty>/m]
    supplier_party = supplier[/<cac:Party>.*<\/cac:Party>/m]
    customer_party = customer[/<cac:Party>.*<\/cac:Party>/m]
    xml.sub(supplier_party, "@@PARTY@@")
      .sub(customer_party, supplier_party)
      .sub("@@PARTY@@", customer_party)
  end

  after do
    %i[einvoice_policy_spec_ignore einvoice_policy_spec_totals
       einvoice_policy_spec_decimal einvoice_policy_spec_case
       einvoice_policy_spec_ids einvoice_policy_spec_validation
       einvoice_policy_spec_classifier].each do |name|
      Canon::Policy.unregister(name)
    end
  end

  describe "reference policy" do
    it "registers the :einvoice policy once and exposes its hooks" do
      policy = einvoice.policy
      expect(policy).to be_a(Canon::Policy)
      expect(policy.name).to eq(:einvoice)
      expect(Canon::Policy.registered?(:einvoice)).to be(true)
      expect(Canon::Policy.fetch(:einvoice)).to equal(policy)
      expect(einvoice.policy).to equal(policy)
      expect(policy.identity_names).to eq(%i[line_id party_identity])
      expect(policy.comparator_names).to eq(%i[string decimal])
      expect(policy.schema_version_names).to eq(
        %i[en16931_2017 en16931_2026 facturx xrechnung peppol_bis ksef_fa3],
      )
      expect(policy.comparator_definitions.keys).to eq(%i[string decimal])
    end

    it "exposes identity selectors, schema versions and policy details" do
      policy = einvoice.policy
      identity = policy.select_identity(:line_id, { id: "L-1" })
      expect(identity).to eq("L-1")
      expect(
        policy.select_identity(:party_identity,
                               endpoint_id: "123", name: "Acme"),
      ).to eq([:endpoint_id, "123"])
      expect(policy.select_identity(:party_identity, name: "Acme"))
        .to eq([:name, "Acme"])
      expect(policy.select_identity(:party_identity, {})).to be_nil
      expect(policy.to_h).to include(name: :einvoice, identities: %i[
                                       line_id party_identity
                                     ])
      expect(policy.direction_for(:en16931_2026)).to eq(:both)
      expect(policy.allowed_direction?(:en16931_2017, :source)).to be(true)
      expect(policy.allowed_direction?(:ksef_fa3, :target)).to be(true)
      expect(policy.schema_version_for(:xrechnung).label)
        .to eq("XRechnung 3.0.2")
    end

    it "resolves nil, names and policy objects and rejects other types" do
      ubl = fixture("ubl-invoice.xml")
      changed = fixture("ubl-invoice-changed.xml")
      default = einvoice.compare(ubl, changed)
      expect(einvoice.compare(ubl, changed, policy: :einvoice)).to eq(default)
      expect(einvoice.compare(ubl, changed, policy: "einvoice")).to eq(default)
      expect(einvoice.compare(ubl, changed,
                              policy: einvoice.policy)).to eq(default)
      expect { einvoice.compare(ubl, changed, policy: 42) }
        .to raise_error(Canon::Policy::InvalidPolicyError)
      expect { einvoice.compare(ubl, changed, policy: :missing_policy) }
        .to raise_error(Canon::Policy::UnknownPolicyError)
    end
  end

  describe "identity and comparator hooks" do
    it "uses the policy line_id selector for line alignment" do
      default_keys = Canon::Profiles::Einvoice::Comparison.keyed_lines(
        [{ id: "A" }, { id: "a" }],
      )
      expect(default_keys.keys).to eq(%w[A a])
      custom = einvoice.policy.derive(:einvoice_policy_spec_ids) do |p|
        p.identity(:line_id) { |line| line[:id]&.downcase }
      end
      keys = Canon::Profiles::Einvoice::Comparison.keyed_lines(
        [{ id: "A" }, { id: "a" }, { id: nil }, { id: nil }], custom
      )
      expect(keys.keys).to eq(["a", "a#2", "(line 3)", "(line 4)"])
      expect(Canon::Profiles::Einvoice::Comparison.party_identity(
               { endpoint_id: "X", name: "Acme" },
             )).to eq([:endpoint_id, "X"])
      custom_party = einvoice.policy.derive(:einvoice_policy_spec_ids) do |p|
        p.identity(:party_identity) { |party| [:name, party[:name]] }
      end
      expect(Canon::Profiles::Einvoice::Comparison.party_identity(
               { endpoint_id: "X", name: "Acme" }, custom_party
             )).to eq([:name, "Acme"])
    end

    it "uses the policy comparators for decimal and string fields" do
      ubl = fixture("ubl-invoice.xml")
      changed = fixture("ubl-invoice-changed.xml")
      always_equal = einvoice.policy.derive(:einvoice_policy_spec_decimal) do |p|
        p.comparator(:decimal) { |_before, _after, **_options| true }
      end
      result = einvoice.compare(ubl, changed, policy: always_equal)
      expect(result.equivalent?).to be(true)
      expect(result.differences).to eq([])

      original = fixture("ubl-invoice.xml")
      lower_number = original.sub(
        "<cbc:ID>INV-2027-0001</cbc:ID>",
        "<cbc:ID>inv-2027-0001</cbc:ID>",
      )
      expect(einvoice.compare(original, lower_number).equivalent?)
        .to be(false)
      case_insensitive = einvoice.policy.derive(:einvoice_policy_spec_case) do |p|
        p.comparator(:string) do |before, after, **_options|
          before.to_s.casecmp?(after.to_s)
        end
      end
      expect(einvoice.compare(original, lower_number,
                              policy: case_insensitive).equivalent?)
        .to be(true)
    end
  end

  describe "ignore and include paths" do
    let(:ubl) { fixture("ubl-invoice.xml") }
    let(:changed) { fixture("ubl-invoice-changed.xml") }

    it "ignores matching field paths" do
      custom = einvoice.policy.derive(:einvoice_policy_spec_ignore) do |p|
        p.ignore_paths "line/*/quantity"
      end
      result = einvoice.compare(ubl, changed, policy: custom)
      expect(result.lines_changed.first.changes.map(&:field))
        .to eq([:amount])
      expect(result.totals_changes.map(&:field)).not_to be_empty
    end

    it "restricts comparison to included paths" do
      custom = einvoice.policy.derive(:einvoice_policy_spec_totals) do |p|
        p.include_paths "totals/*"
      end
      result = einvoice.compare(ubl, changed, policy: custom)
      expect(result.header_changes).to eq([])
      expect(result.party_changes).to eq([])
      expect(result.lines_changed).to eq([])
      expect(result.differences.map(&:facet).uniq).to eq([:totals])
      expect(einvoice.equivalent?(ubl, changed, policy: custom)).to be(false)
    end
  end

  describe "change classification" do
    it "classifies line, totals and party-role differences" do
      ubl = fixture("ubl-invoice.xml")
      changed = fixture("ubl-invoice-changed.xml")
      classified = einvoice.compare(ubl, changed).classified_differences
      expect(classified.length).to eq(7)
      by_field = classified.to_h { |item| [item.difference.field, item] }
      expect(by_field[:quantity].classification.to_h).to eq(
        label: "line field changed", severity: :info,
        explanation: "A line item field changed."
      )
      expect(by_field[:amount].classification.to_h).to eq(
        label: "monetary amount changed", severity: :warning,
        explanation: "A line monetary value changed outside the tolerance."
      )
      expect(by_field[:payable_amount].classification.to_h).to eq(
        label: "monetary total changed", severity: :warning,
        explanation: "A monetary total changed outside the tolerance."
      )
      expect(by_field[:quantity].to_h.keys)
        .to eq(%i[difference classification])
      other = einvoice.compare(ubl, changed).classified_differences
      expect(classified).to eq(other)
      expect(classified.first.hash).to eq(other.first.hash)

      swapped = einvoice.compare(ubl, swap_parties(ubl))
      role = swapped.differences.first
      expect(role.to_policy_change.path).to eq("party/supplier/role")
      expect(role.to_policy_change.context).to include(
        facet: :party, key: :supplier, field: :role,
      )
      expect(einvoice.classify(role).to_h).to eq(
        label: "party role swapped", severity: :warning,
        explanation: "Supplier and customer roles were aligned " \
                     "by party identity."
      )
    end

    it "classifies line additions and removals" do
      added = Canon::Policy::Change.new(
        path: "line/3", kind: :added,
        context: { facet: :line, key: "3", field: nil }
      )
      removed = Canon::Policy::Change.new(
        path: "line/4", kind: :removed,
        context: { facet: :line, key: "4", field: nil }
      )
      expect(einvoice.policy.classify(added).to_h).to eq(
        label: "line added", severity: :info,
        explanation: "A line item appears only in the second invoice."
      )
      expect(einvoice.policy.classify(removed).to_h).to eq(
        label: "line removed", severity: :warning,
        explanation: "A line item appears only in the first invoice."
      )
      expect(einvoice.policy.classify(
        Canon::Policy::Change.new(path: "unknown", kind: :changed),
      ).to_h).to eq(
        label: "invoice change", severity: :info,
        explanation: "Unclassified change under the reference profile."
      )
    end

    it "allows a derived policy to replace classification hooks" do
      ubl = fixture("ubl-invoice.xml")
      changed = fixture("ubl-invoice-changed.xml")
      custom = einvoice.policy.derive(:einvoice_policy_spec_classifier) do |p|
        p.clear_classifiers
        p.classifier do |change|
          { label: "custom #{change.kind}", severity: :error,
            explanation: change.path }
        end
      end
      classified = einvoice.compare(ubl, changed,
                                    policy: custom).classified_differences(
                                      policy: custom,
                                    )
      expect(classified.map { |c| c.classification.label }.uniq)
        .to eq(["custom changed"])
      expect(classified.first.classification.severity).to eq(:error)
      expect(classified.first.classification.explanation)
        .to eq("line/1/quantity")
    end
  end

  describe "validation ingestion" do
    let(:ubl) { fixture("ubl-invoice.xml") }
    let(:failed_svrl) { fixture("schematron-failed.svrl.xml") }

    it "delegates SVRL and XSD ingestion through the active policy" do
      report = einvoice.validate(
        ubl, schematron_result: failed_svrl,
             xsd_result: { valid: false, errors: ["xsd bad"] }
      )
      expect(report.sources).to eq(%i[xml schematron xsd])
      expect(report.issues.map(&:source)).to include(:schematron, :xsd)
      expect(report.issues.first.class).to eq(Canon::Policy::ValidationIssue)
      expect(report.valid?).to be(false)
    end

    it "uses a custom policy's validation ingester" do
      custom = einvoice.policy.derive(:einvoice_policy_spec_validation) do |p|
        p.validation_ingester(:svrl) do |_result, source|
          [{ source: source, message: "custom svrl result",
             severity: :warning }]
        end
      end
      report = einvoice.validate(ubl, schematron_result: failed_svrl,
                                      policy: custom)
      expect(report.sources).to eq(%i[xml schematron])
      expect(report.valid?).to be(true)
      expect(report.warnings.map(&:to_h)).to eq(
        [{ source: :schematron, severity: :warning,
           message: "custom svrl result", location: nil, line: nil,
           column: nil, test: nil, code: nil }],
      )
    end

    it "maps malformed SVRL through the policy error to the profile error" do
      expect do
        einvoice.validate(ubl, schematron_result: "<not-svrl/>")
      end.to raise_error(Canon::Profiles::Einvoice::InvalidValidationResultError)
    end
  end

  it "keeps the existing comparison report unchanged" do
    ubl = fixture("ubl-invoice.xml")
    changed = fixture("ubl-invoice-changed.xml")
    result = einvoice.compare(ubl, changed)
    expect(result.to_h.keys)
      .to eq(%i[profile tolerance equivalent header parties lines totals])
    expect(result.differences.first.to_h).to eq(
      facet: :line, kind: :changed, key: "1", field: :quantity,
      before: "2", after: "3"
    )
  end
end

# rubocop:enable Naming/VariableNumber
