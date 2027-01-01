# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- EN 16931 editions are named 2017/2026

require "openssl"

module Canon
  module Profiles
    # E-invoicing profile for EN 16931 documents in the two EN 16931
    # syntaxes — OASIS UBL 2.1 Invoice/CreditNote and UN/CEFACT CII
    # (CrossIndustryInvoice, D16B, as used by Factur-X/ZUGFeRD 2.x and
    # XRechnung CII) — plus Factur-X XML documents (CII syntax with a
    # Factur-X guideline URN) and Polish KSeF FA(3) XML invoices
    # (Faktura, a central-clearance syntax outside EN 16931). National
    # profile detection covers XRechnung 3.0.2, Peppol BIS Billing 3.x
    # and KSeF FA(3).
    #
    # Three surfaces over the same profile contract:
    #
    # * *Canonical form and digest* ({canonical_form}, {digest}) —
    #   deterministic namespace-prefix-normalized Canonical XML 1.1
    #   with comments stripped by default. Formatting-only,
    #   prefix-only, attribute-order and unused-namespace-declaration
    #   edits produce identical bytes.
    # * *Faceted semantic comparison* ({compare}, {equivalent?}) —
    #   line items aligned by line ID, supplier/customer parties aligned
    #   by role and identity (endpoint ID or name), monetary totals
    #   compared with BigDecimal arithmetic and an optional tolerance.
    # * *Validation hooks* ({validate}) — ingests external
    #   Schematron (SVRL) and XSD results, pluggable validator callables
    #   over the parsed {Document}, and an optional external validator
    #   command run with the XML on stdin.
    #
    # The full contract is documented in docs/_references/e-invoicing.adoc
    # and gated by spec/canon/docs/einvoicing_spec.rb. Canon bundles no
    # XSD or Schematron rule files: EN 16931 validation itself stays with
    # the external validator; canon provides the canonical bytes, the
    # structural diff and the validation-result ingestion/report shape.
    module Einvoice
      # Default hash algorithm for {digest} (SHA-256, as Canon::Digest).
      DEFAULT_ALGORITHM = Canon::Digest::DEFAULT_ALGORITHM

      # UBL 2.1 root namespaces (Invoice and CreditNote).
      UBL_INVOICE_NS =
        "urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"
      UBL_CREDIT_NOTE_NS =
        "urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2"

      # UBL 2.1 component namespaces (cbc = basic, cac = aggregate).
      UBL_CBC_NS =
        "urn:oasis:names:specification:ubl:schema:xsd:" \
        "CommonBasicComponents-2"
      UBL_CAC_NS =
        "urn:oasis:names:specification:ubl:schema:xsd:" \
        "CommonAggregateComponents-2"

      # UN/CEFACT CII D16B root namespace (rsm in common samples).
      CII_NS =
        "urn:un:unece:uncefact:data:standard:" \
        "CrossIndustryInvoice:100"

      # UN/CEFACT CII D16B RAM namespace (Reusable Aggregate Business
      # Information Entity). The legacy spelling is accepted for
      # extraction only; canonical prefix normalization maps only the
      # standard URI to `ram`.
      CII_RAM_NS =
        "urn:un:cefact:names:standard:" \
        "ReusableAggregateBusinessInformationEntity:100"
      CII_RAM_LEGACY_NS =
        "urn:un:unece:uncefact:data:standard:" \
        "ReusableAggregateBusinessInformationEntity:100"

      # UN/CEFACT CII D16B QDT/UDT namespaces.
      CII_QDT_NS =
        "urn:un:unece:uncefact:data:standard:QualifiedDataType:100"
      CII_UDT_NS =
        "urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100"

      # Polish KSeF FA(3) root namespace (Ministry of Finance template
      # 13775, schema v1-0E, published 2025-06-25; mandatory from
      # 2026-02-01, final phase from 2027-01-01).
      KSEF_FA3_NS = "http://crd.gov.pl/wzor/2025/06/25/13775/"
      KSEF_FA3_FORM_CODE = "FA (3)"
      KSEF_FA3_SCHEMA_VERSION = "1-0E"
      KSEF_FA3_VERSION = "3"

      # W3C reserved namespaces.
      XML_NS = "http://www.w3.org/XML/1998/namespace"
      XSI_NS = "http://www.w3.org/2001/XMLSchema-instance"

      # Canonical namespace URI => prefix registry. A document's root
      # element namespace always becomes the default namespace; these
      # URIs render with their registry prefix wherever they appear.
      # Unknown namespaces receive ns1, ns2, ... in namespace-URI sort
      # order (skipping any prefix already taken). Override or extend
      # with the `prefixes:` option.
      PREFIXES = {
        UBL_CBC_NS => "cbc",
        UBL_CAC_NS => "cac",
        "urn:oasis:names:specification:ubl:schema:xsd:" \
        "CommonExtensionComponents-2" => "ext",
        "urn:oasis:names:specification:ubl:schema:xsd:" \
        "CommonSignatureComponents-2" => "sig",
        "urn:oasis:names:specification:ubl:schema:xsd:" \
        "SignatureAggregateComponents-2" => "sac",
        "urn:oasis:names:specification:ubl:schema:xsd:" \
        "SignatureBasicComponents-2" => "sbc",
        CII_RAM_NS => "ram",
        CII_QDT_NS => "qdt",
        CII_UDT_NS => "udt",
        XSI_NS => "xsi",
      }.freeze

      # Concrete detected profiles (the values of Document#profile).
      PROFILES = %i[ubl_invoice ubl_credit_note cii ksef_fa3].freeze

      # National profile symbols (the values of Document#national_profile).
      NATIONAL_PROFILES = %i[xrechnung peppol_bis ksef_fa3].freeze

      # Factur-X / ZUGFeRD 2.x guideline URN prefix and its levels.
      FACTURX_URN_PREFIX =
        "urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:"
      FACTURX_LEVELS = %w[minimum basicwl basic en16931 extended].freeze

      # EN 16931 edition URN roots carried in BT-24 (UBL
      # `cbc:CustomizationID` / CII guideline `ram:ID`). The edition
      # cannot be inferred from XML namespaces (identical across CII
      # D16B/D22B/D25A and UBL 2.x); the URN root is the discriminator.
      EN16931_2017_URN = "urn:cen.eu:en16931:2017"
      EN16931_2026_URN = "urn:cen.eu:en16931:2026"
      EN16931_VERSIONS = %w[2017 2026].freeze
      EN16931_EDITIONS = {
        "2017" => :en16931_2017,
        "2026" => :en16931_2026,
      }.freeze
      # Commission Implementing Decision (EU) 2026/2692 dual-version
      # window (both 2017 and 2026 invoices must be accepted).
      EN16931_DUAL_VERSION_WINDOW = {
        from: "2027-10-01",
        to: "2028-09-30",
      }.freeze

      # Factur-X 1.10 / ZUGFeRD 2.6 (UN/CEFACT CII D25A-1, effective
      # 2027-01-04). The guideline identifiers did not change from
      # Factur-X 1.09 / ZUGFeRD 2.5: the spec states BT-24 and fx:Version
      # do not identify a specific Factur-X release. The tables below
      # are the official identifier forms recognized by 1.10 / 2.6.
      FACTURX_1_10_RELEASE = {
        facturx: "1.10",
        zugferd: "2.6",
        cii: "D25A-1",
        effective: "2027-01-04",
      }.freeze
      FACTURX_STANDALONE_PREFIX = "urn:factur-x.eu:1p0:"
      FACTURX_COMPLIANT_PREFIX =
        "urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:"
      FACTURX_CONFORMANT_PREFIX =
        "urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:"
      ZUGFERD_COMPLIANT_PREFIX =
        "urn:cen.eu:en16931:2017#compliant#urn:zugferd.de:2p0:"
      ZUGFERD_CONFORMANT_PREFIX =
        "urn:cen.eu:en16931:2017#conformant#urn:zugferd.de:2p0:"
      FACTURX_IDENTIFIER_PREFIXES = [
        FACTURX_URN_PREFIX,
        FACTURX_CONFORMANT_PREFIX,
        FACTURX_STANDALONE_PREFIX,
        ZUGFERD_COMPLIANT_PREFIX,
        ZUGFERD_CONFORMANT_PREFIX,
      ].freeze
      FACTURX_1_10_IDENTIFIERS = {
        "minimum" => "urn:factur-x.eu:1p0:minimum",
        "basicwl" => "urn:factur-x.eu:1p0:basicwl",
        "basic" =>
          "urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:basic",
        "en16931" => "urn:cen.eu:en16931:2017",
        "extended" =>
          "urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended",
      }.freeze
      ZUGFERD_2_6_IDENTIFIERS = {
        "basic" =>
          "urn:cen.eu:en16931:2017#compliant#urn:zugferd.de:2p0:basic",
        "extended" =>
          "urn:cen.eu:en16931:2017#conformant#urn:zugferd.de:2p0:extended",
      }.freeze

      # XRechnung 3.0.2 (KoSIT, published 2024-06-20) BT-24 identifiers.
      # The identifier encodes the 3.0 line; editorial releases 3.0.0,
      # 3.0.1 and 3.0.2 share it. Current KoSIT identifiers use the
      # xeinkauf.de namespace; the xoev-de spelling from 2.x is accepted
      # as a legacy identifier for detection (KoSIT BR-DE-21 expects
      # the xeinkauf.de form for 3.0 conformance).
      XRECHNUNG_CIUS_ID =
        "urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:" \
        "xrechnung_3.0"
      XRECHNUNG_EXTENSION_ID = "#{XRECHNUNG_CIUS_ID}#conformant#urn:xeinkauf.de:kosit:" \
                               "extension:xrechnung_3.0".freeze
      XRECHNUNG_LEGACY_CIUS_ID =
        "urn:cen.eu:en16931:2017#compliant#urn:xoev-de:kosit:standard:" \
        "xrechnung_3.0"
      XRECHNUNG_LEGACY_EXTENSION_ID = "#{XRECHNUNG_LEGACY_CIUS_ID}#conformant#urn:xoev-de:kosit:" \
                                      "extension:xrechnung_3.0".freeze
      XRECHNUNG_IDENTIFIERS = [
        XRECHNUNG_CIUS_ID,
        XRECHNUNG_EXTENSION_ID,
        XRECHNUNG_LEGACY_CIUS_ID,
        XRECHNUNG_LEGACY_EXTENSION_ID,
      ].freeze
      XRECHNUNG_EXTENSION_IDENTIFIERS = [
        XRECHNUNG_EXTENSION_ID,
        XRECHNUNG_LEGACY_EXTENSION_ID,
      ].freeze
      XRECHNUNG_LEGACY_IDENTIFIERS = [
        XRECHNUNG_LEGACY_CIUS_ID,
        XRECHNUNG_LEGACY_EXTENSION_ID,
      ].freeze
      XRECHNUNG_VERSION = "3.0"
      XRECHNUNG_RELEASE = "3.0.2"

      # Peppol BIS Billing 3.x (UBL 2.1) BT-24 / BT-23 identifiers. The
      # identifiers are stable across the 3.x release line (3.0.x
      # maintenance releases, latest 3.0.22 in 2026); the document does
      # not encode the patch release (it travels in the Document Type
      # Identifier outside the document).
      PEPPOL_BIS_BILLING_CUSTOMIZATION_ID =
        "urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:" \
        "poacc:billing:3.0"
      PEPPOL_BIS_BILLING_PROFILE_ID =
        "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0"
      PEPPOL_BIS_BILLING_VERSION = "3.x"

      # Semantic facet field orders. These are part of the comparison
      # report contract: FieldChange entries and flat Difference entries
      # follow these orders, and the names are identical across the UBL
      # and CII adapters.
      HEADER_FIELDS = %i[
        number type_code issue_date due_date currency tax_currency
        buyer_reference customization_id profile_id notes
      ].freeze

      PARTY_FIELDS = %i[
        endpoint_scheme endpoint_id name id legal_id country
        street_name city_name postal_zone
      ].freeze

      LINE_FIELDS = %i[
        quantity unit_code amount item_name item_description
        seller_item_id buyer_item_id standard_item_id price
        base_quantity tax_category tax_percent
      ].freeze

      TOTAL_FIELDS = %i[
        line_extension_amount tax_exclusive_amount tax_inclusive_amount
        allowance_total_amount charge_total_amount prepaid_amount
        payable_amount payable_rounding_amount tax_amount
      ].freeze

      # Base error class for every e-invoicing profile failure.
      class Error < Canon::Error; end

      # Raised when a well-formed XML document is not a UBL 2.1
      # Invoice/CreditNote or a UN/CEFACT CII CrossIndustryInvoice.
      class UnsupportedDocumentError < Error; end

      # Raised for an unknown `profile:` value.
      class UnsupportedProfileError < Error; end

      # Raised when the requested profile does not match the document's
      # detected profile, or when comparing documents of different
      # concrete profiles.
      class ProfileMismatchError < Error; end

      # Raised for a negative, non-numeric or non-finite tolerance.
      class InvalidToleranceError < Error; end

      # Raised when an external validation result (SVRL, XSD result,
      # validator return value) cannot be ingested, or a validator
      # command cannot be started.
      class InvalidValidationResultError < Error; end

      # Raised for an invalid `prefixes:` override entry.
      class InvalidPrefixError < Error; end

      # Raised for a failure inside a recursive invoice-batch digest,
      # with the failing relative path in the message.
      class BatchError < Error; end

      # Raised when a Factur-X / ZUGFeRD PDF container is malformed,
      # encrypted or uses an unsupported feature.
      class InvalidPdfError < Error; end

      # Raised when a PDF contains no embedded XML attachment.
      class MissingEmbeddedXmlError < Error; end

      # Raised when a PDF contains multiple ambiguous XML attachments.
      class AmbiguousPdfAttachmentError < Error; end

      # Raised when a PDF input or decoded embedded stream exceeds its
      # configured byte limit.
      class PdfSizeLimitError < Error; end

      autoload :Batch, "canon/profiles/einvoice/batch"
      autoload :Canonical, "canon/profiles/einvoice/canonical"
      autoload :Cii, "canon/profiles/einvoice/cii"
      autoload :ClassifiedDifference, "canon/profiles/einvoice/comparison"
      autoload :Command, "canon/profiles/einvoice/command"
      autoload :Comparison, "canon/profiles/einvoice/comparison"
      autoload :DiffResult, "canon/profiles/einvoice/comparison"
      autoload :Difference, "canon/profiles/einvoice/comparison"
      autoload :Document, "canon/profiles/einvoice/document"
      autoload :FacturxPdf, "canon/profiles/einvoice/facturx_pdf"
      autoload :FieldChange, "canon/profiles/einvoice/comparison"
      autoload :Ksef, "canon/profiles/einvoice/ksef"
      autoload :Line, "canon/profiles/einvoice/comparison"
      autoload :LineChange, "canon/profiles/einvoice/comparison"
      autoload :PartyChange, "canon/profiles/einvoice/comparison"
      autoload :PolicyDefinition, "canon/profiles/einvoice/policy"
      autoload :Query, "canon/profiles/einvoice/query"
      autoload :Ubl, "canon/profiles/einvoice/ubl"
      autoload :Validation, "canon/profiles/einvoice/validation"
      autoload :ValidationIssue, "canon/profiles/einvoice/validation"
      autoload :ValidationReport, "canon/profiles/einvoice/validation"

      class << self
        # Parses +input+ (a String or an already parsed {Document}) into
        # a {Document}, resolving `profile: :auto` by root-element
        # detection.
        #
        # @param input [String, Document] an XML document
        # @param profile [Symbol, String] :auto, :ubl, :ubl_invoice,
        #   :ubl_credit_note, :cii, or :facturx (an alias for :cii)
        # @return [Document] the parsed document
        # @raise [Canon::ValidationError] malformed XML
        # @raise [UnsupportedProfileError] unknown profile value
        # @raise [UnsupportedDocumentError] not a UBL/CII invoice
        # @raise [ProfileMismatchError] document does not match profile
        def document(input, profile: :auto)
          return input if input.is_a?(Document)

          Document.parse(input, profile: profile)
        end

        # Coerces a String or Document to a Document. Kept as the single
        # input-normalization seam for compare and validate.
        def coerce_document(input, profile: :auto)
          input.is_a?(Document) ? input : document(input, profile: profile)
        end

        # The registered reference policy for EN 16931 e-invoicing
        # (Canon::Policy name `:einvoice`). Builds and registers it on
        # first access.
        #
        # @return [Canon::Policy]
        def policy
          return Canon::Policy.fetch(PolicyDefinition::NAME) if
            Canon::Policy.registered?(PolicyDefinition::NAME)

          PolicyDefinition.build
        end

        # Resolves a policy argument (nil, Canon::Policy, or registered
        # policy name) to a Canon::Policy instance.
        def resolve_policy(policy)
          return self.policy if policy.nil?
          return policy if policy.is_a?(Canon::Policy)
          if policy.is_a?(Symbol) || policy.is_a?(String)
            return Canon::Policy.fetch(policy)
          end

          raise Canon::Policy::InvalidPolicyError,
                "Expected a Canon::Policy or registered policy name, " \
                "got #{policy.class}"
        end

        # Classifies a change (an Einvoice::Difference or a
        # Canon::Policy::Change/Hash) using the active policy.
        #
        # @return [Canon::Policy::ChangeClassification]
        def classify(change, policy: nil)
          active = resolve_policy(policy)
          target = if change.is_a?(Difference)
                     change.to_policy_change
                   else
                     change
                   end
          active.classify(target)
        end

        # The profile's canonical form (see {Canonical} for the rules):
        # namespace-prefix-normalized Canonical XML 1.1 with ignorable
        # blank runs pruned and comments stripped by default.
        #
        # @param input [String, Document] the invoice XML
        # @param profile [Symbol, String] profile selector
        # @param with_comments [Boolean] keep comments (default false)
        # @param prefixes [Hash, nil] canonical prefix overrides
        # @return [String] deterministic UTF-8 canonical XML bytes
        def canonical_form(input, profile: :auto, with_comments: false,
                           prefixes: nil)
          coerce_document(input, profile: profile)
            .canonical_form(with_comments: with_comments, prefixes: prefixes)
        end

        # The lowercase hex digest of the profile's canonical form.
        #
        # @param input [String, Document] the invoice XML
        # @param profile [Symbol, String] profile selector
        # @param algorithm [String, Symbol] any OpenSSL digest name
        # @param with_comments [Boolean] keep comments (default false)
        # @param prefixes [Hash, nil] canonical prefix overrides
        # @return [String] hex digest of {canonical_form}
        def digest(input, profile: :auto, algorithm: DEFAULT_ALGORITHM,
                   with_comments: false, prefixes: nil)
          coerce_document(input, profile: profile)
            .digest(algorithm: algorithm, with_comments: with_comments,
                    prefixes: prefixes)
        end

        # Faceted semantic comparison of two invoices of the same
        # concrete profile. See {Comparison} for the alignment rules
        # and {DiffResult} for the report shape.
        #
        # @param first [String, Document] first invoice
        # @param second [String, Document] second invoice
        # @param profile [Symbol, String] profile selector
        # @param tolerance [Numeric, String, BigDecimal] monetary
        #   tolerance (default 0 — exact BigDecimal comparison)
        # @param policy [Canon::Policy, Symbol, String, nil] application
        #   policy (default the registered `:einvoice` reference policy)
        # @return [DiffResult] structured differences
        def compare(first, second, profile: :auto, tolerance: 0,
                    policy: nil)
          Comparison.compare(first, second, profile: profile,
                                            tolerance: tolerance,
                                            policy: policy)
        end

        # True when two invoices are equivalent under {compare}: no
        # header, party, line or totals differences outside tolerance.
        def equivalent?(first, second, profile: :auto, tolerance: 0,
                        policy: nil)
          compare(first, second, profile: profile,
                                 tolerance: tolerance,
                                 policy: policy).equivalent?
        end

        # Detects the concrete invoice profile from the document root, or
        # returns nil for a well-formed XML document that is not a UBL
        # 2.1 Invoice/CreditNote or UN/CEFACT CII CrossIndustryInvoice.
        #
        # @return [Symbol, nil] :ubl_invoice, :ubl_credit_note or :cii
        # @raise [Canon::ValidationError] malformed XML
        def detect_profile(input)
          return input.profile if input.is_a?(Document)

          profile_for_root(first_element(parse_tree(input)))
        end

        # Invoice metadata summary (profile, syntax, header identifiers,
        # Factur-X detection).
        #
        # @return [Hash] symbol-keyed metadata
        def metadata(input, profile: :auto)
          coerce_document(input, profile: profile).metadata
        end

        # Extracts the embedded XML attachment from a Factur-X / ZUGFeRD
        # PDF container, returning a {FacturxPdf::Embedded} with the
        # exact embedded bytes and attachment metadata.
        #
        # @param pdf [String] PDF document bytes
        # @param max_pdf_bytes [Integer] input PDF byte limit
        # @param max_xml_bytes [Integer] decoded stream byte limit
        # @return [FacturxPdf::Embedded]
        def pdf_attachment(pdf,
                           max_pdf_bytes: FacturxPdf::DEFAULT_MAX_PDF_BYTES,
                           max_xml_bytes: FacturxPdf::DEFAULT_MAX_XML_BYTES)
          FacturxPdf.extract(
            pdf, max_pdf_bytes: max_pdf_bytes,
                 max_xml_bytes: max_xml_bytes
          )
        end

        # Extracts the embedded XML bytes from a Factur-X / ZUGFeRD PDF.
        def extract_pdf_xml(pdf,
                            max_pdf_bytes: FacturxPdf::DEFAULT_MAX_PDF_BYTES,
                            max_xml_bytes: FacturxPdf::DEFAULT_MAX_XML_BYTES)
          pdf_attachment(
            pdf, max_pdf_bytes: max_pdf_bytes,
                 max_xml_bytes: max_xml_bytes
          ).xml
        end

        # Parses the embedded XML of a Factur-X / ZUGFeRD PDF into a
        # {Document}.
        def document_from_pdf(pdf, profile: :auto,
                              max_pdf_bytes: FacturxPdf::DEFAULT_MAX_PDF_BYTES,
                              max_xml_bytes: FacturxPdf::DEFAULT_MAX_XML_BYTES)
          embedded = pdf_attachment(
            pdf, max_pdf_bytes: max_pdf_bytes,
                 max_xml_bytes: max_xml_bytes
          )
          xml = embedded.xml.dup.force_encoding(Encoding::UTF_8)
          Document.parse(xml, profile: profile)
        end

        # Validation hooks (see {Validation}): well-formedness plus the
        # configured external result ingestion, validator callables and
        # optional validator command.
        #
        # @param input [String, Document] the invoice XML
        # @param profile [Symbol, String] profile selector
        # @param schematron_result [String, Hash, Array, nil] SVRL XML or
        #   structured result
        # @param xsd_result [Hash, Array, String, Boolean, nil] XSD
        #   validation result
        # @param validators [Array<Proc, Method>] callables receiving the
        #   parsed {Document} and returning structured issues
        # @param command [Array<String>, String, nil] external validator
        #   argv (or command line) run with the XML on stdin
        # @return [ValidationReport]
        def validate(input, profile: :auto, schematron_result: nil,
                     xsd_result: nil, validators: [], command: nil,
                     policy: nil)
          Validation.validate(
            input, profile: profile, schematron_result: schematron_result,
                   xsd_result: xsd_result, validators: validators,
                   command: command, policy: policy
          )
        end

        # Deterministic recursive invoice-batch digest over a directory
        # tree: each `.xml` file is digested through the profile canonical
        # form; see {Batch} for the manifest and tree-digest contract.
        def digest_tree(path, profile: :auto, algorithm: DEFAULT_ALGORITHM,
                        ignore: [], manifest: false)
          Batch.digest(path, profile: profile, algorithm: algorithm,
                             ignore: ignore, manifest: manifest)
        end

        # The Factur-X conformance level encoded in a guideline URN
        # (minimum, basicwl, basic, en16931, extended), or nil.
        def facturx_level(guideline_id)
          return nil unless guideline_id.is_a?(String)

          FACTURX_IDENTIFIER_PREFIXES.each do |prefix|
            next unless guideline_id.start_with?(prefix)

            level = guideline_id.delete_prefix(prefix)
            return level if FACTURX_LEVELS.include?(level)
          end
          nil
        end

        # True when a guideline URN is a Factur-X or ZUGFeRD guideline
        # URN.
        def facturx_guideline?(guideline_id)
          !facturx_level(guideline_id).nil?
        end

        # The Factur-X guideline family for a guideline URN: `:facturx`
        # (`urn:factur-x.eu:1p0:` forms) or `:zugferd` (the legacy
        # `urn:zugferd.de:2p0:` forms accepted by Factur-X 1.10 /
        # ZUGFeRD 2.6), or nil.
        def facturx_family(guideline_id)
          return nil unless guideline_id.is_a?(String)
          return :facturx if guideline_id.start_with?(
            FACTURX_STANDALONE_PREFIX, FACTURX_COMPLIANT_PREFIX,
            FACTURX_CONFORMANT_PREFIX
          )
          return :zugferd if guideline_id.start_with?(
            ZUGFERD_COMPLIANT_PREFIX, ZUGFERD_CONFORMANT_PREFIX
          )

          nil
        end

        # The EN 16931 edition encoded in a BT-24 guideline identifier:
        # `"2017"` or `"2026"`, or nil for non-EN-16931 guidelines
        # (including standalone Factur-X MINIMUM and BASIC WL).
        def en16931_version(guideline_id)
          return nil unless guideline_id.is_a?(String)

          return "2026" if guideline_urn?(guideline_id, EN16931_2026_URN)
          return "2017" if guideline_urn?(guideline_id, EN16931_2017_URN)

          family = facturx_family(guideline_id)
          level = facturx_level(guideline_id)
          return nil unless family && level
          return nil if ["minimum", "basicwl"].include?(level)

          "2017"
        end

        # The EN 16931 edition symbol (`:en16931_2017` or
        # `:en16931_2026`), or nil.
        def en16931_edition(guideline_id)
          version = en16931_version(guideline_id)
          version && EN16931_EDITIONS[version]
        end

        # The EN 16931 edition of an invoice document (`"2017"`,
        # `"2026"` or nil).
        def detect_en16931_version(input)
          coerce_document(input).en16931_version
        end

        # Version and flavour metadata for a document: EN 16931 edition
        # and Factur-X/ZUGFeRD identifiers.
        def detect_version(input)
          doc = coerce_document(input)
          {
            en16931_version: doc.en16931_version,
            en16931_edition: doc.en16931_edition,
            facturx: doc.facturx?,
            facturx_level: doc.facturx_level,
            facturx_family: doc.facturx_family,
          }
        end

        # The national e-invoicing profile of a document: `:xrechnung`,
        # `:peppol_bis`, `:ksef_fa3` or nil.
        def detect_national_profile(input)
          coerce_document(input).national_profile
        end

        # True when a guideline identifier is an XRechnung 3.0.2 BT-24
        # identifier (CIUS or extension, current or legacy spelling).
        def xrechnung_identifier?(guideline_id)
          guideline_id.is_a?(String) &&
            XRECHNUNG_IDENTIFIERS.include?(guideline_id)
        end

        # True when a guideline identifier is the XRechnung 3.0.2
        # extension identifier.
        def xrechnung_extension_identifier?(guideline_id)
          guideline_id.is_a?(String) &&
            XRECHNUNG_EXTENSION_IDENTIFIERS.include?(guideline_id)
        end

        # True when a guideline identifier uses the legacy xoev-de
        # spelling of the XRechnung 3.0 identifier.
        def xrechnung_legacy_identifier?(guideline_id)
          guideline_id.is_a?(String) &&
            XRECHNUNG_LEGACY_IDENTIFIERS.include?(guideline_id)
        end

        # True when a guideline identifier is the Peppol BIS Billing 3.x
        # BT-24 identifier.
        def peppol_bis_identifier?(guideline_id)
          guideline_id == PEPPOL_BIS_BILLING_CUSTOMIZATION_ID
        end

        # The national profile for a concrete profile and BT-24
        # guideline identifier, or nil.
        def national_profile_for(profile, guideline_id)
          return :ksef_fa3 if profile == :ksef_fa3
          return :xrechnung if xrechnung_identifier?(guideline_id)
          return :peppol_bis if peppol_bis_identifier?(guideline_id)

          nil
        end

        # True when the document is an XRechnung 3.0.2 document.
        def xrechnung?(input)
          coerce_document(input).xrechnung?
        end

        # True when the document is a Peppol BIS Billing 3.x document.
        def peppol_bis?(input)
          coerce_document(input).peppol_bis?
        end

        # True when the document is a KSeF FA(3) invoice.
        def ksef_fa3?(input)
          coerce_document(input).ksef_fa3?
        end

        def guideline_urn?(guideline_id, root)
          guideline_id == root ||
            guideline_id.start_with?("#{root}#", "#{root}:")
        end

        # The syntax family for a concrete profile.
        def syntax_for(profile)
          case profile
          when :cii then :cii
          when :ksef_fa3 then :ksef
          else :ubl
          end
        end

        # Normalizes a profile selector to its canonical symbol.
        def normalize_profile(profile)
          return :auto if profile.nil?

          key = profile.to_s.downcase.tr("-", "_")
          case key
          when "auto" then :auto
          when "ubl" then :ubl
          when "ubl_invoice" then :ubl_invoice
          when "ubl_credit_note" then :ubl_credit_note
          when "cii" then :cii
          when "facturx", "factur_x", "zugferd" then :facturx
          when "ksef", "ksef_fa3", "fa3", "fa_3" then :ksef_fa3
          else
            raise UnsupportedProfileError,
                  "Unsupported e-invoicing profile: #{profile.inspect} " \
                  "(expected auto, ubl, ubl-invoice, ubl-credit-note, " \
                  "cii, facturx or ksef-fa3)"
          end
        end

        # Resolves a requested profile against the detected concrete
        # profile; raises when they disagree or the document is not an
        # invoice.
        def resolve_profile(profile, detected, root = nil)
          requested = normalize_profile(profile)
          if detected.nil?
            raise UnsupportedDocumentError, unsupported_document_message(root)
          end
          return detected if requested == :auto

          allowed = case requested
                    when :ubl then %i[ubl_invoice ubl_credit_note]
                    when :facturx then [:cii]
                    else [requested]
                    end
          return detected if allowed.include?(detected)

          raise ProfileMismatchError,
                "Document profile is #{detected}, not #{requested}"
        end

        # The concrete profile for a root element, or nil.
        def profile_for_root(root)
          return nil if root.nil?

          case [root.namespace_uri, root.name]
          when [UBL_INVOICE_NS, "Invoice"] then :ubl_invoice
          when [UBL_CREDIT_NOTE_NS, "CreditNote"] then :ubl_credit_note
          when [CII_NS, "CrossIndustryInvoice"] then :cii
          when [KSEF_FA3_NS, "Faktura"] then :ksef_fa3
          end
        end

        # Validates well-formedness and parses +xml+ into a Canon Xml
        # document tree (whitespace preserved).
        #
        # @raise [Canon::ValidationError] malformed XML
        def parse_tree(xml)
          unless xml.is_a?(String)
            raise TypeError,
                  "e-invoice input must be a String, got #{xml.class}"
          end
          Canon::Validators::XmlValidator.validate!(xml)
          tree = Canon::Xml::DataModel.from_xml(xml, preserve_whitespace: true)
          errors = tree.parse_errors
          if errors.any?
            raise Canon::ValidationError.new(errors.join("; "), format: :xml)
          end

          tree
        rescue Canon::ValidationError
          raise
        rescue StandardError => e
          raise Canon::ValidationError.new(
            e.message.to_s.lines.first.to_s.strip, format: :xml
          )
        end

        # The first element child of a document or element node.
        def first_element(node)
          return nil if node.nil?

          node.children.find do |child|
            child.is_a?(Canon::Xml::Nodes::ElementNode)
          end
        end

        # Builds the human-readable unsupported-document message.
        def unsupported_document_message(root)
          detail = if root
                     " (root <#{root.name}> in namespace " \
                       "#{root.namespace_uri.inspect})"
                   else
                     ""
                   end
          "Not a UBL 2.1 Invoice/CreditNote, UN/CEFACT CII " \
            "CrossIndustryInvoice or KSeF FA(3) Faktura document#{detail}"
        end

        # Hex digest helper shared by Document and Batch-facing paths.
        def hexdigest(algorithm, bytes)
          digest = begin
            OpenSSL::Digest.new(algorithm.to_s)
          rescue RuntimeError, ArgumentError, TypeError
            raise Error, "Unsupported digest algorithm: #{algorithm}"
          end
          digest.hexdigest(bytes)
        end
      end
    end
  end
end

# rubocop:enable Naming/VariableNumber
