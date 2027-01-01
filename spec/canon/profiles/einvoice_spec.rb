# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- EN 16931 editions are named 2017/2026

require "spec_helper"
require "openssl"

RSpec.describe Canon::Profiles::Einvoice do
  let(:fixture_dir) { File.expand_path("../../fixtures/einvoice", __dir__) }

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  def ubl
    fixture("ubl-invoice.xml")
  end

  def ubl_reformatted
    fixture("ubl-invoice-reformatted.xml")
  end

  def cii
    fixture("cii-invoice.xml")
  end

  def cii_reformatted
    fixture("cii-invoice-reformatted.xml")
  end

  describe "profile detection and parsing" do
    it "detects UBL Invoice, UBL CreditNote and CII roots" do
      expect(described_class.detect_profile(ubl)).to eq(:ubl_invoice)
      expect(described_class.detect_profile(fixture("ubl-credit-note.xml")))
        .to eq(:ubl_credit_note)
      expect(described_class.detect_profile(cii)).to eq(:cii)
      expect(described_class.detect_profile(fixture("cii-facturx.xml")))
        .to eq(:cii)
    end

    it "returns nil for a well-formed non-invoice document" do
      expect(described_class.detect_profile("<root><a/></root>")).to be_nil
    end

    it "raises Canon::ValidationError on malformed XML" do
      expect { described_class.detect_profile("<Invoice><a></Invoice>") }
        .to raise_error(Canon::ValidationError)
      expect { described_class.canonical_form("<Invoice><a></Invoice>") }
        .to raise_error(Canon::ValidationError)
      expect { described_class.digest("<not-xml") }
        .to raise_error(Canon::ValidationError)
    end

    it "resolves auto, umbrella, concrete and hyphenated profile selectors" do
      expect(described_class.document(ubl).profile).to eq(:ubl_invoice)
      expect(described_class.document(ubl, profile: :ubl).profile)
        .to eq(:ubl_invoice)
      expect(described_class.document(ubl, profile: "ubl-invoice").profile)
        .to eq(:ubl_invoice)
      expect(described_class.document(fixture("ubl-credit-note.xml"),
                                      profile: "ubl-credit-note").profile)
        .to eq(:ubl_credit_note)
      expect(described_class.document(cii, profile: :facturx).profile)
        .to eq(:cii)
      expect(described_class.normalize_profile("UBL_Invoice"))
        .to eq(:ubl_invoice)
      expect(described_class.normalize_profile(nil)).to eq(:auto)
    end

    it "rejects unknown profiles, mismatched profiles and non-invoices" do
      expect { described_class.document(ubl, profile: :xrechnung) }
        .to raise_error(described_class::UnsupportedProfileError, /xrechnung/)
      expect { described_class.document(ubl, profile: :cii) }
        .to raise_error(described_class::ProfileMismatchError,
                        /ubl_invoice.*cii/)
      expect do
        described_class.document(fixture("ubl-credit-note.xml"),
                                 profile: :ubl_invoice)
      end.to raise_error(described_class::ProfileMismatchError)
      expect { described_class.document("<root/>") }
        .to raise_error(described_class::UnsupportedDocumentError,
                        /Not a UBL 2.1 Invoice\/CreditNote/)
    end

    it "exposes syntax, facets and metadata" do
      doc = described_class.document(ubl)
      expect(doc.syntax).to eq(:ubl)
      expect(doc.facets[:header]).to include(
        number: "INV-2027-0001",
        type_code: "380",
        issue_date: "2027-01-15",
        due_date: "2027-02-14",
        currency: "EUR",
        buyer_reference: "PO-4711",
        customization_id: "urn:cen.eu:en16931:2017",
      )
      expect(doc.facets[:parties][:supplier]).to include(
        endpoint_scheme: "0088",
        endpoint_id: "4000001123452",
        name: "Acme Example Supplies GmbH",
        id: "SUP-001",
        legal_id: "HRB 12345",
        country: "DE",
      )
      expect(doc.facets[:lines].map { |line| line[:id] }).to eq(%w[1 2])
      expect(doc.facets[:totals]).to include(
        line_extension_amount: "140.00",
        tax_exclusive_amount: "140.00",
        tax_inclusive_amount: "166.60",
        payable_amount: "166.60",
        tax_amount: "26.60",
      )
      expect(doc.metadata).to include(
        profile: :ubl_invoice, syntax: :ubl, number: "INV-2027-0001",
        currency: "EUR", facturx: false, facturx_level: nil
      )
      expect(described_class.metadata(cii)).to include(
        profile: :cii, syntax: :cii, number: "CII-2027-0001",
      )
    end

    it "detects Factur-X guideline URNs and levels" do
      doc = described_class.document(fixture("cii-facturx.xml"))
      expect(doc.profile).to eq(:cii)
      expect(doc.facturx?).to be(true)
      expect(doc.facturx_level).to eq("en16931")
      expect(doc.metadata[:facturx]).to be(true)
      expect(described_class.facturx_guideline?(
               "urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:minimum",
             )).to be(true)
      expect(described_class.facturx_level(
               "urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:basicwl",
             )).to eq("basicwl")
      expect(described_class.facturx_level(
               "urn:cen.eu:en16931:2017",
             )).to be_nil
    end

    it "accepts an already parsed Document without reparsing" do
      doc = described_class.document(ubl)
      expect(described_class.canonical_form(doc))
        .to eq(described_class.canonical_form(ubl))
      expect(described_class.digest(doc)).to eq(described_class.digest(ubl))
      expect(described_class.detect_profile(doc)).to eq(:ubl_invoice)
    end

    it "detects EN 16931 2017 and 2026 editions from the BT-24 URN" do
      ubl_2026 = fixture("ubl-invoice-2026.xml")
      cii_2026 = fixture("cii-invoice-2026.xml")
      expect(described_class.metadata(ubl)).to include(
        en16931_version: "2017", en16931_edition: :en16931_2017,
        facturx_family: nil
      )
      expect(described_class.metadata(ubl_2026)).to include(
        profile: :ubl_invoice, en16931_version: "2026",
        en16931_edition: :en16931_2026, facturx: false
      )
      expect(described_class.metadata(cii_2026)).to include(
        profile: :cii, en16931_version: "2026",
        en16931_edition: :en16931_2026, facturx: false
      )
      expect(described_class.detect_en16931_version(ubl)).to eq("2017")
      expect(described_class.detect_en16931_version(ubl_2026)).to eq("2026")
      expect(described_class.detect_en16931_version(cii_2026)).to eq("2026")
      expect(described_class.detect_version(cii_2026)).to eq(
        en16931_version: "2026", en16931_edition: :en16931_2026,
        facturx: false, facturx_level: nil, facturx_family: nil
      )
      expect(described_class.document(ubl_2026)
        .facets[:header][:buyer_reference]).to eq("PO-4711")
      expect(described_class.document(cii_2026)
        .facets[:header][:buyer_reference]).to eq("PO-4711")
      expect(described_class::EN16931_DUAL_VERSION_WINDOW).to eq(
        from: "2027-10-01", to: "2028-09-30",
      )
    end

    it "pins the dual-version compare and digest behaviour deterministically" do
      ubl_2026 = fixture("ubl-invoice-2026.xml")
      cii_2026 = fixture("cii-invoice-2026.xml")
      first = described_class.compare(ubl, ubl_2026)
      second = described_class.compare(ubl, ubl_2026)
      expect(first.equivalent?).to be(false)
      expect(first.differences.map do |diff|
        [diff.facet, diff.kind, diff.field,
         diff.before, diff.after]
      end)
        .to eq([[:header, :changed, :customization_id,
                 "urn:cen.eu:en16931:2017", "urn:cen.eu:en16931:2026"]])
      expect(second.differences.map(&:to_h))
        .to eq(first.differences.map(&:to_h))
      expect(described_class.digest(ubl))
        .not_to eq(described_class.digest(ubl_2026))
      digest_2026 = described_class.digest(ubl_2026)
      form_2026 = described_class.canonical_form(ubl_2026)
      expect(described_class.digest(ubl_2026)).to eq(digest_2026)
      expect(described_class.canonical_form(ubl_2026)).to eq(form_2026)
      cii_diff = described_class.compare(cii, cii_2026)
      expect(cii_diff.differences.map do |diff|
        [diff.facet, diff.kind,
         diff.field, diff.after]
      end)
        .to eq([[:header, :changed, :customization_id,
                 "urn:cen.eu:en16931:2026"]])
    end

    it "detects Factur-X 1.10 and ZUGFeRD 2.6 identifiers" do
      doc = described_class.document(
        fixture("cii-facturx-1.10-extended.xml"),
      )
      expect(doc.metadata).to include(
        profile: :cii, number: "FX-2027-0110",
        en16931_version: "2017", facturx: true,
        facturx_level: "extended", facturx_family: :facturx
      )
      expect(described_class::FACTURX_1_10_RELEASE).to eq(
        facturx: "1.10", zugferd: "2.6", cii: "D25A-1",
        effective: "2027-01-04"
      )
      expect(described_class.facturx_level(
               "urn:factur-x.eu:1p0:minimum",
             )).to eq("minimum")
      expect(described_class.facturx_family(
               "urn:factur-x.eu:1p0:minimum",
             )).to eq(:facturx)
    end

    it "recognizes the Factur-X 1.10 and ZUGFeRD 2.6 identifier tables" do
      described_class::FACTURX_1_10_IDENTIFIERS.each do |level, identifier|
        if level == "en16931"
          expect(described_class.facturx_guideline?(identifier)).to be(false)
        else
          expect(described_class.facturx_level(identifier)).to eq(level)
          expect(described_class.facturx_family(identifier)).to eq(:facturx)
        end
      end
      %w[minimum basicwl].each do |level|
        identifier = described_class::FACTURX_1_10_IDENTIFIERS.fetch(level)
        expect(described_class.en16931_version(identifier)).to be_nil
      end
      %w[basic extended].each do |level|
        identifier = described_class::FACTURX_1_10_IDENTIFIERS.fetch(level)
        expect(described_class.en16931_version(identifier)).to eq("2017")
      end
      described_class::ZUGFERD_2_6_IDENTIFIERS.each do |level, identifier|
        expect(described_class.facturx_level(identifier)).to eq(level)
        expect(described_class.facturx_family(identifier)).to eq(:zugferd)
        expect(described_class.en16931_version(identifier)).to eq("2017")
      end
      expect(described_class.facturx_guideline?(
               "urn:cen.eu:en16931:2017",
             )).to be(false)
      expect(described_class.en16931_version(
               "urn:cen.eu:en16931:2017",
             )).to eq("2017")
      expect(described_class.en16931_version(
               "urn:cen.eu:en16931:2026#conformant#urn:aeat.es:spfe:1.0.0:extended",
             )).to eq("2026")
      expect(described_class.en16931_version("not-a-guideline")).to be_nil
      expect(described_class.en16931_edition(
               "urn:cen.eu:en16931:2026",
             )).to eq(:en16931_2026)
    end
  end

  describe "canonical form" do
    it "emits deterministic bytes for a minimal invoice" do
      tiny = '<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:' \
             'Invoice-2"><cbc:ID xmlns:cbc="urn:oasis:names:specification:' \
             'ubl:schema:xsd:CommonBasicComponents-2">1</cbc:ID></Invoice>'
      expect(described_class.canonical_form(tiny)).to eq(
        '<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:' \
        'Invoice-2" xmlns:cbc="urn:oasis:names:specification:ubl:schema:' \
        'xsd:CommonBasicComponents-2"><cbc:ID>1</cbc:ID></Invoice>',
      )
    end

    it "normalizes prefixes, formatting, declaration order and attribute " \
       "order to identical bytes" do
      expect(described_class.canonical_form(ubl))
        .to eq(described_class.canonical_form(ubl_reformatted))
      expect(described_class.canonical_form(cii))
        .to eq(described_class.canonical_form(cii_reformatted))
      expect(described_class.digest(ubl))
        .to eq(described_class.digest(ubl_reformatted))
      expect(described_class.digest(cii))
        .to eq(described_class.digest(cii_reformatted))
    end

    it "pins the canonical digests of the synthetic fixtures" do
      expect(described_class.digest(ubl)).to eq(
        "04f758fdf76de419331cf6a0141d46c7284bc413cccbcfa1da82e496757371a3",
      )
      expect(described_class.digest(cii)).to eq(
        "042c8cb3c2a5bcf3d08d3692e711707d02863a071413893bbdf0f03dccf2a654",
      )
      expect(described_class.digest(fixture("ubl-credit-note.xml"))).to eq(
        "1d659069c381dde097d755393b3bcecdd7b76720ebec5e75e3677a7909cc16fc",
      )
      expect(described_class.digest(fixture("cii-facturx.xml"))).to eq(
        "5ae67044a354462067553a54aa868fd0460c46c1997350cc0f4439c10e387d8c",
      )
    end

    it "uses the canonical prefix registry and hoists declarations to root" do
      form = described_class.canonical_form(ubl)
      expect(form).to include(
        'xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"',
      )
      expect(form).to include(
        'xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:' \
        'CommonBasicComponents-2"',
      )
      expect(form).to include(
        'xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:' \
        'CommonAggregateComponents-2"',
      )
      expect(form).to include("<cbc:ID>INV-2027-0001</cbc:ID>")
      expect(form).not_to include("<inv:")
      expect(form).not_to include("<bas:")
      expect(form).not_to include("<agg:")
      expect(form).not_to include("<xs:")
      expect(form).not_to include("<r:")
    end

    it "uses CII canonical prefixes and drops unused namespace declarations" do
      form = described_class.canonical_form(cii)
      expect(form).to include(
        'xmlns="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"',
      )
      expect(form).to include(
        'xmlns:ram="urn:un:cefact:names:standard:' \
        'ReusableAggregateBusinessInformationEntity:100"',
      )
      expect(form).to include(
        'xmlns:udt="urn:un:unece:uncefact:data:standard:' \
        'UnqualifiedDataType:100"',
      )
      expect(form).to include("<ram:ID>CII-2027-0001</ram:ID>")
      expect(form).not_to include("<r:")
      expect(form).not_to include("<a:")
      expect(form).not_to include("<d:")
      # qdt is declared but unused in the fixture, and the variant declares
      # an unrelated unused namespace: neither survives canonicalization.
      expect(form).not_to include("qdt")
      expect(form).not_to include("urn:example:unused")
    end

    it "sorts root attributes by namespace URI then local name" do
      form = described_class.canonical_form(ubl)
      expect(form).to include(
        'xsi:schemaLocation="urn:oasis:names:specification:ubl:schema:xsd:' \
        'Invoice-2 UBL-Invoice-2.1.xsd" xml:lang="en">',
      )
      expect(form.index("xsi:schemaLocation"))
        .to be < form.index("xml:lang")
    end

    it "strips comments by default and preserves them on request" do
      expect(described_class.canonical_form(ubl))
        .not_to include("Synthetic fixture")
      with_comments = described_class.canonical_form(ubl,
                                                     with_comments: true)
      expect(with_comments)
        .to include("<!-- Synthetic fixture: fictional parties")
      expect(described_class.digest(ubl, with_comments: true))
        .not_to eq(described_class.digest(ubl_reformatted,
                                          with_comments: true))
    end

    it "assigns ns1, ns2 by namespace URI sort order for unknown namespaces" do
      first = '<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:' \
              'Invoice-2" xmlns:z="urn:example:z" xmlns:a="urn:example:a" ' \
              'xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:' \
              'CommonBasicComponents-2"><cbc:ID>1</cbc:ID>' \
              "<a:One>x</a:One><z:Two>y</z:Two></Invoice>"
      second = '<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:' \
               'Invoice-2" xmlns:q2="urn:example:z" ' \
               'xmlns:q1="urn:example:a" ' \
               'xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:' \
               'CommonBasicComponents-2"><cbc:ID>1</cbc:ID>' \
               "<q1:One>x</q1:One><q2:Two>y</q2:Two></Invoice>"
      form = described_class.canonical_form(first)
      expect(form).to include('xmlns:ns1="urn:example:a"')
      expect(form).to include('xmlns:ns2="urn:example:z"')
      expect(form).to include("<ns1:One>x</ns1:One><ns2:Two>y</ns2:Two>")
      expect(form).to eq(described_class.canonical_form(second))
    end

    it "supports prefix overrides and validates them" do
      override = { described_class::UBL_CBC_NS => "basic" }
      form = described_class.canonical_form(ubl, prefixes: override)
      expect(form).to include('xmlns:basic="urn:oasis:names:specification:' \
                              'ubl:schema:xsd:CommonBasicComponents-2"')
      expect(form).to include("<basic:ID>INV-2027-0001</basic:ID>")
      expect(described_class.canonical_form(ubl_reformatted,
                                            prefixes: override)).to eq(form)

      invalid = [
        "not a hash",
        { described_class::UBL_CBC_NS => "1bad" },
        { described_class::UBL_CBC_NS => "xml" },
        { described_class::UBL_CBC_NS => "xmlns" },
        { described_class::UBL_CBC_NS => "cac" },
        { "urn:example:space uri" => "ok" },
        { "" => "ok" },
      ]
      invalid.each do |prefixes|
        expect { described_class.canonical_form(ubl, prefixes: prefixes) }
          .to raise_error(described_class::InvalidPrefixError)
      end
    end

    it "supports digest algorithm selection and refuses unknown ones" do
      expected = OpenSSL::Digest::SHA512.hexdigest(
        described_class.canonical_form(ubl),
      )
      expect(described_class.digest(ubl, algorithm: "sha512"))
        .to eq(expected)
      expect(described_class.digest(ubl, algorithm: :sha512))
        .to eq(expected)
      expect { described_class.digest(ubl, algorithm: "nope") }
        .to raise_error(described_class::Error, /Unsupported digest algorithm/)
    end

    it "treats whitespace inside text content as significant for the digest" do
      spaced = ubl.sub("<cbc:ID>INV-2027-0001</cbc:ID>",
                       "<cbc:ID>  INV-2027-0001  </cbc:ID>")
      expect(described_class.digest(spaced))
        .not_to eq(described_class.digest(ubl))
      expect(described_class.digest(described_class.canonical_form(ubl)))
        .to eq(described_class.digest(ubl))
    end
  end
end

# rubocop:enable Naming/VariableNumber
