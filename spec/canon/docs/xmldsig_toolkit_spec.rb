# frozen_string_literal: true

require "spec_helper"

# W6.3 review gate for the XMLDSig toolkit document: the law tokens
# asserted here read the implementation's own constants and methods, so
# an API or algorithm-URI change without a doc update fails.
RSpec.describe "xmldsig-toolkit document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/xmldsig-toolkit.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists and cites the entry points" do
    expect(File.exist?(path)).to be(true)
    %w[
      Canon::Xmldsig.reference_octets
      Canon::Xmldsig.reference_digest
      Canon::Xmldsig.reference_matches?
      Canon::Xmldsig.signed_info_octets
      Canon::Xmldsig.signed_info_digest
      Canon::Xmldsig.jcs_signing_input
      Canon::Xmldsig.jwk_thumbprint
    ].each { |name| expect(doc).to include(name) }
    %w[
      Canon.xmldsig_reference_octets
      Canon.xmldsig_reference_digest
      Canon.xmldsig_reference_matches?
      Canon.xmldsig_signed_info_octets
      Canon.xmldsig_signed_info_digest
      Canon.jcs_signing_input
      Canon.jwk_thumbprint
    ].each { |name| expect(doc).to include(name) }
  end

  it "cites every transform and canonicalization algorithm URI" do
    expect(doc).to include("Canon::Xmldsig::ENVELOPED_SIGNATURE_URI")
    [
      Canon::Xmldsig::ENVELOPED_SIGNATURE_URI,
      Canon::Xmldsig::C14N10_URI,
      Canon::Xmldsig::C14N10_WITH_COMMENTS_URI,
      Canon::Xmldsig::C14N11_URI,
      Canon::Xmldsig::C14N11_WITH_COMMENTS_URI,
      Canon::Xmldsig::EXC_C14N_URI,
      Canon::Xmldsig::EXC_C14N_WITH_COMMENTS_URI,
    ].each do |uri|
      expect(doc).to include(uri)
      expect(Canon::Xmldsig::CANONICALIZATION_URIS +
             [Canon::Xmldsig::ENVELOPED_SIGNATURE_URI]).to include(uri)
    end
  end

  it "cites the DigestMethod URI map and default algorithm" do
    expect(doc).to include("Canon::Xmldsig::DEFAULT_DIGEST_ALGORITHM")
    expect(doc).to include(Canon::Xmldsig::DEFAULT_DIGEST_ALGORITHM.to_s)
    expect(doc).to include("Canon::Xmldsig::DIGEST_METHOD_URIS")
    expect(doc).to include("Canon::Xmldsig::DIGEST_ALGORITHMS")
    expect(Canon::Xmldsig::DEFAULT_DIGEST_ALGORITHM).to eq(:sha256)
    Canon::Xmldsig::DIGEST_METHOD_URIS.each_value do |uri|
      expect(doc).to include(uri)
      expect(Canon::Xmldsig::DIGEST_ALGORITHMS).to include(uri)
    end
  end

  it "exercises the whitespace law the document states" do
    expect(doc).to include("whitespace text nodes")
    expect(doc).to include(%(<a> <b></b> </a>))
    expect(Canon::Xmldsig.reference_octets(
             "<a> <b/> </a>", uri: "",
                              transforms: [Canon::Xmldsig::C14N11_URI]
           )).to eq("<a> <b></b> </a>")
  end

  it "exercises the dereferencing and comment law the document states" do
    expect(doc).to include("#xpointer(id('ID'))")
    expect(doc).to include("#xpointer(/)")
    xml = "<R><!-- c --><D>x</D></R>"
    expect(Canon::Xmldsig.reference_octets(
             xml, uri: "", transforms: [Canon::Xmldsig::C14N10_WITH_COMMENTS_URI]
           )).to eq("<R><D>x</D></R>")
    expect(Canon::Xmldsig.reference_octets(
             xml, uri: "#xpointer(/)",
                  transforms: [Canon::Xmldsig::C14N10_WITH_COMMENTS_URI]
           )).to eq("<R><!-- c --><D>x</D></R>")
  end

  it "exercises the refusal law and the errors the document lists" do
    expect(doc).to include("raises `Canon::Error`")
    expect(doc).to include("Unsupported transform algorithm")
    expect do
      Canon::Xmldsig.reference_octets(
        "<R><A>1</A></R>", transforms: ["http://example.org/unknown"]
      )
    end.to raise_error(Canon::Error, /Unsupported transform algorithm/)
    expect do
      Canon::Xmldsig.reference_matches?(
        "<R><A>1</A></R>", digest_value: "not base64!!"
      )
    end.to raise_error(Canon::Error)
  end

  it "exercises the SignedInfo law the document states" do
    expect(doc).to include("xml:base fixup")
    expect(doc).to include("xml:id")
    expect(doc).to include("InclusiveNamespaces")
    expect(doc).to include("signature_id")
    expect(doc).to include(":hex")
    expect(doc).to include(":base64")
    expect(doc).to include(":binary")
    algorithm = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315"
    xml = [
      %(<ds:Signature xmlns:ds="http://www.w3.org/2000/09/xmldsig#">),
      "<ds:SignedInfo>",
      %(<ds:CanonicalizationMethod Algorithm="#{algorithm}">),
      "</ds:CanonicalizationMethod></ds:SignedInfo></ds:Signature>",
    ].join
    expect(Canon::Xmldsig.signed_info_octets(xml)).to eq(
      [
        %(<ds:SignedInfo xmlns:ds="http://www.w3.org/2000/09/xmldsig#">),
        %(<ds:CanonicalizationMethod Algorithm="#{algorithm}">),
        "</ds:CanonicalizationMethod></ds:SignedInfo>",
      ].join,
    )
  end

  it "exercises the JWS signing-input example in the document" do
    expect(doc).to include("eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjEzMDA4MTkzODAsImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlLCJpc3MiOiJqb2UifQ")
    expect(doc).to include("BASE64URL(UTF8(JCS(header)))")
    expect(Canon::Xmldsig.jcs_signing_input(
             { "typ" => "JWT", "alg" => "HS256" },
             { "iss" => "joe", "exp" => 1_300_819_380,
               "http://example.com/is_root" => true },
           )).to eq(
             "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9." \
             "eyJleHAiOjEzMDA4MTkzODAsImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290" \
             "Ijp0cnVlLCJpc3MiOiJqb2UifQ",
           )
  end

  it "exercises the RFC 7638 example and the required-member table" do
    expect(doc).to include("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
    %w[RSA EC OKP oct].each do |kty|
      expect(doc).to include("`#{kty}`")
      expect(Canon::Xmldsig::Jws::JWK_REQUIRED_MEMBERS).to include(kty)
    end
    jwk = {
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
    expect(Canon::Xmldsig.jwk_thumbprint(jwk))
      .to eq("NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs")
  end
end
