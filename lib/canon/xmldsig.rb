# frozen_string_literal: true

require "openssl"

module Canon
  # XMLDSig canonicalization and signing helpers (moxml/canon#448).
  #
  # The toolkit sits on canon's C14N processors and JCS canonicalizer and
  # exposes the pieces XML Signature (W3C XMLDSig 1.1) and JOSE signing
  # flows need without doing cryptography itself:
  #
  # * Reference processing — same-document URI dereferencing (`""`,
  #   `#id`, `#xpointer(/)`, `#xpointer(id('ID'))`), the standard
  #   transforms (`enveloped-signature`, Canonical XML 1.0 / 1.1,
  #   Exclusive C14N with InclusiveNamespaces PrefixList), and the
  #   digest (SHA-256 default; SHA-384, SHA-512, SHA-1 legacy).
  # * SignedInfo canonicalization — the signing input bytes for the
  #   SignatureValue, read from the signature's CanonicalizationMethod.
  # * JWS/JCS signing input and the RFC 7638 JWK thumbprint.
  #
  # XMLDSig node-set canonicalization preserves every whitespace text
  # node and comment exactly as parsed (the XPath data model); it does
  # not use Canon::Xml::C14n.canonicalize's comparison form, which
  # prunes ignorable blank runs. Signature verification (RSA, ECDSA,
  # HMAC) stays with the caller's OpenSSL code.
  module Xmldsig
    XMLDSIG_NS = "http://www.w3.org/2000/09/xmldsig#"
    EXC_C14N_NS = "http://www.w3.org/2001/10/xml-exc-c14n#"

    # Transform algorithm URIs (XMLDSig 1.1 §6.5, §6.6.4).
    ENVELOPED_SIGNATURE_URI =
      "http://www.w3.org/2000/09/xmldsig#enveloped-signature"
    C14N10_URI = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315"
    C14N10_WITH_COMMENTS_URI =
      "http://www.w3.org/TR/2001/REC-xml-c14n-20010315#WithComments"
    C14N11_URI = "http://www.w3.org/2006/12/xml-c14n11"
    C14N11_WITH_COMMENTS_URI =
      "http://www.w3.org/2006/12/xml-c14n11#WithComments"
    EXC_C14N_URI = "http://www.w3.org/2001/10/xml-exc-c14n#"
    EXC_C14N_WITH_COMMENTS_URI =
      "http://www.w3.org/2001/10/xml-exc-c14n#WithComments"

    # Canonicalization algorithm URIs accepted as methods and transforms.
    CANONICALIZATION_URIS = [
      C14N10_URI, C14N10_WITH_COMMENTS_URI,
      C14N11_URI, C14N11_WITH_COMMENTS_URI,
      EXC_C14N_URI, EXC_C14N_WITH_COMMENTS_URI
    ].freeze

    # DigestMethod algorithm URIs (XMLDSig 1.1 §6.2).
    DIGEST_SHA1_URI = "http://www.w3.org/2000/09/xmldsig#sha1"
    DIGEST_SHA256_URI = "http://www.w3.org/2001/04/xmlenc#sha256"
    DIGEST_SHA384_URI = "http://www.w3.org/2001/04/xmldsig-more#sha384"
    DIGEST_SHA512_URI = "http://www.w3.org/2001/04/xmlenc#sha512"

    # OpenSSL digest name => XMLDSig DigestMethod URI.
    DIGEST_METHOD_URIS = {
      "sha256" => DIGEST_SHA256_URI,
      "sha384" => DIGEST_SHA384_URI,
      "sha512" => DIGEST_SHA512_URI,
      "sha1" => DIGEST_SHA1_URI,
    }.freeze

    # DigestMethod URI => OpenSSL digest name.
    DIGEST_ALGORITHMS = DIGEST_METHOD_URIS.invert.freeze

    DEFAULT_DIGEST_ALGORITHM = :sha256

    autoload :Canonicalization, "canon/xmldsig/canonicalization"
    autoload :Hashing, "canon/xmldsig/hashing"
    autoload :Jws, "canon/xmldsig/jws"
    autoload :Reference, "canon/xmldsig/reference"
    autoload :SignedInfo, "canon/xmldsig/signed_info"
    autoload :XmlDocument, "canon/xmldsig/xml_document"

    module_function

    # The octet stream a Reference digests: dereference +uri+ against
    # +xml+, apply +transforms+ in order, and finish with the implicit
    # Canonical XML 1.0 conversion when the result is still a node-set
    # (XMLDSig 1.1 §4.4.3.2). A transform is an algorithm URI string or
    # a Hash `{ algorithm:, inclusive_ns_prefixes: }` (the
    # InclusiveNamespaces PrefixList of exclusive C14N; `prefix_list:`
    # is accepted as an alias for the key).
    def reference_octets(xml, uri: "", transforms: [], signature_id: nil)
      Reference.octets(xml, uri: uri, transforms: transforms,
                            signature_id: signature_id)
    end

    # The digest of {reference_octets}. +digest_algorithm+ is a name
    # (:sha256, :sha384, :sha512, :sha1; SHA-256 by default) or an
    # XMLDSig DigestMethod URI. +encoding+ is :hex (default), :base64
    # (the ds:DigestValue form), or :binary.
    def reference_digest(xml, uri: "", transforms: [],
                         digest_algorithm: DEFAULT_DIGEST_ALGORITHM,
                         signature_id: nil, encoding: :hex)
      Reference.digest(xml, uri: uri, transforms: transforms,
                            digest_algorithm: digest_algorithm,
                            signature_id: signature_id, encoding: encoding)
    end

    # Whether the Reference digest equals the base64 ds:DigestValue
    # text +digest_value+ (strictly decoded; XML whitespace ignored).
    def reference_matches?(xml, digest_value:, uri: "", transforms: [],
                           digest_algorithm: DEFAULT_DIGEST_ALGORITHM,
                           signature_id: nil)
      Reference.matches?(xml, digest_value: digest_value, uri: uri,
                              transforms: transforms,
                              digest_algorithm: digest_algorithm,
                              signature_id: signature_id)
    end

    # The canonicalized ds:SignedInfo signing input: the element, its
    # descendants and their attribute and namespace nodes (namespaces
    # inherited from ancestors included), canonicalized per the
    # signature's CanonicalizationMethod.
    def signed_info_octets(xml, signature_id: nil)
      SignedInfo.octets(xml, signature_id: signature_id)
    end

    # The digest of {signed_info_octets} with +digest_algorithm+ (a name
    # or DigestMethod URI) in +encoding+ (:hex default, :base64,
    # :binary). Use the hash of the signature's SignatureMethod.
    def signed_info_digest(xml, digest_algorithm: DEFAULT_DIGEST_ALGORITHM,
                           signature_id: nil, encoding: :hex)
      SignedInfo.digest(xml, digest_algorithm: digest_algorithm,
                             signature_id: signature_id, encoding: encoding)
    end

    # RFC 7515 §2 BASE64URL: base64url without padding.
    def base64url(bytes)
      Jws.base64url(bytes)
    end

    # Decode a base64url value (padding optional); malformed input
    # raises Canon::Error.
    def base64url_decode(value)
      Jws.base64url_decode(value)
    end

    # The RFC 7515 §5.1 JWS Signing Input over the JCS-canonicalized
    # protected header. A Hash/Array payload is JCS-canonicalized; a
    # String payload is the raw payload octets.
    def jcs_signing_input(header, payload)
      Jws.jcs_signing_input(header, payload)
    end

    # The RFC 7638 JWK thumbprint: the unpadded base64url digest of the
    # JCS-canonicalized object holding only the required members for the
    # key's kty, with +digest+ (SHA-256 by default).
    def jwk_thumbprint(jwk_hash, digest: DEFAULT_DIGEST_ALGORITHM)
      Jws.jwk_thumbprint(jwk_hash, digest: digest)
    end
  end
end
