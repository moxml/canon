# frozen_string_literal: true

module Canon
  module Xmldsig
    # XMLDSig Reference processing (XMLDSig 1.1 §4.4.3.2–§4.4.3.4):
    # same-document URI dereferencing, the supported transform list and
    # the Reference digest.
    module Reference
      # Same-document XPointer expressions accepted alongside the
      # shortname (`#id`) form.
      XPOINTER_ROOT = /\A#xpointer\(\s*\/\s*\)\z/
      XPOINTER_ID =
        /\A#xpointer\(\s*id\s*\(\s*(?:"([^"]*)"|'([^']*)')\s*\)\s*\)\z/

      module_function

      # The octet stream a Reference digests. Transforms are applied in
      # order; a transform that needs a node-set after an octet stream
      # parses the octets as XML (XMLDSig 1.1 §4.4.3.2), and a node-set
      # remaining after the last transform is canonicalized with
      # Canonical XML 1.0 as the default conversion.
      def octets(xml, uri: "", transforms: [], signature_id: nil)
        document = XmlDocument.parse(xml)
        document = dereference(document, uri)
        stream = nil

        normalize_transforms(transforms).each do |transform|
          algorithm = transform[:algorithm]
          if algorithm == ENVELOPED_SIGNATURE_URI
            document, stream = as_node_set(document, stream)
            remove_enveloped_signature(document, signature_id)
          elsif Canonicalization.supported?(algorithm)
            document, = as_node_set(document, stream)
            stream = document.canonicalize(
              algorithm,
              inclusive_ns_prefixes: transform[:inclusive_ns_prefixes],
            )
          else
            raise Canon::Error,
                  "Unsupported transform algorithm: #{algorithm}"
          end
        end

        stream || document.canonicalize(C14N10_URI)
      end

      # The digest of {octets}, encoded as :hex (default), :base64 (the
      # ds:DigestValue form) or :binary.
      def digest(xml, uri: "", transforms: [],
                 digest_algorithm: DEFAULT_DIGEST_ALGORITHM,
                 signature_id: nil, encoding: :hex)
        bytes = Hashing.raw(
          octets(xml, uri: uri, transforms: transforms,
                      signature_id: signature_id),
          digest_algorithm,
        )
        Hashing.encode(bytes, encoding)
      end

      # Whether the digest equals the base64 ds:DigestValue text
      # +digest_value+ (XML whitespace ignored).
      def matches?(xml, digest_value:, uri: "", transforms: [],
                   digest_algorithm: DEFAULT_DIGEST_ALGORITHM,
                   signature_id: nil)
        expected = decode_digest_value(digest_value)
        actual = Hashing.raw(
          octets(xml, uri: uri, transforms: transforms,
                      signature_id: signature_id),
          digest_algorithm,
        )
        expected == actual
      end

      # Strictly decode the base64 ds:DigestValue text (XML whitespace
      # ignored; standard base64 alphabet with padding). Malformed
      # input raises Canon::Error.
      def decode_digest_value(digest_value)
        unless digest_value.is_a?(String)
          raise Canon::Error, "DigestValue must be a String"
        end

        digest_value.gsub(/\s+/, "").unpack1("m0")
      rescue ArgumentError
        raise Canon::Error, "Invalid base64 DigestValue"
      end

      # Dereference a same-document URI into a marked node-set
      # (XMLDSig 1.1 §4.4.3.3):
      #
      # * `""` — every non-comment node of the document;
      # * `#id` (shortname XPointer) — the element with that ID, its
      #   descendants, attribute and namespace nodes, comments removed;
      # * `#xpointer(/)` — the whole document, comments retained;
      # * `#xpointer(id('ID'))` — the element and descendants, comments
      #   retained.
      def dereference(document, uri)
        uri = "" if uri.nil?
        unless uri.is_a?(String)
          raise Canon::Error, "Reference URI must be a String"
        end

        return document.mark_document(comments: false) if uri.empty?

        unless uri.start_with?("#")
          raise Canon::Error,
                "Unsupported Reference URI (only same-document references " \
                "are supported): #{uri.inspect}"
        end

        fragment = uri[1..]
        if XPOINTER_ROOT.match?(uri)
          document.mark_document(comments: true)
        elsif (match = XPOINTER_ID.match(uri))
          mark_id(document, match[1] || match[2], comments: true)
        elsif fragment.start_with?("xpointer(")
          raise Canon::Error, "Unsupported XPointer expression: #{uri.inspect}"
        elsif fragment.empty?
          raise Canon::Error, "Invalid Reference URI: #{uri.inspect}"
        else
          mark_id(document, fragment, comments: false)
        end
      end

      def mark_id(document, id, comments:)
        element = document.find_by_id(id)
        unless element
          raise Canon::Error, "No element with ID #{id.inspect}"
        end

        document.mark_element(element, comments: comments)
      end

      # Normalize the transform list: each entry is an algorithm URI
      # String or a Hash `{ algorithm:, inclusive_ns_prefixes: }`.
      def normalize_transforms(transforms)
        return [] if transforms.nil?

        list = transforms.is_a?(Array) ? transforms : [transforms]
        list.map { |transform| normalize_transform(transform) }
      end

      def normalize_transform(transform)
        case transform
        when String
          { algorithm: transform, inclusive_ns_prefixes: [] }
        when Hash
          normalize_transform_hash(transform)
        else
          raise Canon::Error,
                "Unsupported transform description: #{transform.inspect}"
        end
      end

      def normalize_transform_hash(transform)
        algorithm = transform[:algorithm] || transform["algorithm"] ||
          transform[:uri] || transform["uri"]
        if algorithm.nil?
          raise Canon::Error,
                "Transform descriptor has no algorithm: #{transform.inspect}"
        end

        prefixes = transform[:inclusive_ns_prefixes] ||
          transform["inclusive_ns_prefixes"] ||
          transform[:prefix_list] || transform["prefix_list"]
        {
          algorithm: algorithm.to_s,
          inclusive_ns_prefixes: Canonicalization.normalize_prefixes(prefixes),
        }
      end

      # The enveloped-signature transform removes the whole Signature
      # element containing the transform from the node-set (XMLDSig 1.1
      # §6.6.4). With two or more ds:Signature elements the containing
      # signature is selected by +signature_id+; a document with a single
      # ds:Signature needs no selector.
      def remove_enveloped_signature(document, signature_id)
        signatures = document.find_all(XMLDSIG_NS, "Signature")
        signature = select_containing_signature(document, signatures,
                                                signature_id)
        document.clear_subtree(signature)
      end

      def select_containing_signature(document, signatures, signature_id)
        if signature_id
          signature = signatures.find do |candidate|
            document.element_id(candidate) == signature_id
          end
          unless signature
            raise Canon::Error,
                  "No ds:Signature element with Id #{signature_id.inspect}"
          end

          return signature
        end

        case signatures.length
        when 0
          raise Canon::Error,
                "enveloped-signature transform requires a ds:Signature element"
        when 1
          signatures.first
        else
          raise Canon::Error,
                "Multiple ds:Signature elements found; pass signature_id: " \
                "to select the containing signature"
        end
      end

      # An octet stream entering a node-set transform is parsed as XML
      # (XMLDSig 1.1 §4.4.3.2); the document's full tree becomes the
      # node-set.
      def as_node_set(document, stream)
        return [document, nil] if stream.nil?

        [XmlDocument.parse(stream).mark_document(comments: true), nil]
      end
    end
  end
end
