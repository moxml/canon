# frozen_string_literal: true

module Canon
  module Xmldsig
    # Maps XMLDSig canonicalization algorithm URIs (XMLDSig 1.1 §6.5) to
    # the configured Canon::Xml::Processor over canon's C14N engine:
    #
    # * Canonical XML 1.0 and 1.1 — inclusive: every in-scope namespace
    #   renders on the apex of a document subset; 1.1 additionally
    #   inherits simple inheritable attributes (xml:lang, xml:space) and
    #   performs xml:base fixup, 1.0 does neither.
    # * Exclusive C14N — only visibly utilized namespaces plus the
    #   InclusiveNamespaces PrefixList ("#default" included).
    #
    # The -WithComments forms keep comment nodes in the node-set.
    module Canonicalization
      module_function

      # Render +root+ (with its current node-set markings) under the
      # canonicalization algorithm URI.
      def canonicalize(root, algorithm_uri, inclusive_ns_prefixes: [])
        processor(algorithm_uri, inclusive_ns_prefixes: inclusive_ns_prefixes)
          .process(root)
      end

      # Build the Processor for a canonicalization algorithm URI.
      def processor(algorithm_uri, inclusive_ns_prefixes: [])
        prefixes = normalize_prefixes(inclusive_ns_prefixes)
        case algorithm_uri
        when C14N10_URI
          inclusive_processor(false, false, false, algorithm_uri, prefixes)
        when C14N10_WITH_COMMENTS_URI
          inclusive_processor(true, false, false, algorithm_uri, prefixes)
        when C14N11_URI
          inclusive_processor(false, true, true, algorithm_uri, prefixes)
        when C14N11_WITH_COMMENTS_URI
          inclusive_processor(true, true, true, algorithm_uri, prefixes)
        when EXC_C14N_URI
          exclusive_processor(false, prefixes)
        when EXC_C14N_WITH_COMMENTS_URI
          exclusive_processor(true, prefixes)
        else
          raise Canon::Error,
                "Unsupported canonicalization algorithm: #{algorithm_uri}"
        end
      end

      # Whether +algorithm_uri+ is one of the supported canonicalization
      # algorithm URIs.
      def supported?(algorithm_uri)
        CANONICALIZATION_URIS.include?(algorithm_uri)
      end

      # Normalize a PrefixList (whitespace-delimited String) or an Array
      # of prefix tokens to a flat Array of tokens.
      def normalize_prefixes(prefixes)
        case prefixes
        when nil then []
        when String then prefixes.split
        when Array then prefixes.flat_map { |prefix| prefix.to_s.split }
        else
          raise Canon::Error,
                "inclusive_ns_prefixes must be a String or Array: #{prefixes.inspect}"
        end
      end

      def inclusive_processor(with_comments, inherit_xml, fixup_base,
                              algorithm_uri, prefixes)
        unless prefixes.empty?
          raise Canon::Error,
                "InclusiveNamespaces PrefixList is not a parameter of #{algorithm_uri}"
        end

        Canon::Xml::Processor.new(
          with_comments: with_comments,
          inherit_xml_attributes: inherit_xml,
          xml_base_fixup: fixup_base,
        )
      end

      def exclusive_processor(with_comments, prefixes)
        Canon::Xml::Processor.new(
          with_comments: with_comments,
          namespace_handler: Canon::Xml::ExclusiveNamespaceHandler.new(
            Canon::Xml::CharacterEncoder.new, prefixes
          ),
          inherit_xml_attributes: false,
          xml_base_fixup: false,
        )
      end
    end
  end
end
