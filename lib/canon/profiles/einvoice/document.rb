# frozen_string_literal: true

require "openssl"

module Canon
  module Profiles
    module Einvoice
      # A parsed EN 16931 invoice document: the raw XML, the Canon Xml
      # document tree (whitespace preserved), the resolved concrete
      # profile, and lazily extracted semantic facets.
      #
      # The Document is the object handed to validator callables passed
      # to {Einvoice.validate}.
      class Document
        # @return [String] the source XML
        attr_reader :xml

        # @return [Canon::Xml::Nodes::RootNode] the document tree root
        attr_reader :tree

        # @return [Canon::Xml::Nodes::ElementNode] the document root element
        attr_reader :root

        # @return [Symbol] :ubl_invoice, :ubl_credit_note, :cii or :ksef_fa3
        attr_reader :profile

        # Parses a well-formed XML invoice string and resolves its
        # profile.
        #
        # @param xml [String] the invoice XML
        # @param profile [Symbol, String] profile selector
        # @return [Document]
        # @raise [Canon::ValidationError] malformed XML
        # @raise [UnsupportedProfileError, UnsupportedDocumentError,
        #   ProfileMismatchError]
        def self.parse(xml, profile: :auto)
          tree = Einvoice.parse_tree(xml)
          root = Einvoice.first_element(tree)
          detected = Einvoice.profile_for_root(root)
          resolved = Einvoice.resolve_profile(profile, detected, root)
          new(xml: xml, tree: tree, root: root, profile: resolved)
        end

        def initialize(xml:, tree:, root:, profile:)
          @xml = xml
          @tree = tree
          @root = root
          @profile = profile
          @facets = nil
        end

        # @return [Symbol] :ubl, :cii or :ksef
        def syntax
          Einvoice.syntax_for(@profile)
        end

        # The extracted semantic facets:
        #
        #   {
        #     header: { number:, type_code:, ... },
        #     parties: { supplier: {...}, customer: {...} },
        #     lines: [{ id:, quantity:, ... }, ...],
        #     totals: { line_extension_amount:, ... }
        #   }
        #
        # @return [Hash]
        def facets
          @facets ||= case syntax
                      when :ubl then Ubl.facets(@root, profile: @profile)
                      when :ksef then Ksef.facets(@root)
                      else Cii.facets(@root)
                      end
        end

        # The profile canonical form (see {Canonical}).
        #
        # @param with_comments [Boolean] keep comments (default false)
        # @param prefixes [Hash, nil] canonical prefix overrides
        # @return [String] deterministic UTF-8 canonical XML bytes
        def canonical_form(with_comments: false, prefixes: nil)
          Canonical.canonicalize(@tree, with_comments: with_comments,
                                        prefixes: prefixes)
        end

        # The lowercase hex digest of the canonical form.
        #
        # @param algorithm [String, Symbol] any OpenSSL digest name
        # @param with_comments [Boolean] keep comments (default false)
        # @param prefixes [Hash, nil] canonical prefix overrides
        # @return [String] hex digest
        def digest(algorithm: DEFAULT_ALGORITHM, with_comments: false,
                   prefixes: nil)
          form = canonical_form(with_comments: with_comments,
                                prefixes: prefixes)
          Einvoice.hexdigest(algorithm, form)
        end

        # The EN 16931 version encoded in the BT-24 guideline identifier
        # (`"2017"`, `"2026"` or nil).
        def en16931_version
          Einvoice.en16931_version(facets[:header][:customization_id])
        end

        # The EN 16931 edition symbol (`:en16931_2017`,
        # `:en16931_2026` or nil).
        def en16931_edition
          Einvoice.en16931_edition(facets[:header][:customization_id])
        end

        # The Factur-X conformance level encoded in the guideline URN
        # (minimum, basicwl, basic, en16931, extended), or nil.
        def facturx_level
          Einvoice.facturx_level(facets[:header][:customization_id])
        end

        # True when the guideline URN is a Factur-X or ZUGFeRD guideline
        # URN.
        def facturx?
          !facturx_level.nil?
        end

        # The Factur-X guideline family (`:facturx`, `:zugferd` or nil).
        def facturx_family
          Einvoice.facturx_family(facets[:header][:customization_id])
        end

        # The national e-invoicing profile (`:xrechnung`, `:peppol_bis`,
        # `:ksef_fa3` or nil).
        def national_profile
          Einvoice.national_profile_for(@profile,
                                        facets[:header][:customization_id])
        end

        # True when the document carries an XRechnung 3.0.2 BT-24
        # identifier.
        def xrechnung?
          national_profile == :xrechnung
        end

        # True when the document carries the XRechnung 3.0.2 extension
        # identifier.
        def xrechnung_extension?
          xrechnung? &&
            Einvoice.xrechnung_extension_identifier?(
              facets[:header][:customization_id],
            )
        end

        # True when the XRechnung identifier uses the legacy xoev-de
        # spelling.
        def xrechnung_legacy_identifier?
          xrechnung? &&
            Einvoice.xrechnung_legacy_identifier?(
              facets[:header][:customization_id],
            )
        end

        # True when the document carries the Peppol BIS Billing 3.x BT-24
        # identifier.
        def peppol_bis?
          national_profile == :peppol_bis
        end

        # True when the document is a KSeF FA(3) invoice.
        def ksef_fa3?
          @profile == :ksef_fa3
        end

        # The KSeF `KodFormularza` system code (`"FA (3)"`), or nil for
        # non-KSeF documents.
        def ksef_form_code
          return nil unless ksef_fa3?

          Ksef.form_code(@root)
        end

        # The KSeF `wersjaSchemy` attribute (`"1-0E"`), or nil.
        def ksef_schema_version
          return nil unless ksef_fa3?

          Ksef.schema_version(@root)
        end

        # The KSeF `WariantFormularza` value (`"3"`), or nil.
        def ksef_variant
          return nil unless ksef_fa3?

          Ksef.variant(@root)
        end

        # Invoice metadata summary: profile, syntax, header identifiers,
        # EN 16931 version, Factur-X/ZUGFeRD and national profile
        # detection.
        #
        # @return [Hash] symbol-keyed metadata
        def metadata
          header = facets[:header]
          {
            profile: @profile,
            syntax: syntax,
            number: header[:number],
            type_code: header[:type_code],
            issue_date: header[:issue_date],
            currency: header[:currency],
            customization_id: header[:customization_id],
            profile_id: header[:profile_id],
            en16931_version: en16931_version,
            en16931_edition: en16931_edition,
            facturx: facturx?,
            facturx_level: facturx_level,
            facturx_family: facturx_family,
            national_profile: national_profile,
            xrechnung: xrechnung?,
            xrechnung_version: xrechnung? ? Einvoice::XRECHNUNG_VERSION : nil,
            xrechnung_extension: xrechnung_extension?,
            xrechnung_legacy_identifier: xrechnung_legacy_identifier?,
            peppol_bis: peppol_bis?,
            peppol_bis_version: peppol_bis? ? Einvoice::PEPPOL_BIS_BILLING_VERSION : nil,
            peppol_bis_profile_id_match: peppol_bis? ? peppol_bis_profile_id_match? : nil,
            ksef_fa3: ksef_fa3?,
            ksef_form_code: ksef_form_code,
            ksef_schema_version: ksef_schema_version,
            ksef_variant: ksef_variant,
          }
        end

        # True when a Peppol BIS Billing 3.x document's BT-23 profile
        # identifier matches the Billing 01 business process.
        def peppol_bis_profile_id_match?
          return false unless peppol_bis?

          facets[:header][:profile_id] ==
            Einvoice::PEPPOL_BIS_BILLING_PROFILE_ID
        end
      end
    end
  end
end
