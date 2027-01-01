# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- EN 16931 editions are named 2017/2026

require "spec_helper"
require "canon/cli"

# W6.3 review gate for the e-invoicing document: the law tokens asserted
# here read the implementation's own constants and methods, so a profile
# contract change without a doc update fails.
RSpec.describe "e-invoicing document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/e-invoicing.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:fixture_dir) { File.expand_path("../../fixtures/einvoice", __dir__) }
  let(:einvoice) { Canon::Profiles::Einvoice }

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  it "exists" do
    expect(File.exist?(doc_path)).to be(true)
  end

  it "cites the entry points, errors and default algorithm" do
    %w[
      Canon::Profiles::Einvoice.canonical_form
      Canon::Profiles::Einvoice.digest
      Canon::Profiles::Einvoice.compare
      Canon::Profiles::Einvoice.equivalent?
      Canon::Profiles::Einvoice.detect_profile
      Canon::Profiles::Einvoice.metadata
      Canon::Profiles::Einvoice.validate
      Canon::Profiles::Einvoice.digest_tree
      Canon::Profiles::Einvoice.document
      Canon::Profiles::Einvoice.facturx_level
      Canon::Profiles::Einvoice.facturx_guideline?
      Canon::Profiles::Einvoice.facturx_family
      Canon::Profiles::Einvoice.en16931_version
      Canon::Profiles::Einvoice.en16931_edition
      Canon::Profiles::Einvoice.detect_en16931_version
      Canon::Profiles::Einvoice.detect_version
      Canon::Profiles::Einvoice.detect_national_profile
      Canon::Profiles::Einvoice.national_profile_for
      Canon::Profiles::Einvoice.xrechnung?
      Canon::Profiles::Einvoice.peppol_bis?
      Canon::Profiles::Einvoice.ksef_fa3?
      Canon::Profiles::Einvoice.xrechnung_identifier?
      Canon::Profiles::Einvoice.xrechnung_extension_identifier?
      Canon::Profiles::Einvoice.xrechnung_legacy_identifier?
      Canon::Profiles::Einvoice.peppol_bis_identifier?
      Canon::Profiles::Einvoice.pdf_attachment
      Canon::Profiles::Einvoice.extract_pdf_xml Canon::Profiles::Einvoice.document_from_pdf
      Canon::Profiles::Einvoice.normalize_profile
      Canon::Profiles::Einvoice.syntax_for
    ].each do |token|
      expect(doc).to include(token)
    end
    %w[
      UnsupportedDocumentError UnsupportedProfileError
      ProfileMismatchError InvalidToleranceError
      InvalidValidationResultError InvalidPrefixError BatchError
      InvalidPdfError MissingEmbeddedXmlError AmbiguousPdfAttachmentError
      PdfSizeLimitError
    ].each do |error_name|
      expect(doc).to include(error_name)
      expect(einvoice.const_defined?(error_name)).to be(true)
    end
    expect(doc).to include("DEFAULT_ALGORITHM", einvoice::DEFAULT_ALGORITHM)
  end

  it "cites profiles, prefix registry and canonical-form laws" do
    einvoice::PROFILES.each do |profile|
      expect(doc).to include("`:#{profile}`")
    end
    %w[auto ubl ubl-invoice ubl-credit-note cii facturx ksef-fa3].each do |selector|
      expect(doc).to include(selector)
    end
    einvoice::PREFIXES.each_value do |prefix|
      expect(doc).to include("`#{prefix}`")
    end
    %w[ns1 ns2 Canonical\ XML\ 1.1
       Canon::Xml::C14n.canonicalize].each do |token|
      expect(doc).to include(token)
    end
    %w[with_comments prefixes: InvalidPrefixError
       Unsupported\ digest\ algorithm].each do |token|
      expect(doc).to include(token)
    end
    expect(doc).to include(
      "urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:",
    )
    einvoice::FACTURX_LEVELS.each do |level|
      expect(doc).to include("`#{level}`")
    end
    expect(doc).to include("digest(canonical_form(x)) == digest(x)")
  end

  it "cites EN 16931 2026 and Factur-X 1.10 / ZUGFeRD 2.6 detection tokens" do
    %w[
      EN16931_2017_URN EN16931_2026_URN EN16931_VERSIONS EN16931_EDITIONS
      EN16931_DUAL_VERSION_WINDOW FACTURX_1_10_RELEASE
      FACTURX_1_10_IDENTIFIERS ZUGFERD_2_6_IDENTIFIERS
      urn:cen.eu:en16931:2026
      urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended
      urn:cen.eu:en16931:2017#compliant#urn:zugferd.de:2p0:basic
      urn:factur-x.eu:1p0:minimum
      urn:factur-x.eu:1p0:basicwl D25A
    ].each do |token|
      expect(doc).to include(token), "detection token #{token} not documented"
    end
    expect(doc).to include(einvoice::EN16931_2017_URN)
    expect(doc).to include(einvoice::EN16931_2026_URN)
    expect(doc).to include("2027-10-01")
    expect(doc).to include("2028-09-30")
    expect(doc).to include("2027-01-04")
    expect(einvoice::EN16931_DUAL_VERSION_WINDOW).to eq(
      from: "2027-10-01", to: "2028-09-30",
    )
    expect(einvoice::FACTURX_1_10_RELEASE).to include(
      facturx: "1.10", zugferd: "2.6", cii: "D25A-1",
    )
  end

  it "exercises EN 16931 2026 and Factur-X 1.10 detection on fixtures" do
    ubl_2026 = einvoice.document(fixture("ubl-invoice-2026.xml"))
    cii_2026 = einvoice.document(fixture("cii-invoice-2026.xml"))
    expect(ubl_2026.metadata).to include(
      en16931_version: "2026", en16931_edition: :en16931_2026,
    )
    expect(cii_2026.metadata).to include(
      en16931_version: "2026", en16931_edition: :en16931_2026,
    )
    expect(einvoice.detect_en16931_version(fixture("ubl-invoice.xml")))
      .to eq("2017")
    expect(einvoice.detect_version(fixture("cii-invoice-2026.xml")))
      .to include(en16931_version: "2026", facturx: false)
    facturx = einvoice.document(
      fixture("cii-facturx-1.10-extended.xml"),
    )
    expect(facturx.metadata).to include(
      facturx: true, facturx_level: "extended",
      facturx_family: :facturx, en16931_version: "2017"
    )
    expect(einvoice.facturx_guideline?(
             einvoice::FACTURX_1_10_IDENTIFIERS.fetch("minimum"),
           )).to be(true)
    expect(einvoice.facturx_family(
             einvoice::ZUGFERD_2_6_IDENTIFIERS.fetch("extended"),
           )).to eq(:zugferd)
    expect(einvoice.compare(
      fixture("ubl-invoice.xml"),
      fixture("ubl-invoice-2026.xml"),
    ).differences.map(&:field)).to eq([:customization_id])
    expect(einvoice.metadata(fixture("ubl-invoice-2026.xml")))
      .to include(en16931_version: "2026")
  end

  it "cites national profile detection tokens" do
    %w[
      NATIONAL_PROFILES XRECHNUNG_CIUS_ID XRECHNUNG_EXTENSION_ID
      XRECHNUNG_LEGACY_CIUS_ID XRECHNUNG_LEGACY_EXTENSION_ID
      XRECHNUNG_IDENTIFIERS XRECHNUNG_EXTENSION_IDENTIFIERS
      XRECHNUNG_LEGACY_IDENTIFIERS XRECHNUNG_VERSION XRECHNUNG_RELEASE
      PEPPOL_BIS_BILLING_CUSTOMIZATION_ID PEPPOL_BIS_BILLING_PROFILE_ID
      PEPPOL_BIS_BILLING_VERSION KSEF_FA3_NS KSEF_FA3_FORM_CODE
      KSEF_FA3_SCHEMA_VERSION KSEF_FA3_VERSION
      urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0
      urn:fdc:peppol.eu:2017:poacc:billing:01:1.0
      http://crd.gov.pl/wzor/2025/06/25/13775/ FA\ (3) 1-0E 3.0.2 3.0.22
      ksef_form_code ksef_schema_version ksef_variant
      xrechnung_version xrechnung_extension xrechnung_legacy_identifier
      peppol_bis_version peppol_bis_profile_id_match
    ].each do |token|
      expect(doc).to include(token), "national token #{token} not documented"
    end
    expect([
             einvoice::XRECHNUNG_CIUS_ID,
             einvoice::PEPPOL_BIS_BILLING_CUSTOMIZATION_ID,
             einvoice::KSEF_FA3_NS,
           ]).to eq([
                      "urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:" \
                      "xrechnung_3.0",
                      "urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:" \
                      "poacc:billing:3.0",
                      "http://crd.gov.pl/wzor/2025/06/25/13775/",
                    ])
  end

  it "exercises XRechnung and Peppol BIS fixtures" do
    xr = einvoice.document(fixture("ubl-xrechnung-3.0.2.xml"))
    expect(xr.metadata).to include(
      national_profile: :xrechnung, xrechnung: true,
      xrechnung_version: "3.0"
    )
    expect(einvoice.detect_national_profile(
             fixture("ubl-xrechnung-3.0.2.xml"),
           )).to eq(:xrechnung)
    expect(einvoice.document(fixture("cii-xrechnung-3.0.2.xml"))
      .national_profile).to eq(:xrechnung)

    pep = einvoice.document(fixture("ubl-peppol-bis-3.xml"))
    expect(pep.metadata).to include(
      national_profile: :peppol_bis, peppol_bis: true,
      peppol_bis_version: "3.x", peppol_bis_profile_id_match: true
    )
    expect(einvoice.peppol_bis?(fixture("ubl-peppol-bis-3.xml"))).to be(true)

    [
      %w[ubl-xrechnung-3.0.2.xml ubl-xrechnung-3.0.2-reformatted.xml],
      %w[ubl-peppol-bis-3.xml ubl-peppol-bis-3-reformatted.xml],
    ].each do |base, reformatted|
      expect(einvoice.digest(fixture(base)))
        .to eq(einvoice.digest(fixture(reformatted)))
      expect(einvoice.compare(fixture(base), fixture(reformatted))
        .equivalent?).to be(true)
    end
    %w[
      ubl-xrechnung-3.0.2-changed.xml ubl-peppol-bis-3-changed.xml
    ].each do |changed|
      base = changed.sub("-changed", "")
      expect(einvoice.compare(fixture(base), fixture(changed)).equivalent?)
        .to be(false)
    end
  end

  it "exercises KSeF FA(3) fixtures" do
    ksef = einvoice.document(fixture("ksef-fa3.xml"))
    expect(ksef.metadata).to include(
      profile: :ksef_fa3, syntax: :ksef, national_profile: :ksef_fa3,
      ksef_fa3: true, ksef_form_code: "FA (3)",
      ksef_schema_version: "1-0E", ksef_variant: "3"
    )
    expect(ksef.facets[:header][:number]).to eq("FV/2027/0001")
    expect(ksef.facets[:totals][:payable_amount]).to eq("354.00")
    expect(einvoice.detect_profile(fixture("ksef-fa3.xml")))
      .to eq(:ksef_fa3)
    expect(einvoice.digest(fixture("ksef-fa3.xml")))
      .to eq(einvoice.digest(fixture("ksef-fa3-reformatted.xml")))
    expect(einvoice.compare(fixture("ksef-fa3.xml"),
                            fixture("ksef-fa3-reformatted.xml"))
      .equivalent?).to be(true)
    expect(einvoice.compare(fixture("ksef-fa3.xml"),
                            fixture("ksef-fa3-changed.xml"))
      .equivalent?).to be(false)
  end

  it "cites Factur-X PDF extraction tokens and exercises fixtures" do
    %w[
      FacturxPdf DEFAULT_MAX_PDF_BYTES DEFAULT_MAX_XML_BYTES
      FlateDecode ObjStm factur-x.xml zugferd-invoice.xml xrechnung.xml
      InvalidPdfError MissingEmbeddedXmlError AmbiguousPdfAttachmentError
      PdfSizeLimitError 50\ MiB 10\ MiB byte-for-byte
      facturx-hybrid.pdf zugferd-hybrid.pdf cii-zugferd-2.6-extended.xml
    ].each do |token|
      expect(doc).to include(token), "PDF token #{token} not documented"
    end
    url = File.binread(File.join(fixture_dir, "facturx-hybrid.pdf"))
    embedded = einvoice.pdf_attachment(url)
    expect(embedded.filename).to eq("factur-x.xml")
    expect(embedded.mime_type).to eq("text/xml")
    expect(embedded.xml)
      .to eq(File.binread(File.join(fixture_dir, "cii-facturx-1.10-extended.xml")))
    expect(einvoice.extract_pdf_xml(url)).to eq(embedded.xml)
    expect(einvoice.document_from_pdf(url).metadata)
      .to include(facturx: true, facturx_level: "extended")
    zugferd = File.binread(File.join(fixture_dir, "zugferd-hybrid.pdf"))
    expect(einvoice.pdf_attachment(zugferd).filename)
      .to eq("zugferd-invoice.xml")
    expect(einvoice.document_from_pdf(zugferd).facturx_family)
      .to eq(:zugferd)
    expect { einvoice.pdf_attachment("not a pdf") }
      .to raise_error(einvoice::InvalidPdfError)
    expect { einvoice.pdf_attachment(url, max_pdf_bytes: 100) }
      .to raise_error(einvoice::PdfSizeLimitError)
  end

  it "cites every facet field and exercises extraction on both syntaxes" do
    {
      "HEADER_FIELDS" => einvoice::HEADER_FIELDS,
      "PARTY_FIELDS" => einvoice::PARTY_FIELDS,
      "LINE_FIELDS" => einvoice::LINE_FIELDS,
      "TOTAL_FIELDS" => einvoice::TOTAL_FIELDS,
    }.each do |constant_name, fields|
      expect(doc).to include(constant_name)
      fields.each { |field| expect(doc).to include("`#{field}`") }
    end
    ubl = einvoice.document(fixture("ubl-invoice.xml"))
    cii = einvoice.document(fixture("cii-invoice.xml"))
    expect(ubl.facets[:header][:number]).to eq("INV-2027-0001")
    expect(cii.facets[:header][:number]).to eq("CII-2027-0001")
    expect(ubl.facets[:totals][:payable_amount]).to eq("166.60")
    expect(cii.facets[:totals][:payable_amount]).to eq("166.60")
    expect(ubl.facets[:lines].first[:item_name]).to eq("Widget")
    expect(cii.facets[:lines].first[:item_name]).to eq("Widget")
    expect(ubl.facets[:parties][:supplier][:endpoint_id])
      .to eq("4000001123452")
    expect(cii.facets[:parties][:supplier][:endpoint_id])
      .to eq("4000001123452")
  end

  it "cites result classes and exercises the stated comparison laws" do
    %w[DiffResult FieldChange PartyChange LineChange Line Difference
       ValidationReport ValidationIssue Batch Document].each do |name|
      expect(doc).to include(name)
    end
    %w[equivalent? differences to_h tolerance tolerance_string
       party_id lines_added lines_removed lines_changed header_changes
       party_changes totals_changes].each do |token|
      expect(doc).to include(token)
    end
    %w[(line\ N) #2].each { |token| expect(doc).to include(token) }
    expect(doc).to include("Rational")

    ubl = fixture("ubl-invoice.xml")
    reformatted = fixture("ubl-invoice-reformatted.xml")
    changed = fixture("ubl-invoice-changed.xml")
    tolerance = fixture("ubl-invoice-tolerance.xml")
    expect(einvoice.compare(ubl, reformatted).equivalent?).to be(true)
    result = einvoice.compare(ubl, changed)
    expect(result.equivalent?).to be(false)
    expect(result.lines_changed.first.id).to eq("1")
    expect(result.lines_changed.first.changes.map(&:field))
      .to eq(%i[quantity amount])
    expect(einvoice.compare(ubl, tolerance).equivalent?).to be(false)
    expect(einvoice.compare(ubl, tolerance, tolerance: "0.01").equivalent?)
      .to be(true)
    expect(result.to_h.keys)
      .to eq(%i[profile tolerance equivalent header parties lines totals])
    expect(result.differences.first.to_h).to include(
      facet: :line, kind: :changed, key: "1", field: :quantity,
      before: "2", after: "3"
    )
  end

  it "cites validation sources and exercises the ingestion hooks" do
    %w[
      schematron_result: xsd_result: validators: command:
      :xml :schematron :xsd :custom :command
      failed-assert successful-report
      http://purl.oclc.org/dsdl/svrl exit_code
      InvalidValidationResultError
    ].each do |token|
      expect(doc).to include(token)
    end
    %w[validator\ returned\ false XSD\ validation\ failed
       validator\ command\ failed\ with\ exit\ status].each do |token|
      expect(doc).to include(token)
    end

    ubl = fixture("ubl-invoice.xml")
    failed = einvoice.validate(
      ubl,
      schematron_result: fixture("schematron-failed.svrl.xml"),
    )
    expect(failed.valid?).to be(false)
    expect(failed.sources).to eq(%i[xml schematron])
    expect(failed.errors.first.message)
      .to eq("Amount due for payment (BT-115) must be present.")
    passed = einvoice.validate(
      ubl,
      schematron_result: fixture("schematron-pass.svrl.xml"),
    )
    expect(passed.valid?).to be(true)
    xsd = einvoice.validate(
      ubl, xsd_result: fixture("xsd-errors.txt")
    )
    expect(xsd.errors.length).to eq(2)
    expect(xsd.errors.first.line).to eq(12)
    expect(einvoice.validate(ubl, xsd_result: { "valid" => true }).valid?)
      .to be(true)
  end

  it "cites the EN 16931 2017 -> 2026 migration checklist facts" do
    [
      "2017 -> 2026",
      "EN 16931-1:2026",
      "February 2026",
      "2026/2692",
      "1 October 2027",
      "30 September 2028",
      "January 2027",
      "EUR 800k",
      "Slovakia",
      "1 July 2030",
      "XRechnung",
      "Peppol BIS Billing 3.x",
      "Factur-X",
      "dual-version",
    ].each { |token| expect(doc).to include(token) }
  end

  it "cites the CLI recipes and options wired into the CLI" do
    [
      "canon digest --format xml --profile ubl-invoice",
      "canon digest --format xml --profile cii",
      "canon digest --tree",
      "canon diff --format xml --profile ubl-invoice",
      "--tolerance",
      "--json",
      "--schematron-result",
      "--xsd-result",
      "--validator-command",
      "--algorithm",
      "--ignore",
      "options are not supported with",
    ].each { |token| expect(doc).to include(token) }
    digest_options = Canon::Cli.tasks["digest"].options.keys.map(&:to_s)
    expect(digest_options).to include(
      "profile", "schematron_result", "xsd_result", "validator_command"
    )
    diff_options = Canon::Cli.tasks["diff"].options.keys.map(&:to_s)
    expect(diff_options).to include(
      "profile", "tolerance", "json", "validator_command"
    )
  end

  it "cites the fixtures and gate specs" do
    %w[
      spec/fixtures/einvoice/
      spec/fixtures/einvoice/README.adoc
      spec/canon/profiles/einvoice_spec.rb
      spec/canon/profiles/einvoice/comparison_spec.rb
      spec/canon/profiles/einvoice/validation_spec.rb
      spec/canon/profiles/einvoice/batch_spec.rb
      spec/canon/profiles/einvoice/national_profiles_spec.rb
      spec/canon/profiles/einvoice/facturx_pdf_spec.rb
      spec/canon/profiles/einvoice_cli_spec.rb
      spec/canon/docs/einvoicing_spec.rb
      ubl-invoice-reformatted.xml
      cii-invoice-reformatted.xml
    ].each { |token| expect(doc).to include(token) }
    %w[
      ubl-invoice.xml ubl-invoice-reformatted.xml ubl-invoice-changed.xml
      ubl-invoice-line-swap.xml ubl-invoice-tolerance.xml
      ubl-credit-note.xml cii-invoice.xml cii-invoice-reformatted.xml
      cii-invoice-changed.xml cii-facturx.xml
      ubl-xrechnung-3.0.2.xml ubl-xrechnung-3.0.2-reformatted.xml
      ubl-xrechnung-3.0.2-changed.xml cii-xrechnung-3.0.2.xml
      ubl-peppol-bis-3.xml ubl-peppol-bis-3-reformatted.xml
      ubl-peppol-bis-3-changed.xml ksef-fa3.xml
      ksef-fa3-reformatted.xml ksef-fa3-changed.xml
      cii-zugferd-2.6-extended.xml facturx-hybrid.pdf zugferd-hybrid.pdf
      schematron-failed.svrl.xml schematron-pass.svrl.xml
      xsd-errors.json xsd-errors.txt
    ].each do |name|
      expect(File.exist?(File.join(fixture_dir, name))).to be(true)
    end
    expect(File.read(File.join(fixture_dir, "README.adoc")))
      .to include("synthetic")
  end

  it "exercises the canonical-form laws stated in the document" do
    ubl = fixture("ubl-invoice.xml")
    reformatted = fixture("ubl-invoice-reformatted.xml")
    expect(einvoice.canonical_form(ubl))
      .to eq(einvoice.canonical_form(reformatted))
    expect(einvoice.digest(ubl)).to eq(einvoice.digest(reformatted))
    expect(einvoice.digest(ubl))
      .to eq(einvoice.digest(einvoice.canonical_form(ubl)))
    expect(einvoice.canonical_form(ubl)).not_to include("Synthetic fixture")
    expect(einvoice.canonical_form(ubl, with_comments: true))
      .to include("Synthetic fixture")
    expect(einvoice.canonical_form(ubl)).to include("xmlns:cbc=")
    expect(einvoice.canonical_form(ubl)).to include("<cbc:ID>")
    expect { einvoice.digest(ubl, algorithm: "nope") }
      .to raise_error(einvoice::Error, /Unsupported digest algorithm/)
    expect(einvoice.digest(ubl, algorithm: "sha512"))
      .to have_attributes(length: 128)
  end
end

# rubocop:enable Naming/VariableNumber
