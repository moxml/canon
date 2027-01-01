# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Canon::Profiles::Einvoice national profiles" do
  let(:einvoice) { Canon::Profiles::Einvoice }
  let(:fixture_dir) { File.expand_path("../../../fixtures/einvoice", __dir__) }

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  def ubl_xrechnung
    fixture("ubl-xrechnung-3.0.2.xml")
  end

  def ubl_peppol
    fixture("ubl-peppol-bis-3.xml")
  end

  def ksef
    fixture("ksef-fa3.xml")
  end

  describe "XRechnung 3.0.2 detection" do
    it "defines the KoSIT 3.0 BT-24 CIUS, extension and legacy identifiers" do
      expect(einvoice::XRECHNUNG_CIUS_ID).to eq(
        "urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:" \
        "xrechnung_3.0",
      )
      expect(einvoice::XRECHNUNG_EXTENSION_ID).to eq(
        "urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:" \
        "xrechnung_3.0#conformant#urn:xeinkauf.de:kosit:" \
        "extension:xrechnung_3.0",
      )
      expect(einvoice::XRECHNUNG_LEGACY_CIUS_ID).to eq(
        "urn:cen.eu:en16931:2017#compliant#urn:xoev-de:kosit:standard:" \
        "xrechnung_3.0",
      )
      expect(einvoice::XRECHNUNG_VERSION).to eq("3.0")
      expect(einvoice::XRECHNUNG_RELEASE).to eq("3.0.2")
      expect(einvoice::XRECHNUNG_IDENTIFIERS).to include(
        einvoice::XRECHNUNG_CIUS_ID,
        einvoice::XRECHNUNG_EXTENSION_ID,
        einvoice::XRECHNUNG_LEGACY_CIUS_ID,
        einvoice::XRECHNUNG_LEGACY_EXTENSION_ID,
      )
    end

    it "detects XRechnung on UBL and CII documents with metadata" do
      doc = einvoice.document(ubl_xrechnung)
      expect(doc.profile).to eq(:ubl_invoice)
      expect(doc.syntax).to eq(:ubl)
      expect(doc.national_profile).to eq(:xrechnung)
      expect(doc.xrechnung?).to be(true)
      expect(doc.peppol_bis?).to be(false)
      expect(doc.ksef_fa3?).to be(false)
      expect(doc.xrechnung_extension?).to be(false)
      expect(doc.xrechnung_legacy_identifier?).to be(false)
      expect(doc.metadata).to include(
        national_profile: :xrechnung, xrechnung: true,
        xrechnung_version: "3.0", xrechnung_extension: false,
        xrechnung_legacy_identifier: false, peppol_bis: false,
        peppol_bis_version: nil, ksef_fa3: false,
        ksef_schema_version: nil, ksef_variant: nil,
        en16931_version: "2017", facturx: false
      )
      expect(einvoice.detect_national_profile(ubl_xrechnung))
        .to eq(:xrechnung)
      expect(einvoice.xrechnung?(ubl_xrechnung)).to be(true)
      expect(einvoice.peppol_bis?(ubl_xrechnung)).to be(false)
      expect(einvoice.ksef_fa3?(ubl_xrechnung)).to be(false)
      expect(doc.facets[:header]).to include(
        buyer_reference: "991-12345-67",
        customization_id: einvoice::XRECHNUNG_CIUS_ID,
      )
    end

    it "detects XRechnung on CII documents" do
      cii = einvoice.document(fixture("cii-xrechnung-3.0.2.xml"))
      expect(cii.profile).to eq(:cii)
      expect(cii.national_profile).to eq(:xrechnung)
      expect(cii.metadata).to include(
        national_profile: :xrechnung, xrechnung: true,
      )
      expect(einvoice.detect_profile(cii.xml)).to eq(:cii)
    end

    it "detects the extension and legacy identifier spellings" do
      extension = ubl_xrechnung.sub(
        einvoice::XRECHNUNG_CIUS_ID, einvoice::XRECHNUNG_EXTENSION_ID
      )
      doc = einvoice.document(extension)
      expect(doc.national_profile).to eq(:xrechnung)
      expect(doc.xrechnung_extension?).to be(true)
      expect(doc.xrechnung_legacy_identifier?).to be(false)
      expect(doc.metadata[:xrechnung_extension]).to be(true)

      legacy = ubl_xrechnung.sub(
        einvoice::XRECHNUNG_CIUS_ID, einvoice::XRECHNUNG_LEGACY_CIUS_ID
      )
      legacy_doc = einvoice.document(legacy)
      expect(legacy_doc.national_profile).to eq(:xrechnung)
      expect(legacy_doc.xrechnung_extension?).to be(false)
      expect(legacy_doc.xrechnung_legacy_identifier?).to be(true)
      expect(legacy_doc.metadata[:xrechnung_legacy_identifier]).to be(true)
    end

    it "classifies guideline identifiers and plain EN 16931 as non-national" do
      expect(einvoice.xrechnung_identifier?(
               einvoice::XRECHNUNG_CIUS_ID,
             )).to be(true)
      expect(einvoice.xrechnung_extension_identifier?(
               einvoice::XRECHNUNG_EXTENSION_ID,
             )).to be(true)
      expect(einvoice.xrechnung_legacy_identifier?(
               einvoice::XRECHNUNG_LEGACY_EXTENSION_ID,
             )).to be(true)
      expect(einvoice.xrechnung_identifier?("urn:cen.eu:en16931:2017"))
        .to be(false)
      expect(einvoice.xrechnung_identifier?(nil)).to be(false)
      plain = einvoice.document(fixture("ubl-invoice.xml"))
      expect(plain.national_profile).to be_nil
      expect(einvoice.detect_national_profile(fixture("ubl-invoice.xml")))
        .to be_nil
      expect(plain.metadata).to include(
        national_profile: nil, xrechnung: false, peppol_bis: false,
        ksef_fa3: false
      )
    end

    it "parses and compares XRechnung fixtures deterministically" do
      reformatted = fixture("ubl-xrechnung-3.0.2-reformatted.xml")
      changed = fixture("ubl-xrechnung-3.0.2-changed.xml")
      expect(einvoice.canonical_form(ubl_xrechnung))
        .to eq(einvoice.canonical_form(reformatted))
      expect(einvoice.digest(ubl_xrechnung))
        .to eq(einvoice.digest(reformatted))
      expect(einvoice.digest(ubl_xrechnung))
        .to eq(einvoice.digest(einvoice.canonical_form(ubl_xrechnung)))
      expect(einvoice.compare(ubl_xrechnung, reformatted).equivalent?)
        .to be(true)

      result = einvoice.compare(ubl_xrechnung, changed)
      expect(result.profile).to eq(:ubl_invoice)
      expect(result.equivalent?).to be(false)
      expect(result.lines_changed.map(&:id)).to eq(["1"])
      expect(result.lines_changed.first.changes.map(&:field))
        .to eq(%i[quantity amount])
      expect(result.header_changes).to be_empty
      expect(result.party_changes).to be_empty
      expect(einvoice.digest(ubl_xrechnung)).to eq(
        einvoice.digest(einvoice.document(ubl_xrechnung).canonical_form),
      )
    end
  end

  describe "Peppol BIS Billing 3.x detection" do
    it "defines the BIS Billing 3.x BT-24 and BT-23 identifiers" do
      expect(einvoice::PEPPOL_BIS_BILLING_CUSTOMIZATION_ID).to eq(
        "urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:" \
        "poacc:billing:3.0",
      )
      expect(einvoice::PEPPOL_BIS_BILLING_PROFILE_ID).to eq(
        "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0",
      )
      expect(einvoice::PEPPOL_BIS_BILLING_VERSION).to eq("3.x")
      expect(einvoice.peppol_bis_identifier?(
               einvoice::PEPPOL_BIS_BILLING_CUSTOMIZATION_ID,
             )).to be(true)
      expect(einvoice.peppol_bis_identifier?("urn:cen.eu:en16931:2017"))
        .to be(false)
    end

    it "detects Peppol BIS Billing on UBL documents with metadata" do
      doc = einvoice.document(ubl_peppol)
      expect(doc.profile).to eq(:ubl_invoice)
      expect(doc.national_profile).to eq(:peppol_bis)
      expect(doc.peppol_bis?).to be(true)
      expect(doc.xrechnung?).to be(false)
      expect(doc.ksef_fa3?).to be(false)
      expect(doc.peppol_bis_profile_id_match?).to be(true)
      expect(doc.metadata).to include(
        national_profile: :peppol_bis, peppol_bis: true,
        peppol_bis_version: "3.x", peppol_bis_profile_id_match: true,
        xrechnung: false, xrechnung_version: nil, ksef_fa3: false
      )
      expect(einvoice.detect_national_profile(ubl_peppol))
        .to eq(:peppol_bis)
      expect(einvoice.peppol_bis?(ubl_peppol)).to be(true)
      expect(einvoice.xrechnung?(ubl_peppol)).to be(false)

      other_profile = ubl_peppol.sub(
        einvoice::PEPPOL_BIS_BILLING_PROFILE_ID,
        "urn:fdc:peppol.eu:2017:poacc:billing:01:2.0",
      )
      mismatch = einvoice.document(other_profile)
      expect(mismatch.national_profile).to eq(:peppol_bis)
      expect(mismatch.peppol_bis_profile_id_match?).to be(false)
      expect(mismatch.metadata[:peppol_bis_profile_id_match]).to be(false)
    end

    it "parses and compares Peppol BIS Billing fixtures deterministically" do
      reformatted = fixture("ubl-peppol-bis-3-reformatted.xml")
      changed = fixture("ubl-peppol-bis-3-changed.xml")
      expect(einvoice.canonical_form(ubl_peppol))
        .to eq(einvoice.canonical_form(reformatted))
      expect(einvoice.digest(ubl_peppol))
        .to eq(einvoice.digest(reformatted))
      expect(einvoice.compare(ubl_peppol, reformatted).equivalent?)
        .to be(true)

      result = einvoice.compare(ubl_peppol, changed)
      expect(result.profile).to eq(:ubl_invoice)
      expect(result.equivalent?).to be(false)
      expect(result.lines_changed.map(&:id)).to eq(["1"])
      expect(result.lines_changed.first.changes.map(&:field))
        .to eq(%i[quantity amount])
      expect(result.header_changes).to be_empty
      expect(result.party_changes).to be_empty
      expect(einvoice.digest(ubl_peppol, algorithm: "sha512"))
        .to have_attributes(length: 128)
    end
  end

  describe "KSeF FA(3) detection and facets" do
    it "detects the FA(3) root namespace and Naglowek metadata" do
      expect([
               einvoice::KSEF_FA3_NS,
               einvoice::KSEF_FA3_FORM_CODE,
               einvoice::KSEF_FA3_SCHEMA_VERSION,
               einvoice::KSEF_FA3_VERSION,
             ]).to eq(
               ["http://crd.gov.pl/wzor/2025/06/25/13775/", "FA (3)",
                "1-0E", "3"],
             )
      expect(einvoice.detect_profile(ksef)).to eq(:ksef_fa3)
      expect(einvoice::PROFILES).to include(:ksef_fa3)
      expect(einvoice::NATIONAL_PROFILES)
        .to include(:xrechnung, :peppol_bis, :ksef_fa3)

      doc = einvoice.document(ksef)
      expect(doc.profile).to eq(:ksef_fa3)
      expect(doc.syntax).to eq(:ksef)
      expect(doc.national_profile).to eq(:ksef_fa3)
      expect(doc.ksef_fa3?).to be(true)
      expect(doc.xrechnung?).to be(false)
      expect(doc.peppol_bis?).to be(false)
      expect(doc.ksef_form_code).to eq("FA (3)")
      expect(doc.ksef_schema_version).to eq("1-0E")
      expect(doc.ksef_variant).to eq("3")
    end

    it "exposes KSeF metadata through the facade" do
      doc = einvoice.document(ksef)
      expect(doc.metadata).to include(
        profile: :ksef_fa3, syntax: :ksef, number: "FV/2027/0001",
        national_profile: :ksef_fa3, ksef_fa3: true,
        ksef_form_code: "FA (3)", ksef_schema_version: "1-0E",
        ksef_variant: "3", en16931_version: nil, en16931_edition: nil,
        facturx: false, xrechnung: false, peppol_bis: false
      )
      expect(einvoice.detect_national_profile(ksef)).to eq(:ksef_fa3)
      expect(einvoice.ksef_fa3?(ksef)).to be(true)
      expect(einvoice.ksef_fa3?(ubl_peppol)).to be(false)
    end

    it "extracts KSeF header and party facets" do
      doc = einvoice.document(ksef)
      expect(doc.facets[:header]).to eq(
        number: "FV/2027/0001",
        type_code: "VAT",
        issue_date: "2027-01-15",
        due_date: "2027-02-14",
        currency: "PLN",
        tax_currency: nil,
        buyer_reference: nil,
        customization_id: nil,
        profile_id: nil,
        notes: [],
      )
      expect(doc.facets[:parties][:supplier]).to eq(
        endpoint_scheme: nil,
        endpoint_id: nil,
        name: "Acme Example Supplies Sp. z o.o.",
        id: "1111111111",
        legal_id: "1111111111",
        country: "PL",
        street_name: "ul. Przykladowa 1",
        city_name: "00-001 Warszawa",
        postal_zone: nil,
      )
      expect(doc.facets[:parties][:customer]).to include(
        name: "Buyer Example S.A.", id: "2222222222",
        legal_id: "2222222222", country: "PL",
        street_name: "ul. Testowa 2", city_name: "20-001 Lublin"
      )
    end

    it "extracts KSeF line and total facets" do
      doc = einvoice.document(ksef)
      expect(doc.facets[:lines].length).to eq(2)
      expect(doc.facets[:lines].first).to eq(
        id: "1",
        quantity: "2",
        unit_code: "szt",
        amount: "200.00",
        item_name: "Usluga konsultingowa",
        item_description: nil,
        seller_item_id: nil,
        buyer_item_id: nil,
        standard_item_id: nil,
        price: "100.00",
        base_quantity: nil,
        tax_category: "23",
        tax_percent: "23",
      )
      expect(doc.facets[:lines].last).to include(
        id: "2", quantity: "5", amount: "100.00", price: "20.00",
        tax_category: "8", tax_percent: "8"
      )
      expect(doc.facets[:totals]).to eq(
        line_extension_amount: "300.00",
        tax_exclusive_amount: "300.00",
        tax_inclusive_amount: "354.00",
        allowance_total_amount: nil,
        charge_total_amount: nil,
        prepaid_amount: nil,
        payable_amount: "354.00",
        payable_rounding_amount: nil,
        tax_amount: "54.00",
      )
    end

    it "falls back to gross price/value, NrID and non-numeric tax codes" do
      xml = ksef
        .sub("<NIP>2222222222</NIP>",
             "<Kraj>DE</Kraj><NrID>DE123456789</NrID>")
        .sub("<P_9A>100.00</P_9A>", "<P_9B>123.00</P_9B>")
        .sub("<P_11>200.00</P_11>", "<P_11A>246.00</P_11A>")
        .sub("<P_12>23</P_12>", "<P_12>zw</P_12>")
        .sub(/    <TerminPlatnosci>.*?<\/TerminPlatnosci>\n/m, "")
      doc = einvoice.document(xml)
      expect(doc.facets[:parties][:customer]).to include(
        id: "DE123456789", legal_id: "DE123456789",
      )
      expect(doc.facets[:lines].first).to include(
        price: "123.00", amount: "246.00", tax_category: "zw",
        tax_percent: nil
      )
      expect(doc.facets[:header][:due_date]).to be_nil
    end

    it "resolves KSeF profile selectors and rejects mismatches" do
      expect(einvoice.normalize_profile("ksef-fa3")).to eq(:ksef_fa3)
      expect(einvoice.normalize_profile("KSeF_FA3")).to eq(:ksef_fa3)
      expect(einvoice.normalize_profile("fa3")).to eq(:ksef_fa3)
      expect(einvoice.syntax_for(:ksef_fa3)).to eq(:ksef)
      expect(einvoice.document(ksef, profile: :ksef_fa3).profile)
        .to eq(:ksef_fa3)
      expect(einvoice.document(ksef, profile: :ksef).profile)
        .to eq(:ksef_fa3)
      expect(einvoice.document(ksef, profile: "ksef-fa3").profile)
        .to eq(:ksef_fa3)
      expect { einvoice.document(ksef, profile: :ubl_invoice) }
        .to raise_error(einvoice::ProfileMismatchError, /ksef_fa3.*ubl_invoice/)
      expect { einvoice.document(ubl_xrechnung, profile: :ksef_fa3) }
        .to raise_error(einvoice::ProfileMismatchError)
      expect { einvoice.document(ksef, profile: :xrechnung) }
        .to raise_error(einvoice::UnsupportedProfileError, /xrechnung/)
      expect { einvoice.document("<root/>", profile: :ksef_fa3) }
        .to raise_error(einvoice::UnsupportedDocumentError, /KSeF FA\(3\)/)
    end

    it "parses and compares KSeF FA(3) fixtures deterministically" do
      reformatted = fixture("ksef-fa3-reformatted.xml")
      changed = fixture("ksef-fa3-changed.xml")
      expect(einvoice.canonical_form(ksef))
        .to eq(einvoice.canonical_form(reformatted))
      expect(einvoice.digest(ksef)).to eq(einvoice.digest(reformatted))
      expect(einvoice.digest(ksef))
        .to eq(einvoice.digest(einvoice.canonical_form(ksef)))
      expect(einvoice.canonical_form(ksef))
        .to include(%(xmlns="#{einvoice::KSEF_FA3_NS}"))
      expect(einvoice.canonical_form(ksef)).to include("<Faktura")
      expect(einvoice.canonical_form(ksef)).to include("<FaWiersz>")
      expect(einvoice.compare(ksef, reformatted).equivalent?).to be(true)

      result = einvoice.compare(ksef, changed)
      expect(result.profile).to eq(:ksef_fa3)
      expect(result.equivalent?).to be(false)
      expect(result.header_changes).to be_empty
      expect(result.party_changes).to be_empty
      expect(result.lines_changed.map(&:id)).to eq(["2"])
      expect(result.lines_changed.first.changes.map(&:field))
        .to eq(%i[quantity amount])
      totals = result.totals_changes.to_h do |change|
        [change.field, [change.before, change.after]]
      end
      expect(totals).to eq(
        line_extension_amount: %w[300.00 320.00],
        tax_exclusive_amount: %w[300.00 320.00],
        tax_inclusive_amount: %w[354.00 375.60],
        payable_amount: %w[354.00 375.60],
        tax_amount: %w[54.00 55.60],
      )
    end

    it "rejects FA(2) namespaces and other roots as non-invoices" do
      fa2 = ksef.sub(einvoice::KSEF_FA3_NS,
                     "http://crd.gov.pl/wzor/2023/06/29/12648/")
      expect(einvoice.detect_profile(fa2)).to be_nil
      expect { einvoice.document(fa2) }
        .to raise_error(einvoice::UnsupportedDocumentError)
    end
  end
end
