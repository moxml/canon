# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Profiles::Einvoice::Comparison do
  let(:einvoice) { Canon::Profiles::Einvoice }
  let(:fixture_dir) { File.expand_path("../../../fixtures/einvoice", __dir__) }
  let(:ubl) { fixture("ubl-invoice.xml") }
  let(:cii) { fixture("cii-invoice.xml") }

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

  def reorder_invoice_lines(xml)
    line1 = xml[/  <cac:InvoiceLine>\n    <cbc:ID>1<\/cbc:ID>.*?<\/cac:InvoiceLine>/m]
    line2 = xml[/  <cac:InvoiceLine>\n    <cbc:ID>2<\/cbc:ID>.*?<\/cac:InvoiceLine>/m]
    xml.sub(line1, "@@LINE@@").sub(line2, line1).sub("@@LINE@@", line2)
  end

  describe ".compare" do
    it "reports equivalent for formatting/prefix/order-only variants" do
      [["ubl-invoice-reformatted.xml"],
       ["cii-invoice-reformatted.xml"]].each do |(name)|
        base = name.start_with?("ubl") ? ubl : cii
        result = einvoice.compare(base, fixture(name))
        expect(result.equivalent?).to be(true)
        expect(result.differences).to eq([])
        expect(result.header_changes).to eq([])
        expect(result.party_changes).to eq([])
        expect(result.lines_added).to eq([])
        expect(result.lines_removed).to eq([])
        expect(result.lines_changed).to eq([])
        expect(result.totals_changes).to eq([])
      end
      expect(einvoice.equivalent?(ubl, fixture("ubl-invoice-reformatted.xml")))
        .to be(true)
    end

    it "reports line-item and totals changes for UBL" do
      result = einvoice.compare(ubl, fixture("ubl-invoice-changed.xml"))
      expect(result.equivalent?).to be(false)
      expect(result.profile).to eq(:ubl_invoice)
      expect(result.header_changes).to eq([])
      expect(result.party_changes).to eq([])
      expect(result.lines_added).to eq([])
      expect(result.lines_removed).to eq([])
      expect(result.lines_changed.length).to eq(1)
      line_change = result.lines_changed.first
      expect(line_change.id).to eq("1")
      expect(line_change.changes.map(&:to_h)).to eq(
        [
          { field: :quantity, before: "2", after: "3" },
          { field: :amount, before: "100.00", after: "150.00" },
        ],
      )
      expect(result.totals_changes.map(&:field)).to eq(
        %i[line_extension_amount tax_exclusive_amount
           tax_inclusive_amount payable_amount tax_amount],
      )
      expect(result.totals_changes.first.to_h).to eq(
        field: :line_extension_amount, before: "140.00", after: "190.00",
      )
    end

    it "reports line-item and totals changes for CII" do
      changed = fixture("cii-invoice-changed.xml")
      result = einvoice.compare(cii, changed)
      expect(result.equivalent?).to be(false)
      expect(result.profile).to eq(:cii)
      expect(result.lines_changed.length).to eq(1)
      expect(result.lines_changed.first.id).to eq("1")
      expect(result.lines_changed.first.changes.map(&:field))
        .to eq(%i[quantity amount])
      expect(result.totals_changes.map(&:field)).to eq(
        %i[line_extension_amount tax_exclusive_amount
           tax_inclusive_amount payable_amount tax_amount],
      )
    end

    it "reports added and removed lines with snapshots" do
      result = einvoice.compare(ubl, fixture("ubl-invoice-line-swap.xml"))
      expect(result.equivalent?).to be(false)
      expect(result.lines_added.length).to eq(1)
      added = result.lines_added.first
      expect(added.id).to eq("3")
      expect(added[:item_name]).to eq("Freight")
      expect(added[:seller_item_id]).to eq("F-3")
      expect(added[:amount]).to eq("10.00")
      expect(added.to_h).to include(
        id: "3",
        fields: include(quantity: "1", amount: "10.00",
                        item_name: "Freight", price: "10.00"),
      )
      expect(result.lines_removed.length).to eq(1)
      removed = result.lines_removed.first
      expect(removed.id).to eq("2")
      expect(removed[:item_name]).to eq("Installation")
      expect(result.lines_changed).to eq([])
      line_differences = result.differences.select do |difference|
        difference.facet == :line
      end
      expect(line_differences.map(&:kind)).to eq(%i[added removed])
      expect(line_differences.map(&:message))
        .to eq(["line 3 added", "line 2 removed"])
      expect(line_differences.first.line).to eq(added)
    end

    it "applies monetary tolerance to totals" do
      delta = fixture("ubl-invoice-tolerance.xml")
      exact = einvoice.compare(ubl, delta)
      expect(exact.equivalent?).to be(false)
      expect(exact.totals_changes.map(&:field)).to eq(
        %i[tax_inclusive_amount payable_amount tax_amount],
      )
      expect(exact.tolerance_string).to eq("0")

      tolerated = einvoice.compare(ubl, delta, tolerance: 0.01)
      expect(tolerated.equivalent?).to be(true)
      expect(tolerated.tolerance).to eq(Rational(1, 100))
      expect(tolerated.tolerance_string).to eq("0.01")
      expect(tolerated.to_h[:tolerance]).to eq("0.01")
      expect(einvoice.compare(ubl, delta, tolerance: "0.01").equivalent?)
        .to be(true)
      expect(einvoice.compare(ubl, delta, tolerance: "0.005").equivalent?)
        .to be(false)
    end

    it "applies monetary tolerance to line amounts and prices" do
      delta = ubl
        .sub('<cbc:LineExtensionAmount currencyID="EUR">100.00' \
             "</cbc:LineExtensionAmount>",
             '<cbc:LineExtensionAmount currencyID="EUR">100.01' \
             "</cbc:LineExtensionAmount>")
        .sub('<cbc:PriceAmount currencyID="EUR">50.00</cbc:PriceAmount>',
             '<cbc:PriceAmount currencyID="EUR">50.01</cbc:PriceAmount>')
      exact = einvoice.compare(ubl, delta)
      expect(exact.lines_changed.first.changes.map(&:field))
        .to eq(%i[amount price])
      expect(einvoice.compare(ubl, delta, tolerance: 0.01).equivalent?)
        .to be(true)
    end

    it "compares numeric line fields exactly, without tolerance" do
      quantity = ubl.sub(
        '<cbc:InvoicedQuantity unitCode="EA">2</cbc:InvoicedQuantity>',
        '<cbc:InvoicedQuantity unitCode="EA">2.5</cbc:InvoicedQuantity>',
      )
      result = einvoice.compare(ubl, quantity, tolerance: 10)
      expect(result.equivalent?).to be(false)
      expect(result.lines_changed.first.changes.map(&:to_h)).to eq(
        [{ field: :quantity, before: "2", after: "2.5" }],
      )
      expect(einvoice.compare(ubl, quantity, tolerance: 0.01).equivalent?)
        .to be(false)
    end

    it "treats differently formatted equal numbers as equal" do
      reformatted = ubl
        .sub('<cbc:InvoicedQuantity unitCode="EA">2</cbc:InvoicedQuantity>',
             '<cbc:InvoicedQuantity unitCode="EA">2.0</cbc:InvoicedQuantity>')
        .sub("<cbc:Percent>19</cbc:Percent>",
             "<cbc:Percent>19.00</cbc:Percent>")
        .gsub(">140.00<", ">140.0<")
      expect(einvoice.compare(ubl, reformatted).equivalent?).to be(true)
    end

    it "reports header changes including notes arrays" do
      changed = ubl
        .sub("<cbc:ID>INV-2027-0001</cbc:ID>",
             "<cbc:ID>INV-2027-0002</cbc:ID>")
        .sub("<cbc:IssueDate>2027-01-15</cbc:IssueDate>",
             "<cbc:IssueDate>2027-01-16</cbc:IssueDate>")
        .sub("<cbc:Note>Synthetic test invoice.</cbc:Note>",
             "<cbc:Note>Revised synthetic test invoice.</cbc:Note>")
      result = einvoice.compare(ubl, changed)
      expect(result.header_changes.map(&:field))
        .to eq(%i[number issue_date notes])
      expect(result.header_changes.map(&:to_h)).to eq(
        [
          { field: :number, before: "INV-2027-0001",
            after: "INV-2027-0002" },
          { field: :issue_date, before: "2027-01-15",
            after: "2027-01-16" },
          { field: :notes, before: ["Synthetic test invoice."],
            after: ["Revised synthetic test invoice."] },
        ],
      )
      header_diffs = result.differences.select do |difference|
        difference.facet == :header
      end
      expect(header_diffs.map(&:field)).to eq(%i[number issue_date notes])
      expect(header_diffs.first.message)
        .to eq('header number changed from "INV-2027-0001" to "INV-2027-0002"')
    end

    it "reports party field changes keyed by role and identity" do
      renamed = ubl.sub("<cbc:RegistrationName>Buyer Example AG" \
                        "</cbc:RegistrationName>",
                        "<cbc:RegistrationName>Buyer Example Ltd" \
                        "</cbc:RegistrationName>")
      result = einvoice.compare(ubl, renamed)
      expect(result.party_changes.length).to eq(1)
      change = result.party_changes.first
      expect(change.role).to eq(:customer)
      expect(change.party_id).to eq("4000001999999")
      expect(change.changes.map(&:to_h)).to eq(
        [{ field: :name, before: "Buyer Example AG",
           after: "Buyer Example Ltd" }],
      )
      scheme = ubl.sub('schemeID="0088"', 'schemeID="0184"')
      supplier_change = einvoice.compare(ubl, scheme).party_changes.first
      expect(supplier_change.role).to eq(:supplier)
      expect(supplier_change.changes.map(&:to_h)).to eq(
        [{ field: :endpoint_scheme, before: "0088", after: "0184" }],
      )
      cii_renamed = cii.sub("<ram:Name>Buyer Example AG</ram:Name>",
                            "<ram:Name>Buyer Example SE</ram:Name>")
      cii_change = einvoice.compare(cii, cii_renamed).party_changes.first
      expect(cii_change.role).to eq(:customer)
      expect(cii_change.party_id).to eq("4000001999999")
      expect(cii_change.changes.first.to_h)
        .to eq(field: :name, before: "Buyer Example AG",
               after: "Buyer Example SE")
    end

    it "aligns swapped supplier and customer roles by party identity" do
      result = einvoice.compare(ubl, swap_parties(ubl))
      expect(result.equivalent?).to be(false)
      expect(result.party_changes.map(&:role)).to eq(%i[supplier customer])
      expect(result.party_changes.map(&:party_id))
        .to eq(%w[4000001123452 4000001999999])
      supplier_change = result.party_changes.first
      expect(supplier_change.changes.map(&:to_h)).to eq(
        [{ field: :role, before: "supplier", after: "customer" }],
      )
      customer_change = result.party_changes.last
      expect(customer_change.changes.map(&:to_h)).to eq(
        [{ field: :role, before: "customer", after: "supplier" }],
      )
    end

    it "ignores element and line order but keeps keyed line changes" do
      reordered_elements = ubl.sub(
        "  <cbc:ID>INV-2027-0001</cbc:ID>\n  " \
        "<cbc:IssueDate>2027-01-15</cbc:IssueDate>",
        "  <cbc:IssueDate>2027-01-15</cbc:IssueDate>\n  " \
        "<cbc:ID>INV-2027-0001</cbc:ID>",
      )
      expect(reordered_elements).not_to eq(ubl)
      expect(einvoice.compare(ubl, reordered_elements).equivalent?).to be(true)
      reordered_lines = reorder_invoice_lines(ubl)
      expect(reordered_lines).not_to eq(ubl)
      expect(einvoice.compare(ubl, reordered_lines).equivalent?).to be(true)
      expect(einvoice.canonical_form(ubl))
        .not_to eq(einvoice.canonical_form(reordered_lines))
    end

    it "handles duplicate line IDs and missing line IDs deterministically" do
      duplicate = cii.sub("<ram:LineID>2</ram:LineID>",
                          "<ram:LineID>1</ram:LineID>")
      result = einvoice.compare(cii, duplicate)
      expect(result.lines_changed).to eq([])
      expect(result.lines_removed.map(&:id)).to eq(["2"])
      expect(result.lines_added.map(&:id)).to eq(["1#2"])
      keyed = described_class.keyed_lines(
        [{ id: nil }, { id: nil }, { id: "A" }, { id: "A" }],
      )
      expect(keyed.keys).to eq(["(line 1)", "(line 2)", "A", "A#2"])
    end

    it "exposes flat differences and a JSON-ready to_h report" do
      result = einvoice.compare(ubl, fixture("ubl-invoice-changed.xml"))
      expect(result.differences.map(&:facet))
        .to eq(%i[line line totals totals totals totals totals])
      expect(result.differences.first.to_h).to eq(
        facet: :line, kind: :changed, key: "1", field: :quantity,
        before: "2", after: "3"
      )
      report = result.to_h
      expect(report.keys).to eq(
        %i[profile tolerance equivalent header parties lines totals],
      )
      expect(report).to include(
        profile: :ubl_invoice, tolerance: "0", equivalent: false,
        header: [], parties: []
      )
      expect(report[:lines].keys).to eq(%i[added removed changed])
      expect(report[:lines][:changed].first).to eq(
        id: "1",
        changes: [
          { field: :quantity, before: "2", after: "3" },
          { field: :amount, before: "100.00", after: "150.00" },
        ],
      )
      expect(result).to eq(
        einvoice.compare(ubl, fixture("ubl-invoice-changed.xml")),
      )
      expect(result.hash).to eq(
        einvoice.compare(ubl, fixture("ubl-invoice-changed.xml")).hash,
      )
    end

    it "accepts Document inputs and compares them like strings" do
      doc1 = einvoice.document(ubl)
      doc2 = einvoice.document(fixture("ubl-invoice-changed.xml"))
      expect(einvoice.compare(doc1, doc2))
        .to eq(einvoice.compare(ubl, fixture("ubl-invoice-changed.xml")))
    end

    it "rejects invalid tolerances" do
      ["-0.01", "abc", Float::INFINITY, Float::NAN, Object.new].each do |value|
        expect { einvoice.compare(ubl, ubl, tolerance: value) }
          .to raise_error(Canon::Profiles::Einvoice::InvalidToleranceError)
      end
      expect(einvoice.compare(ubl, ubl, tolerance: nil).equivalent?)
        .to be(true)
    end

    it "refuses cross-profile, cross-syntax and malformed comparisons" do
      expect { einvoice.compare(ubl, cii) }
        .to raise_error(Canon::Profiles::Einvoice::ProfileMismatchError)
      expect { einvoice.compare(ubl, fixture("ubl-credit-note.xml")) }
        .to raise_error(Canon::Profiles::Einvoice::ProfileMismatchError)
      expect do
        einvoice.compare(ubl, fixture("ubl-credit-note.xml"), profile: :ubl)
      end.to raise_error(Canon::Profiles::Einvoice::ProfileMismatchError)
      expect { einvoice.compare(ubl, "<Invoice><a></Invoice>") }
        .to raise_error(Canon::ValidationError)
    end
  end
end
