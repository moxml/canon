# frozen_string_literal: true

require "spec_helper"
require "openssl"

# Vectors and provenance (moxml/canon#448):
#
# * RFC 7638 §3.1 RSA JWK example and its thumbprint
#   NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs (RFC 7638 text).
# * The EC/OKP/oct thumbprints, the SHA-384/SHA-512 thumbprints and the
#   JWS base64url literals were computed independently with Python
#   json.dumps(..., sort_keys=True, separators=(",", ":")) + hashlib +
#   base64.urlsafe_b64encode (RFC 7638 §3, RFC 7515 §2).
# * The SignedInfo C14N 1.0 and exclusive canonical forms marked
#   "libxml2 oracle" are libxml2's element-subtree C14N output (lxml
#   6.0.2 etree.tostring(signed_info, method="c14n"[, exclusive=True])).
# * Reference digests are pinned as the SHA-256 of the canonical bytes,
#   computed independently with Python hashlib.
module XmldsigVectors
  XMLDSIG_NS = "http://www.w3.org/2000/09/xmldsig#"
  EXC_C14N_NS = "http://www.w3.org/2001/10/xml-exc-c14n#"
  ENVELOPED_URI = "http://www.w3.org/2000/09/xmldsig#enveloped-signature"
  C14N10 = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315"
  C14N10_WITH_COMMENTS =
    "http://www.w3.org/TR/2001/REC-xml-c14n-20010315#WithComments"
  C14N11 = "http://www.w3.org/2006/12/xml-c14n11"
  C14N11_WITH_COMMENTS = "http://www.w3.org/2006/12/xml-c14n11#WithComments"
  EXC = "http://www.w3.org/2001/10/xml-exc-c14n#"
  EXC_WITH_COMMENTS = "http://www.w3.org/2001/10/xml-exc-c14n#WithComments"
  RSA_SHA256 = "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"
  SHA256_URI = "http://www.w3.org/2001/04/xmlenc#sha256"

  # Compact envelope with an enveloped ds:Signature; no whitespace text
  # nodes between elements.
  ENVELOPED_DOC = [
    %(<Envelope xmlns:ds="#{XMLDSIG_NS}">),
    "<Body><Message>Hello</Message></Body>",
    '<ds:Signature Id="sig1">',
    "<ds:SignedInfo>",
    %(<ds:CanonicalizationMethod Algorithm="#{C14N10}"></ds:CanonicalizationMethod>),
    %(<ds:SignatureMethod Algorithm="#{RSA_SHA256}"></ds:SignatureMethod>),
    '<ds:Reference URI=""><ds:DigestMethod ' \
    'Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"></ds:DigestMethod>' \
    "<ds:DigestValue>AAAA</ds:DigestValue></ds:Reference>",
    "</ds:SignedInfo>",
    "<ds:SignatureValue>AAAA</ds:SignatureValue>",
    "</ds:Signature>",
    "</Envelope>",
  ].join.freeze

  ENVELOPED_INCLUSIVE =
    "<Envelope xmlns:ds=\"#{XMLDSIG_NS}\"><Body><Message>Hello</Message></Body></Envelope>".freeze
  ENVELOPED_EXCLUSIVE =
    "<Envelope><Body><Message>Hello</Message></Body></Envelope>"

  # Whitespace between elements is part of the XPath data model: the
  # text nodes before and after the removed Signature both remain.
  WHITESPACE_DOC =
    "<Envelope xmlns:ds=\"#{XMLDSIG_NS}\">\n  <Body>Hi</Body>\n  <ds:Signature Id=\"s\"><ds:SignatureValue>x</ds:SignatureValue></ds:Signature>\n</Envelope>".freeze
  WHITESPACE_INCLUSIVE =
    "<Envelope xmlns:ds=\"#{XMLDSIG_NS}\">\n  <Body>Hi</Body>\n  \n</Envelope>".freeze
  WHITESPACE_EXCLUSIVE =
    "<Envelope>\n  <Body>Hi</Body>\n  \n</Envelope>"

  ID_DOC =
    %(<Root xmlns:x="urn:x"><Data Id="data"><x:Item>one</x:Item>) +
    "<!-- c --></Data><Other>two</Other></Root>"
  # libxml2 oracle (with_comments=False) — comments removed at
  # dereference for the shortname XPointer (§4.4.3.3).
  ID_C14N10 =
    %(<Data xmlns:x="urn:x" Id="data"><x:Item>one</x:Item></Data>)
  ID_EXC =
    %(<Data Id="data"><x:Item xmlns:x="urn:x">one</x:Item></Data>)
  ID_C14N10_COMMENTS =
    %(<Data xmlns:x="urn:x" Id="data"><x:Item>one</x:Item><!-- c -->) +
    "</Data>"
  ID_EXC_COMMENTS =
    %(<Data Id="data"><x:Item xmlns:x="urn:x">one</x:Item><!-- c -->) +
    "</Data>"

  COMMENTS_DOC = "<Root><!-- c1 --><Data>x</Data><!-- c2 --></Root>"
  COMMENTS_WHOLE = "<Root><!-- c1 --><Data>x</Data><!-- c2 --></Root>"
  NO_COMMENTS_WHOLE = "<Root><Data>x</Data></Root>"

  TWO_SIG_DOC = [
    %(<Doc xmlns:ds="#{XMLDSIG_NS}"><Content>data</Content>),
    '<ds:Signature Id="sig1"><ds:SignatureValue>1</ds:SignatureValue></ds:Signature>',
    '<ds:Signature Id="sig2"><ds:SignatureValue>2</ds:SignatureValue></ds:Signature>',
    "</Doc>",
  ].join.freeze

  REFERENCE_XML =
    '<ds:Reference URI="#data"><ds:DigestMethod ' \
    'Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"></ds:DigestMethod>' \
    "<ds:DigestValue>abc</ds:DigestValue></ds:Reference>"

  module_function

  def canonicalization_method(uri, children: "")
    "<ds:CanonicalizationMethod Algorithm=\"#{uri}\">#{children}</ds:CanonicalizationMethod>"
  end

  def signature_method(uri = RSA_SHA256)
    %(<ds:SignatureMethod Algorithm="#{uri}"></ds:SignatureMethod>)
  end

  def signed_info_body(uri, method_children: "", sig_method: RSA_SHA256)
    canonicalization_method(uri, children: method_children) +
      signature_method(sig_method) +
      REFERENCE_XML
  end

  # The envelope document inherited by the SignedInfo apex: default
  # namespace urn:envelope, ds and x prefixes.
  def envelope_document(signed_info_body,
                        signature_attrs: ' Id="sig1"',
                        signed_info_attrs: "")
    %(<Envelope xmlns="urn:envelope" xmlns:ds="#{XMLDSIG_NS}" xmlns:x="urn:x">) +
      %(<ds:Signature#{signature_attrs}>) +
      %(<ds:SignedInfo#{signed_info_attrs}>#{signed_info_body}</ds:SignedInfo>) +
      "<ds:SignatureValue>xx</ds:SignatureValue>" \
      "</ds:Signature></Envelope>"
  end

  # C14N 1.0 canonical form of the SignedInfo subtree — libxml2 oracle.
  def signed_info_c14n10_oracle
    "<ds:SignedInfo xmlns=\"urn:envelope\" xmlns:ds=\"#{XMLDSIG_NS}\" xmlns:x=\"urn:x\"><ds:CanonicalizationMethod Algorithm=\"#{C14N10}\"></ds:CanonicalizationMethod>#{signature_method}#{REFERENCE_XML}</ds:SignedInfo>"
  end

  # Exclusive C14N canonical form of the SignedInfo subtree — libxml2
  # oracle; the CanonicalizationMethod Algorithm attribute is
  # SignedInfo content.
  def signed_info_exc_oracle(algorithm_uri: EXC)
    "<ds:SignedInfo xmlns:ds=\"#{XMLDSIG_NS}\">#{canonicalization_method(algorithm_uri)}#{signature_method}#{REFERENCE_XML}</ds:SignedInfo>"
  end
end

RSpec.describe Canon::Xmldsig do
  let(:v) { XmldsigVectors }

  describe "algorithm identifiers" do
    it "names the transform and canonicalization URIs of XMLDSig 1.1" do
      expect(described_class::ENVELOPED_SIGNATURE_URI).to eq(v::ENVELOPED_URI)
      expect(described_class::C14N10_URI).to eq(v::C14N10)
      expect(described_class::C14N10_WITH_COMMENTS_URI)
        .to eq(v::C14N10_WITH_COMMENTS)
      expect(described_class::C14N11_URI).to eq(v::C14N11)
      expect(described_class::C14N11_WITH_COMMENTS_URI)
        .to eq(v::C14N11_WITH_COMMENTS)
      expect(described_class::EXC_C14N_URI).to eq(v::EXC)
      expect(described_class::EXC_C14N_WITH_COMMENTS_URI)
        .to eq(v::EXC_WITH_COMMENTS)
      expect(described_class::CANONICALIZATION_URIS)
        .to contain_exactly(v::C14N10, v::C14N10_WITH_COMMENTS,
                            v::C14N11, v::C14N11_WITH_COMMENTS,
                            v::EXC, v::EXC_WITH_COMMENTS)
    end

    it "maps digest algorithm names to XMLDSig DigestMethod URIs" do
      expect(described_class::DIGEST_METHOD_URIS).to eq(
        "sha256" => v::SHA256_URI,
        "sha384" => "http://www.w3.org/2001/04/xmldsig-more#sha384",
        "sha512" => "http://www.w3.org/2001/04/xmlenc#sha512",
        "sha1" => "http://www.w3.org/2000/09/xmldsig#sha1",
      )
      expect(described_class::DEFAULT_DIGEST_ALGORITHM).to eq(:sha256)
    end
  end

  describe "Reference transforms and digests" do
    it "removes the enveloped Signature with Inclusive C14N 1.1" do
      octets = described_class.reference_octets(
        v::ENVELOPED_DOC,
        uri: "",
        transforms: [v::ENVELOPED_URI, v::C14N11],
      )
      expect(octets).to eq(v::ENVELOPED_INCLUSIVE)
    end

    it "renders the exclusive C14N form of the enveloped document" do
      octets = described_class.reference_octets(
        v::ENVELOPED_DOC,
        uri: "",
        transforms: [v::ENVELOPED_URI, v::EXC],
      )
      expect(octets).to eq(v::ENVELOPED_EXCLUSIVE)
    end

    it "defaults a node-set result to Canonical XML 1.0 (no transform)" do
      octets = described_class.reference_octets(
        v::ENVELOPED_DOC,
        uri: "",
        transforms: [v::ENVELOPED_URI],
      )
      expect(octets).to eq(v::ENVELOPED_INCLUSIVE)
    end

    it "defaults a transform-less null reference to Canonical XML 1.0" do
      xml = %(<Envelope xmlns:ds="#{v::XMLDSIG_NS}"><Body>Hi</Body></Envelope>)
      expect(described_class.reference_octets(xml, uri: ""))
        .to eq(xml)
    end

    it "preserves whitespace text nodes around the removed Signature" do
      octets = described_class.reference_octets(
        v::WHITESPACE_DOC,
        uri: "",
        transforms: [v::ENVELOPED_URI, v::C14N10],
      )
      expect(octets).to eq(v::WHITESPACE_INCLUSIVE)
      expect(described_class.reference_octets(
               v::WHITESPACE_DOC,
               uri: "",
               transforms: [v::ENVELOPED_URI, v::EXC],
             )).to eq(v::WHITESPACE_EXCLUSIVE)
    end

    it "keeps whitespace significance in the digest" do
      spaced = "<Root><A>x</A> <B>y</B></Root>"
      tight = "<Root><A>x</A><B>y</B></Root>"
      expect(described_class.reference_digest(spaced, uri: "",
                                                      transforms: [v::C14N11]))
        .not_to eq(described_class.reference_digest(
                     tight, uri: "", transforms: [v::C14N11]
                   ))
    end

    it "canonicalizes a #id element subtree inclusively (libxml2 oracle)" do
      octets = described_class.reference_octets(
        v::ID_DOC,
        uri: "#data",
        transforms: [v::C14N11],
      )
      expect(octets).to eq(v::ID_C14N10)
    end

    it "canonicalizes a #id element subtree exclusively (libxml2 oracle)" do
      octets = described_class.reference_octets(
        v::ID_DOC,
        uri: "#data",
        transforms: [v::EXC],
      )
      expect(octets).to eq(v::ID_EXC)
    end

    it "applies the InclusiveNamespaces PrefixList to exclusive C14N" do
      octets = described_class.reference_octets(
        v::ID_DOC,
        uri: "#data",
        transforms: [{ algorithm: v::EXC, inclusive_ns_prefixes: ["x"] }],
      )
      expect(octets).to eq(v::ID_C14N10)
      expect(described_class.reference_octets(
               v::ID_DOC,
               uri: "#data",
               transforms: [{ "algorithm" => v::EXC, "prefix_list" => "x" }],
             )).to eq(v::ID_C14N10)
    end

    it "removes comments at dereference for null and shortname URIs" do
      expect(described_class.reference_octets(
               v::ID_DOC,
               uri: "#data",
               transforms: [v::C14N10_WITH_COMMENTS],
             )).to eq(v::ID_C14N10)
      expect(described_class.reference_octets(
               v::ID_DOC,
               uri: "#data",
               transforms: [v::EXC_WITH_COMMENTS],
             )).to eq(v::ID_EXC)
      expect(described_class.reference_octets(
               v::COMMENTS_DOC,
               uri: "",
               transforms: [v::C14N10_WITH_COMMENTS],
             )).to eq(v::NO_COMMENTS_WHOLE)
    end

    it "keeps comments for xpointer(id('...')) and xpointer(/) (libxml2 oracle)" do
      expect(described_class.reference_octets(
               v::ID_DOC,
               uri: "#xpointer(id('data'))",
               transforms: [v::C14N10_WITH_COMMENTS],
             )).to eq(v::ID_C14N10_COMMENTS)
      expect(described_class.reference_octets(
               v::ID_DOC,
               uri: '#xpointer(id("data"))',
               transforms: [v::EXC_WITH_COMMENTS],
             )).to eq(v::ID_EXC_COMMENTS)
      expect(described_class.reference_octets(
               v::COMMENTS_DOC,
               uri: "#xpointer(/)",
               transforms: [v::C14N10_WITH_COMMENTS],
             )).to eq(v::COMMENTS_WHOLE)
      expect(described_class.reference_octets(
               v::COMMENTS_DOC,
               uri: "#xpointer(/)",
               transforms: [v::C14N10],
             )).to eq(v::NO_COMMENTS_WHOLE)
    end

    it "resolves xml:id, id and ID attributes" do
      xml_id_doc = %(<Root xmlns:x="urn:x"><Data xml:id="xdata">) +
        "<x:Item>one</x:Item></Data></Root>"
      expect(described_class.reference_octets(
               xml_id_doc,
               uri: "#xdata",
               transforms: [v::C14N11],
             )).to eq(%(<Data xmlns:x="urn:x" xml:id="xdata">) +
                      "<x:Item>one</x:Item></Data>")
      expect(described_class.reference_octets(
               '<R><D id="lower">l</D><E ID="upper">u</E></R>',
               uri: "#lower",
               transforms: [v::C14N11],
             )).to eq('<D id="lower">l</D>')
      expect(described_class.reference_octets(
               '<R><D id="lower">l</D><E ID="upper">u</E></R>',
               uri: "#upper",
               transforms: [v::C14N11],
             )).to eq('<E ID="upper">u</E>')
    end

    it "parses octets back to a node-set for a later transform" do
      xml = %(<Root xmlns:a="urn:a" xmlns:b="urn:b"><a:Child b:attr="1"></a:Child></Root>)
      octets = described_class.reference_octets(
        xml,
        transforms: [v::C14N11, v::EXC],
      )
      expect(octets).to eq(
        "<Root><a:Child xmlns:a=\"urn:a\" xmlns:b=\"urn:b\" " \
        "b:attr=\"1\"></a:Child></Root>",
      )
    end

    it "removes only the selected Signature in a multi-signature document" do
      octets = described_class.reference_octets(
        v::TWO_SIG_DOC,
        uri: "",
        transforms: [v::ENVELOPED_URI, v::C14N10],
        signature_id: "sig1",
      )
      expect(octets).to eq(
        "<Doc xmlns:ds=\"#{v::XMLDSIG_NS}\"><Content>data</Content><ds:Signature Id=\"sig2\"><ds:SignatureValue>2</ds:SignatureValue></ds:Signature></Doc>",
      )
      octets = described_class.reference_octets(
        v::TWO_SIG_DOC,
        uri: "",
        transforms: [v::ENVELOPED_URI, v::C14N10],
        signature_id: "sig2",
      )
      expect(octets).to eq(
        "<Doc xmlns:ds=\"#{v::XMLDSIG_NS}\"><Content>data</Content><ds:Signature Id=\"sig1\"><ds:SignatureValue>1</ds:SignatureValue></ds:Signature></Doc>",
      )
    end

    it "accepts a single transform description" do
      expect(described_class.reference_octets(v::ENVELOPED_DOC,
                                              transforms: v::ENVELOPED_URI))
        .to eq(v::ENVELOPED_INCLUSIVE)
    end

    it "raises on unsupported transforms and malformed descriptions" do
      expect do
        described_class.reference_octets(
          "<R><A>1</A></R>", transforms: ["http://example.org/xslt"]
        )
      end.to raise_error(Canon::Error, /Unsupported transform algorithm/)
      expect do
        described_class.reference_octets(
          "<R><A>1</A></R>", transforms: [{ inclusive_ns_prefixes: ["a"] }]
        )
      end.to raise_error(Canon::Error, /no algorithm/)
      expect do
        described_class.reference_octets(
          "<R><A>1</A></R>", transforms: [42]
        )
      end.to raise_error(Canon::Error, /Unsupported transform description/)
      expect do
        described_class.reference_octets(
          v::ID_DOC,
          uri: "#data",
          transforms: [{ algorithm: v::C14N11, inclusive_ns_prefixes: ["x"] }],
        )
      end.to raise_error(Canon::Error, /InclusiveNamespaces PrefixList/)
      expect do
        described_class.reference_octets(
          v::ID_DOC,
          uri: "#data",
          transforms: [{ algorithm: v::EXC, inclusive_ns_prefixes: 5 }],
        )
      end.to raise_error(Canon::Error, /inclusive_ns_prefixes/)
    end

    it "raises on unsupported Reference URIs and missing IDs" do
      expect do
        described_class.reference_octets(v::ID_DOC, uri: "#missing")
      end.to raise_error(Canon::Error, /No element with ID "missing"/)
      expect do
        described_class.reference_octets(v::ID_DOC,
                                         uri: "https://example.org/doc.xml")
      end.to raise_error(Canon::Error, /same-document references/)
      expect do
        described_class.reference_octets(v::ID_DOC, uri: "#xpointer(//Data)")
      end.to raise_error(Canon::Error, /Unsupported XPointer/)
      expect do
        described_class.reference_octets(v::ID_DOC, uri: "#")
      end.to raise_error(Canon::Error, /Invalid Reference URI/)
      expect do
        described_class.reference_octets(v::ID_DOC, uri: 7)
      end.to raise_error(Canon::Error, /URI must be a String/)
      expect do
        described_class.reference_octets(nil)
      end.to raise_error(Canon::Error, /XML input must be a String/)
    end

    it "raises when the enveloped-signature transform has no unique Signature" do
      expect do
        described_class.reference_octets(
          "<R><A>1</A></R>",
          uri: "",
          transforms: [v::ENVELOPED_URI],
        )
      end.to raise_error(Canon::Error, /requires a ds:Signature/)
      expect do
        described_class.reference_octets(
          v::TWO_SIG_DOC,
          uri: "",
          transforms: [v::ENVELOPED_URI],
        )
      end.to raise_error(Canon::Error, /Multiple ds:Signature/)
      expect do
        described_class.reference_octets(
          v::TWO_SIG_DOC,
          uri: "",
          transforms: [v::ENVELOPED_URI],
          signature_id: "nope",
        )
      end.to raise_error(Canon::Error, /No ds:Signature element with Id/)
    end

    it "computes the enveloped reference digest (SHA-256 KAT)" do
      # sha256("<Envelope xmlns:ds=...><Body><Message>Hello</Message>
      # </Body></Envelope>"), computed independently.
      expect(described_class.reference_digest(
               v::ENVELOPED_DOC,
               uri: "",
               transforms: [v::ENVELOPED_URI, v::C14N11],
             )).to eq(
               "8e2abc153682642c4838ee024efcc325e175a64c95062ce13ba7f549b7829312",
             )
      expect(described_class.reference_digest(
               v::ENVELOPED_DOC,
               uri: "",
               transforms: [v::ENVELOPED_URI, v::EXC],
             )).to eq(
               "9ca278bc6fe9636e606ec0789f32a1e0de318fcfb3bbabad37178b45844a0b58",
             )
      expect(described_class.reference_digest(
               v::ENVELOPED_DOC,
               uri: "",
               transforms: [v::ENVELOPED_URI, v::EXC],
               encoding: :base64,
             )).to eq("nKJ4vG/pY25gbsB4nzKh4N4xj8+zu6utNxeLRYRKC1g=")
    end

    it "resolves digest algorithms by name and DigestMethod URI" do
      octets = described_class.reference_octets(
        v::ENVELOPED_DOC,
        uri: "",
        transforms: [v::ENVELOPED_URI, v::EXC],
      )
      %i[sha256 sha384 sha512 sha1].each do |name|
        expect(described_class.reference_digest(
                 v::ENVELOPED_DOC,
                 uri: "",
                 transforms: [v::ENVELOPED_URI, v::EXC],
                 digest_algorithm: name,
               )).to eq(OpenSSL::Digest.hexdigest(name.to_s, octets))
      end
      expect(described_class.reference_digest(
               v::ENVELOPED_DOC,
               uri: "",
               transforms: [v::ENVELOPED_URI, v::EXC],
               digest_algorithm: v::SHA256_URI,
             )).to eq(
               described_class.reference_digest(
                 v::ENVELOPED_DOC,
                 uri: "",
                 transforms: [v::ENVELOPED_URI, v::EXC],
               ),
             )
      expect(described_class.reference_digest(
               v::ENVELOPED_DOC,
               uri: "",
               transforms: [v::ENVELOPED_URI, v::EXC],
               digest_algorithm: "SHA-512",
             )).to eq(OpenSSL::Digest.hexdigest("sha512", octets))
      expect do
        described_class.reference_digest(
          v::ENVELOPED_DOC, digest_algorithm: :md5
        )
      end.to raise_error(Canon::Error, /Unsupported digest algorithm/)
      expect do
        described_class.reference_digest(
          v::ENVELOPED_DOC, encoding: :base85
        )
      end.to raise_error(Canon::Error, /Unsupported digest encoding/)
    end

    it "encodes raw digest bytes as :binary" do
      raw = described_class.reference_digest(
        v::ENVELOPED_DOC,
        uri: "",
        transforms: [v::ENVELOPED_URI, v::EXC],
        encoding: :binary,
      )
      expect(raw.bytesize).to eq(32)
      expect(raw.unpack1("H*")).to eq(
        "9ca278bc6fe9636e606ec0789f32a1e0de318fcfb3bbabad37178b45844a0b58",
      )
    end

    it "matches and refuses ds:DigestValue base64 text" do
      args = {
        uri: "",
        transforms: [v::ENVELOPED_URI, v::EXC],
      }
      value = "nKJ4vG/pY25gbsB4nzKh4N4xj8+zu6utNxeLRYRKC1g="
      expect(described_class.reference_matches?(v::ENVELOPED_DOC,
                                                digest_value: value, **args))
        .to be(true)
      expect(described_class.reference_matches?(
               v::ENVELOPED_DOC,
               digest_value: " nKJ4vG/pY25gbsB4nzKh4N4xj8+zu6utNxeLRYRKC1g=\n",
               **args,
             )).to be(true)
      expect(described_class.reference_matches?(
               v::ENVELOPED_DOC,
               digest_value: "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=",
               **args,
             )).to be(false)
      expect do
        described_class.reference_matches?(v::ENVELOPED_DOC,
                                           digest_value: "not base64!!",
                                           **args)
      end.to raise_error(Canon::Error, /Invalid base64 DigestValue/)
      expect do
        described_class.reference_matches?(v::ENVELOPED_DOC,
                                           digest_value: nil, **args)
      end.to raise_error(Canon::Error, /DigestValue must be a String/)
    end

    it "is a fixed point for inclusive and exclusive canonicalization" do
      xml = %(<Root xmlns:a="urn:a"><a:Child>t</a:Child></Root>)
      [v::C14N11, v::EXC].each do |algorithm|
        once = described_class.reference_octets(
          xml, uri: "", transforms: [algorithm]
        )
        twice = described_class.reference_octets(
          once, uri: "", transforms: [algorithm]
        )
        expect(twice).to eq(once)
      end
    end

    it "ignores attribute order in the canonical octets and digest" do
      first = %(<Data Id="d" a="1" b="2">t</Data>)
      second = %(<Data b="2" a="1" Id="d">t</Data>)
      expect(described_class.reference_octets(
               first, uri: "#d", transforms: [v::C14N11]
             )).to eq(described_class.reference_octets(
                        second, uri: "#d", transforms: [v::C14N11]
                      ))
      expect(described_class.reference_digest(
               first, uri: "#d", transforms: [v::C14N11]
             )).to eq(described_class.reference_digest(
                        second, uri: "#d", transforms: [v::C14N11]
                      ))
    end
  end

  describe "SignedInfo canonicalization" do
    it "canonicalizes per C14N 1.0 with inherited namespaces (libxml2 oracle)" do
      doc = v.envelope_document(v.signed_info_body(v::C14N10))
      expect(described_class.signed_info_octets(doc))
        .to eq(v.signed_info_c14n10_oracle)
    end

    it "canonicalizes per C14N 1.1 with inherited namespaces" do
      doc = v.envelope_document(v.signed_info_body(v::C14N11))
      expected = v.signed_info_c14n10_oracle.sub(v::C14N10, v::C14N11)
      expect(described_class.signed_info_octets(doc)).to eq(expected)
    end

    it "canonicalizes per exclusive C14N (libxml2 oracle)" do
      doc = v.envelope_document(v.signed_info_body(v::EXC))
      expect(described_class.signed_info_octets(doc))
        .to eq(v.signed_info_exc_oracle)
    end

    it "applies the InclusiveNamespaces PrefixList of the method" do
      method_children = "<ec:InclusiveNamespaces xmlns:ec=\"#{v::EXC_C14N_NS}\" PrefixList=\"x\"></ec:InclusiveNamespaces>"
      doc = v.envelope_document(
        v.signed_info_body(v::EXC, method_children: method_children),
      )
      expected =
        "<ds:SignedInfo xmlns:ds=\"#{v::XMLDSIG_NS}\" xmlns:x=\"urn:x\">#{v.canonicalization_method(v::EXC, children: method_children)}#{v.signature_method}#{v::REFERENCE_XML}</ds:SignedInfo>"
      expect(described_class.signed_info_octets(doc)).to eq(expected)
    end

    it "handles #default and multi-token PrefixList values" do
      method_children =
        "<ec:InclusiveNamespaces xmlns:ec=\"#{v::EXC_C14N_NS}\" PrefixList=\"  #default   x \"></ec:InclusiveNamespaces>"
      doc = v.envelope_document(
        v.signed_info_body(v::EXC, method_children: method_children),
      )
      expected =
        "<ds:SignedInfo xmlns=\"urn:envelope\" xmlns:ds=\"#{v::XMLDSIG_NS}\" xmlns:x=\"urn:x\">#{v.canonicalization_method(v::EXC, children: method_children)}#{v.signature_method}#{v::REFERENCE_XML}</ds:SignedInfo>"
      expect(described_class.signed_info_octets(doc)).to eq(expected)
    end

    it "inherits xml:lang, xml:space and xml:base under C14N 1.1, not xml:id" do
      doc = "<Root xml:base=\"http://example.org/base/\" xml:lang=\"en\" xml:id=\"rootid\" xml:space=\"preserve\" xmlns:ds=\"#{v::XMLDSIG_NS}\"><ds:Signature Id=\"s\"><ds:SignedInfo>#{v.signed_info_body(v::C14N11)}</ds:SignedInfo></ds:Signature></Root>"
      expected =
        "<ds:SignedInfo xmlns:ds=\"#{v::XMLDSIG_NS}\" xml:base=\"http://example.org/base/\" xml:lang=\"en\" xml:space=\"preserve\">#{v.canonicalization_method(v::C14N11)}#{v.signature_method}#{v::REFERENCE_XML}</ds:SignedInfo>"
      expect(described_class.signed_info_octets(doc)).to eq(expected)
      expect(described_class.signed_info_octets(doc)).not_to include("rootid")
    end

    it "joins an apex xml:base with omitted ancestor bases (C14N 1.1 §2.4)" do
      doc = "<Root xml:base=\"http://example.org/base/\" xml:lang=\"en\" xmlns:ds=\"#{v::XMLDSIG_NS}\"><ds:Signature><ds:SignedInfo Id=\"si\" xml:base=\"/sub/\">#{v.signed_info_body(v::C14N11)}</ds:SignedInfo></ds:Signature></Root>"
      expected =
        "<ds:SignedInfo xmlns:ds=\"#{v::XMLDSIG_NS}\" Id=\"si\" xml:base=\"http://example.org/sub/\" xml:lang=\"en\">#{v.canonicalization_method(v::C14N11)}#{v.signature_method}#{v::REFERENCE_XML}</ds:SignedInfo>"
      expect(described_class.signed_info_octets(doc)).to eq(expected)
    end

    it "does not inherit xml:* attributes under C14N 1.0" do
      doc = "<Root xml:base=\"http://example.org/base/\" xml:lang=\"en\" xmlns:ds=\"#{v::XMLDSIG_NS}\"><ds:Signature><ds:SignedInfo>#{v.signed_info_body(v::C14N10)}</ds:SignedInfo></ds:Signature></Root>"
      expected =
        "<ds:SignedInfo xmlns:ds=\"#{v::XMLDSIG_NS}\">#{v.canonicalization_method(v::C14N10)}#{v.signature_method}#{v::REFERENCE_XML}</ds:SignedInfo>"
      expect(described_class.signed_info_octets(doc)).to eq(expected)
    end

    it "renders comments only for the WithComments methods" do
      body = ->(uri) {
        "#{v.canonicalization_method(uri)}<!-- note -->#{v.signature_method}#{v::REFERENCE_XML}"
      }
      commented_doc = "<ds:Signature xmlns:ds=\"#{v::XMLDSIG_NS}\"><ds:SignedInfo>#{body.call(v::C14N11_WITH_COMMENTS)}</ds:SignedInfo></ds:Signature>"
      plain_doc = "<ds:Signature xmlns:ds=\"#{v::XMLDSIG_NS}\"><ds:SignedInfo>#{body.call(v::C14N11)}</ds:SignedInfo></ds:Signature>"
      expect(described_class.signed_info_octets(commented_doc)).to eq(
        "<ds:SignedInfo xmlns:ds=\"#{v::XMLDSIG_NS}\">#{v.canonicalization_method(v::C14N11_WITH_COMMENTS)}<!-- note -->#{v.signature_method}#{v::REFERENCE_XML}</ds:SignedInfo>",
      )
      expect(described_class.signed_info_octets(plain_doc)).not_to include("note")
    end

    it "accepts a SignedInfo fragment as the document root" do
      xml = "<ds:SignedInfo xmlns:ds=\"#{v::XMLDSIG_NS}\">#{v.signed_info_body(v::C14N10)}</ds:SignedInfo>"
      expect(described_class.signed_info_octets(xml)).to eq(
        "<ds:SignedInfo xmlns:ds=\"#{v::XMLDSIG_NS}\">#{v.canonicalization_method(v::C14N10)}#{v.signature_method}#{v::REFERENCE_XML}</ds:SignedInfo>",
      )
    end

    it "selects the SignedInfo by signature_id among several signatures" do
      doc = "<Envelope xmlns:ds=\"#{v::XMLDSIG_NS}\"><ds:Signature Id=\"one\"><ds:SignedInfo>#{v.signed_info_body(v::C14N10)}</ds:SignedInfo></ds:Signature><ds:Signature Id=\"two\"><ds:SignedInfo>#{v.signed_info_body(v::C14N10, sig_method: 'urn:other')}</ds:SignedInfo></ds:Signature></Envelope>"
      expect(described_class.signed_info_octets(doc, signature_id: "two"))
        .to include("urn:other")
      expect(described_class.signed_info_octets(doc))
        .to include(v::RSA_SHA256)
      expect do
        described_class.signed_info_octets(doc, signature_id: "three")
      end.to raise_error(Canon::Error, /No ds:Signature element with Id/)
    end

    it "computes the SignedInfo digest (SHA-256 KAT) in hex, base64 and SHA-512" do
      doc = v.envelope_document(v.signed_info_body(v::C14N10))
      expect(described_class.signed_info_digest(doc)).to eq(
        "e597738e776fcb891af4e19b749d836e1bdddf27f40826daae8673284fe1681a",
      )
      expect(described_class.signed_info_digest(doc, encoding: :base64)).to eq(
        "5Zdzjndvy4ka9OGbdJ2Dbhvd3yf0CCbaroZzKE/haBo=",
      )
      expect(described_class.signed_info_digest(
               doc, digest_algorithm: :sha512
             )).to eq(
               "6566cfa3455f5f5edfe1c8b951d0d7cd41cf4084a9ad31e0d81ab8d9e83daafb" \
               "bed7f1fb549093ca9e3ecd0f7ea2e53881becb5beb938481cbc7f6d026107cd3",
             )
      expect(described_class.signed_info_digest(doc, encoding: :binary).bytesize)
        .to eq(32)
    end

    it "raises on missing or malformed SignedInfo structures" do
      expect do
        described_class.signed_info_octets("<Root/>")
      end.to raise_error(Canon::Error, /No ds:SignedInfo/)
      expect do
        described_class.signed_info_octets(
          %(<ds:SignedInfo xmlns:ds="#{v::XMLDSIG_NS}"></ds:SignedInfo>),
        )
      end.to raise_error(Canon::Error, /no ds:CanonicalizationMethod/)
      expect do
        described_class.signed_info_octets(
          %(<ds:SignedInfo xmlns:ds="#{v::XMLDSIG_NS}">) +
          "<ds:CanonicalizationMethod></ds:CanonicalizationMethod>" \
          "</ds:SignedInfo>",
        )
      end.to raise_error(Canon::Error, /no Algorithm attribute/)
      expect do
        described_class.signed_info_octets(
          "<ds:SignedInfo xmlns:ds=\"#{v::XMLDSIG_NS}\"><ds:CanonicalizationMethod Algorithm=\"http://example.org/c14n\"></ds:CanonicalizationMethod></ds:SignedInfo>",
        )
      end.to raise_error(Canon::Error, /Unsupported canonicalization algorithm/)
    end
  end

  describe "JWS/JCS signing input and base64url" do
    it "encodes and decodes base64url without padding" do
      expect(described_class.base64url("hello")).to eq("aGVsbG8")
      expect(described_class.base64url("\xFF\xFE".b)).to eq("__4")
      expect(described_class.base64url("")).to eq("")
      expect(described_class.base64url_decode("aGVsbG8")).to eq("hello")
      expect(described_class.base64url_decode("__4")).to eq("\xFF\xFE".b)
      expect(described_class.base64url_decode("aGk")).to eq("hi")
      expect(described_class.base64url_decode("aGk=")).to eq("hi")
      expect do
        described_class.base64url_decode("a")
      end.to raise_error(Canon::Error, /Invalid base64url/)
      expect do
        described_class.base64url_decode("not!base64")
      end.to raise_error(Canon::Error, /Invalid base64url/)
      expect do
        described_class.base64url_decode(42)
      end.to raise_error(Canon::Error, /base64url value must be a String/)
      expect do
        described_class.base64url(42)
      end.to raise_error(Canon::Error, /base64url input must be a String/)
    end

    it "builds BASE64URL(JCS(header)) '.' BASE64URL(payload)" do
      # JCS({"typ":"JWT","alg":"HS256"}) = {"alg":"HS256","typ":"JWT"}
      # -> eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9
      expect(described_class.jcs_signing_input(
               { "typ" => "JWT", "alg" => "HS256" }, "payload-bytes"
             )).to eq(
               "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.cGF5bG9hZC1ieXRlcw",
             )
      expect(described_class.jcs_signing_input(
               { typ: "JWT", alg: "HS256" }, "payload-bytes"
             )).to eq(
               "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.cGF5bG9hZC1ieXRlcw",
             )
    end

    it "JCS-canonicalizes a Hash payload and is key-order invariant" do
      # JCS({"b":1,"a":2}) = {"a":2,"b":1}; JCS({"z":[1,2],"y":"x"})
      # = {"y":"x","z":[1,2]}.
      expect(described_class.jcs_signing_input(
               { "b" => 1, "a" => 2 }, { "z" => [1, 2], "y" => "x" }
             )).to eq(
               "eyJhIjoyLCJiIjoxfQ.eyJ5IjoieCIsInoiOlsxLDJdfQ",
             )
      expect(described_class.jcs_signing_input(
               { a: 2, b: 1 }, { y: "x", z: [1, 2] }
             )).to eq(described_class.jcs_signing_input(
                        { b: 1, a: 2 }, { z: [1, 2], y: "x" }
                      ))
    end

    it "canonicalizes the RFC 7515 Appendix A.1 header and payload under JCS" do
      header = { "typ" => "JWT", "alg" => "HS256" }
      payload = { "iss" => "joe", "exp" => 1_300_819_380,
                  "http://example.com/is_root" => true }
      expected_header = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9"
      expected_payload =
        "eyJleHAiOjEzMDA4MTkzODAsImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVl" \
        "LCJpc3MiOiJqb2UifQ"
      expect(described_class.jcs_signing_input(header, payload))
        .to eq("#{expected_header}.#{expected_payload}")
    end

    it "supports empty and binary payload octets" do
      expect(described_class.jcs_signing_input({ "alg" => "none" }, ""))
        .to eq("eyJhbGciOiJub25lIn0.")
      expect(described_class.jcs_signing_input({ "alg" => "none" },
                                               "\x00\xFF".b))
        .to eq("eyJhbGciOiJub25lIn0.AP8")
    end

    it "normalizes nested Symbol keys in header and payload" do
      header = { alg: "HS256", jwk: { kty: "oct", k: "AA" } }
      signing_input = described_class.jcs_signing_input(header, { b: 1, a: 2 })
      encoded_header, encoded_payload = signing_input.split(".")
      expect(described_class.base64url_decode(encoded_header))
        .to eq('{"alg":"HS256","jwk":{"k":"AA","kty":"oct"}}')
      expect(described_class.base64url_decode(encoded_payload))
        .to eq('{"a":2,"b":1}')
    end

    it "raises on malformed header, payload and keys" do
      expect do
        described_class.jcs_signing_input("{}", "")
      end.to raise_error(Canon::Error, /header must be a Hash/)
      expect do
        described_class.jcs_signing_input({ "alg" => "none" }, 5)
      end.to raise_error(Canon::Error, /payload must be a Hash, Array, or String/)
      expect do
        described_class.jcs_signing_input({ 1 => "x" }, "")
      end.to raise_error(Canon::Error, /keys must be Strings or Symbols/)
      expect do
        described_class.jcs_signing_input({ "a" => 1, :a => 2 }, "")
      end.to raise_error(Canon::Error, /Duplicate JSON object key/)
    end
  end

  describe "RFC 7638 JWK thumbprint" do
    let(:rsa_jwk) do
      {
        "kty" => "RSA",
        "n" => "0vx7agoebGcQSuuPiLJXZptN9nndrQmbXEps2aiAFbWhM78LhWx4cbbfAAt" \
               "VT86zwu1RK7aPFFxuhDR1L6tSoc_BJECPebWKRXjBZCiFV4n3oknjhMstn6" \
               "4tZ_2W-5JsGY4Hc5n9yBXArwl93lqt7_RN5w6Cf0h4QyQ5v-65YGjQR0_FD" \
               "W2QvzqY368QQMicAtaSqzs8KJZgnYb9c7d0zgdAZHzu6qMQvRL5hajrn1n9" \
               "1CbOpbISD08qNLyrdkt-bFTWhAI4vMQFh6WeZu0fM4lFd2NcRwr3XPksINH" \
               "aQ-G_xBniIqbw0Ls1jF44-csFCur-kEgU8awapJzKnqDKgw",
        "e" => "AQAB",
        "alg" => "RS256",
        "kid" => "2011-04-29",
      }
    end

    it "reproduces the RFC 7638 §3.1 example thumbprint" do
      expect(described_class.jwk_thumbprint(rsa_jwk))
        .to eq("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
      expect(described_class.jwk_thumbprint(
               rsa_jwk.except("alg", "kid"),
             )).to eq("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
      expect(described_class.jwk_thumbprint(
               rsa_jwk.transform_keys(&:to_sym),
             )).to eq("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
    end

    it "supports SHA-384 and SHA-512 digests (by name and URI)" do
      expect(described_class.jwk_thumbprint(rsa_jwk, digest: :sha384)).to eq(
        "R9_OfJjSjaw8Fuum86UzK5ixTdN9bo9BaqPSiseq89DWfmqCdpSgUHus-cxDUNc8",
      )
      expect(described_class.jwk_thumbprint(rsa_jwk, digest: :sha512)).to eq(
        "DpvEwocfn3FjeWWQjcJHzWrpKTIymKwgoL1xVgQcud48-qZDSRCr1zfWZQdHAJn_" \
        "ciqXqPTSARyg-L-NyNGpVA",
      )
      expect(described_class.jwk_thumbprint(rsa_jwk,
                                            digest: v::SHA256_URI))
        .to eq("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
      expect(described_class.jwk_thumbprint(rsa_jwk).length).to eq(43)
      expect(described_class.jwk_thumbprint(rsa_jwk, digest: :sha384).length)
        .to eq(64)
      expect(described_class.jwk_thumbprint(rsa_jwk, digest: :sha512).length)
        .to eq(86)
      expect do
        described_class.jwk_thumbprint(rsa_jwk, digest: :md5)
      end.to raise_error(Canon::Error, /Unsupported digest algorithm/)
    end

    it "uses the required members per kty (EC, OKP, oct)" do
      ec_jwk = {
        "kty" => "EC", "crv" => "P-256",
        "x" => "f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU",
        "y" => "x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0",
        "d" => "jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI",
        "kid" => "ec-key"
      }
      okp_jwk = {
        "kty" => "OKP", "crv" => "Ed25519",
        "x" => "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo",
        "kid" => "okp-key"
      }
      oct_jwk = {
        "kty" => "oct",
        "k" => "AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75" \
               "aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow",
      }
      expect(described_class.jwk_thumbprint(ec_jwk))
        .to eq("oKIywvGUpTVTyxMQ3bwIIeQUudfr_CkLMjCE19ECD-U")
      expect(described_class.jwk_thumbprint(okp_jwk))
        .to eq("kPrK_qmxVWaYVA9wwBF6Iuo3vVzz7TxHCTwXBygrS4k")
      expect(described_class.jwk_thumbprint(oct_jwk))
        .to eq("y_x3gCJnL6oKGBBIXScabduwxTVy2Wd2bzRVEUbdUzc")
      expect(described_class.jwk_thumbprint(
               ec_jwk.except("d"),
             )).to eq("oKIywvGUpTVTyxMQ3bwIIeQUudfr_CkLMjCE19ECD-U")
    end

    it "raises on missing, malformed or unsupported JWK members" do
      expect do
        described_class.jwk_thumbprint("not a hash")
      end.to raise_error(Canon::Error, /JWK must be a Hash/)
      expect do
        described_class.jwk_thumbprint({ "kty" => "RSA" })
      end.to raise_error(Canon::Error, /JWK RSA member "e" is required/)
      expect do
        described_class.jwk_thumbprint({ "kty" => "RSA", "e" => "AQAB" })
      end.to raise_error(Canon::Error, /JWK RSA member "n" is required/)
      expect do
        described_class.jwk_thumbprint({ "kty" => "RSA", "e" => 65_537,
                                         "n" => "AA" })
      end.to raise_error(Canon::Error, /JWK member "e" must be a String/)
      expect do
        described_class.jwk_thumbprint({ "kty" => "AKP" })
      end.to raise_error(Canon::Error, /Unsupported JWK kty/)
      expect do
        described_class.jwk_thumbprint({ "kty" => 5 })
      end.to raise_error(Canon::Error, /"kty" must be a String/)
      expect do
        described_class.jwk_thumbprint({ "e" => "AQAB" })
      end.to raise_error(Canon::Error, /"kty" is required/)
      expect do
        described_class.jwk_thumbprint({ "kty" => "oct", "k" => "AA",
                                         :k => "BB" })
      end.to raise_error(Canon::Error, /Duplicate JWK member/)
      expect do
        described_class.jwk_thumbprint({ 1 => "x" })
      end.to raise_error(Canon::Error, /JWK member names must be Strings/)
    end
  end

  describe "top-level Canon wrappers" do
    it "delegates the XMLDSig and JOSE helpers" do
      digest_value = "nKJ4vG/pY25gbsB4nzKh4N4xj8+zu6utNxeLRYRKC1g="
      expect(Canon.xmldsig_reference_octets(
               v::ENVELOPED_DOC,
               transforms: [v::ENVELOPED_URI, v::EXC],
             )).to eq(v::ENVELOPED_EXCLUSIVE)
      expect(Canon.xmldsig_reference_digest(
               v::ENVELOPED_DOC,
               transforms: [v::ENVELOPED_URI, v::EXC],
               encoding: :base64,
             )).to eq(digest_value)
      expect(Canon.xmldsig_reference_matches?(
               v::ENVELOPED_DOC,
               digest_value: digest_value,
               transforms: [v::ENVELOPED_URI, v::EXC],
             )).to be(true)
      doc = v.envelope_document(v.signed_info_body(v::C14N10))
      expect(Canon.xmldsig_signed_info_octets(doc))
        .to eq(v.signed_info_c14n10_oracle)
      expect(Canon.xmldsig_signed_info_digest(doc)).to eq(
        "e597738e776fcb891af4e19b749d836e1bdddf27f40826daae8673284fe1681a",
      )
      expect(Canon.jcs_signing_input(
               { "typ" => "JWT", "alg" => "HS256" }, "payload-bytes"
             )).to eq(
               "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.cGF5bG9hZC1ieXRlcw",
             )
      expect(Canon.jwk_thumbprint(
               { "kty" => "oct",
                 "k" => "AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75" \
                        "aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow" },
             )).to eq("y_x3gCJnL6oKGBBIXScabduwxTVy2Wd2bzRVEUbdUzc")
    end
  end
end
