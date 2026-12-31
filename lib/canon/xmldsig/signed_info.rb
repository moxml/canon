# frozen_string_literal: true

module Canon
  module Xmldsig
    # The canonicalized ds:SignedInfo signing input (XMLDSig 1.1
    # §3.1.2, §4.4.3.2). The node-set is the SignedInfo element, its
    # descendants and their attribute and namespace nodes — namespaces
    # declared on ancestors are in scope on the SignedInfo apex — and
    # the CanonicalizationMethod element names the canonicalization
    # algorithm (C14N 1.0 / 1.1 / Exclusive C14N, with-comments
    # variants, and the InclusiveNamespaces PrefixList child for
    # exclusive C14N).
    module SignedInfo
      # InclusiveNamespaces namespaces: the EXC-C14N namespace and the
      # unqualified form some producers emit.
      INCLUSIVE_NAMESPACES_URIS = [EXC_C14N_NS, nil, ""].freeze

      module_function

      # The canonical SignedInfo octets — the SignatureValue signing
      # input. +signature_id+ selects the ds:Signature element when the
      # document carries more than one; without it the first
      # ds:SignedInfo in document order is canonicalized.
      def octets(xml, signature_id: nil)
        document = XmlDocument.parse(xml)
        signed_info = locate(document, signature_id)
        algorithm_uri, prefixes = canonicalization_method(document, signed_info)
        document.mark_element(signed_info)
        document.canonicalize(algorithm_uri, inclusive_ns_prefixes: prefixes)
      end

      # The digest of {octets} with +digest_algorithm+ (a hash name or
      # XMLDSig DigestMethod URI) in +encoding+ (:hex default, :base64,
      # :binary). Pass the hash algorithm of the signature's
      # SignatureMethod.
      def digest(xml, digest_algorithm: DEFAULT_DIGEST_ALGORITHM,
                 signature_id: nil, encoding: :hex)
        bytes = Hashing.raw(octets(xml, signature_id: signature_id),
                            digest_algorithm)
        Hashing.encode(bytes, encoding)
      end

      def locate(document, signature_id)
        if signature_id
          locate_in_signature(document, signature_id)
        else
          signed_info = document.find_first(XMLDSIG_NS, "SignedInfo")
          unless signed_info
            raise Canon::Error, "No ds:SignedInfo element found"
          end

          signed_info
        end
      end

      def locate_in_signature(document, signature_id)
        signature = document.find_all(XMLDSIG_NS, "Signature").find do |element|
          document.element_id(element) == signature_id
        end
        unless signature
          raise Canon::Error,
                "No ds:Signature element with Id #{signature_id.inspect}"
        end

        signed_info = document.find_first(XMLDSIG_NS, "SignedInfo",
                                          within: signature)
        unless signed_info
          raise Canon::Error,
                "ds:Signature #{signature_id.inspect} has no ds:SignedInfo element"
        end

        signed_info
      end

      def canonicalization_method(document, signed_info)
        method_element = child_element(signed_info,
                                       XMLDSIG_NS, "CanonicalizationMethod")
        unless method_element
          raise Canon::Error,
                "ds:SignedInfo has no ds:CanonicalizationMethod element"
        end

        algorithm_uri = document.attribute(method_element, "Algorithm")
        if algorithm_uri.nil? || algorithm_uri.empty?
          raise Canon::Error,
                "ds:CanonicalizationMethod has no Algorithm attribute"
        end

        prefixes = inclusive_ns_prefixes(document, method_element,
                                         algorithm_uri)
        [algorithm_uri, prefixes]
      end

      # The InclusiveNamespaces PrefixList parameter of an exclusive
      # C14N CanonicalizationMethod (empty otherwise).
      def inclusive_ns_prefixes(document, method_element, algorithm_uri)
        unless exclusive_algorithm?(algorithm_uri)
          return []
        end

        inclusive = method_element.children.find do |child|
          child.node_type == :element &&
            child.name == "InclusiveNamespaces" &&
            INCLUSIVE_NAMESPACES_URIS.include?(child.namespace_uri)
        end
        return [] unless inclusive

        Canonicalization.normalize_prefixes(
          document.attribute(inclusive, "PrefixList"),
        )
      end

      def exclusive_algorithm?(algorithm_uri)
        [EXC_C14N_URI, EXC_C14N_WITH_COMMENTS_URI].include?(algorithm_uri)
      end

      def child_element(element, namespace_uri, local_name)
        element.children.find do |child|
          child.node_type == :element &&
            child.namespace_uri == namespace_uri &&
            child.name == local_name
        end
      end
    end
  end
end
