# frozen_string_literal: true

require "spec_helper"

# W6.3 review gate for docs/_references/jsonld-and-cborld.adoc: the
# JSON-LD expansion and CBOR-LD document must match SHIPPED behavior —
# the law tokens asserted here read the implementation's own constants
# and methods, so a JSON-LD lane change without a doc update fails.
RSpec.describe "jsonld-and-cborld document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/jsonld-and-cborld.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists with the W3C anchors and the test-suite provenance" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("JSON-LD 1.1")
    expect(doc).to include("W3C JSON-LD 1.1 Processing Algorithms and API")
    expect(doc).to include("Recommendation of 2020")
    expect(doc).to include("Section 5.1")
    expect(doc).to include("Section 8.1")
    expect(doc).to include("Section 8.6")
    expect(doc).to include("Section 9.1")
    expect(doc).to include("RFC 8785")
    expect(doc).to include("fd4f7eb41f679fb73a54923143c473c3a1d06093")
    expect(doc).to include("PROVENANCE.md")
    expect(doc).to include("LICENSE.md")
    expect(doc).to include("spec/fixtures/jsonld/")
  end

  it "cites the entry points and option names" do
    %w[Canon::Jsonld.canonical_rdf
       Canon::Jsonld.canonical_digest
       Canon::Jsonld.equivalent?
       Canon::Jsonld.expand
       Canon.jsonld_canonical_rdf
       Canon.jsonld_canonical_digest
       Canon.jsonld_equivalent?
       canon_rs::jsonld
       jsonld_canonical_rdf
       jsonld_canonical_digest
       jsonld_equivalent
       Canon::Rdfc::Dataset
       Canon::Rdfc::Quad].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
    %w[contexts: resolver: base: expand_context: rdf_direction:
       max_depth: max_nodes: max_quads: max_context_depth:].each do |token|
      expect(doc).to include(token), "option #{token} not documented"
    end
    expect(doc).to include(":i18n_datatype")
    expect(doc).to include(":compound_literal")
    expect(doc).to include("JsonLdOptions")
    expect(doc).to include("RdfDirection")
  end

  it "cites the JSON-LD keywords" do
    %w[@context @base @vocab @language @direction @version @import
       @propagate @protected @id @type @json @none @reverse @container
       @list @set @index @nest @prefix @graph @included @value].each do |token|
      expect(doc).to include(token), "keyword #{token} not documented"
    end
  end

  it "cites the canonical literal rules" do
    %w[xsd:boolean xsd:integer xsd:double 5.3E0 1.0E21 0.0E0 rdf:JSON
       rdf:first rdf:rest rdf:nil rdf:value rdf:language rdf:direction
       https://www.w3.org/ns/i18n# _:b0 _:c14n0].each do |token|
      expect(doc).to include(token), "literal token #{token} not documented"
    end
    expect(doc).to include('[56,{"1":[],"10":null,"d":true}]')
  end

  it "cites the offline context loader and refusal" do
    expect(doc).to include("SSRF")
    expect(doc).to include("never fetched over the network")
    expect(doc).to include("Canon::JsonLdRemoteContextError")
    expect(doc).to include("remote context refused")
    expect(doc).to include("expandContext")
  end

  it "cites the hazard limits from the implementation" do
    expect(doc).to include(Canon::Jsonld::MAX_DEPTH.to_s)
    expect(doc).to include("MAX_DEPTH")
    expect(doc).to include("MAX_NODES")
    expect(doc).to include("MAX_QUADS")
    expect(doc).to include("MAX_CONTEXT_DEPTH")
    expect(Canon::Jsonld::MAX_DEPTH).to eq(128)
    expect(Canon::Jsonld::MAX_NODES).to eq(1_000_000)
    expect(Canon::Jsonld::MAX_QUADS).to eq(1_000_000)
    expect(Canon::Jsonld::MAX_CONTEXT_DEPTH).to eq(16)
    %w[:jsonld_depth :jsonld_nodes :jsonld_quads :jsonld_context_depth
       Canon::JsonLdError Canon::JsonLdRemoteContextError
       Canon::SizeLimitExceededError Canon::RdfcError].each do |token|
      expect(doc).to include(token), "limit token #{token} not documented"
    end
    expect(Canon::JsonLdRemoteContextError.ancestors).to include(
      Canon::JsonLdError, Canon::Error
    )
  end

  it "cites the shipped CBOR-LD 1.0 lane" do # rubocop:disable RSpec/MultipleExpectations
    expect(doc).to include("CBOR-LD 1.0")
    expect(doc).to include("Working Draft")
    expect(doc).to include(Canon::Cborld::UPSTREAM_REVISION)
    expect(doc).to include(Canon::Cborld::REGISTRY_REVISION)
    expect(doc).to include("spec/fixtures/cborld/")
    expect(doc).to include("spec-encoded-examples.json")
    expect(doc).to include("manifest.json")
    expect(doc).to include("PROVENANCE.md")
    expect(doc).to include("LICENSE.md")
    expect(doc).to include("canon-cborld-vectors/1")
    expect(doc).to include("pending_suites")
    expect(doc).to include("pending W3C suite")
    expect(doc).to include("435 bytes")
    expect(doc).to include("400")
    expect(doc).to include("337")
    expect(doc).to include("356")
    expect(doc).to include("299")
    expect(doc).to include("231")
    expect(doc).to include("236")
    expect(doc).to include("255")
    expect(doc).to include("136")
    expect(doc).to include("7000-7007")
    expect(doc).to include("51997")
    expect(doc).to include("0xCB1D")
    expect(doc).to include("0xD9CB1D82")
    expect(doc).to include("Section 4.2.1")
  end

  it "cites the CBOR-LD entry points and options" do
    %w[
      Canon::Cborld Canon::Cborld.encode Canon::Cborld.decode
      Canon::Cborld.decode_json Canon::Cborld::SPEC_STATUS
      Canon::Cborld::UPSTREAM_REVISION Canon::Cborld::REGISTRY_REVISION
      Canon::Cborld::TAG Canon::Cborld::PREFIX
      Canon::Cborld::MAX_SAFE_INTEGER
      Canon::Cborld::TYPES_ENCODED_AS_BYTES
      Canon::Cborld::KEYWORDS_TABLE Canon::Cborld::MAX_DEPTH
      Canon::Cborld::MAX_NODES Canon::Cborld::MAX_CONTEXT_DEPTH
      Canon::Cborld::Registry.default Canon::Cborld::RegistryEntry
      Canon::Cborld::PublishedRegistry::ENTRIES
      Canon::Jsonld::SPEC_STATUS
      cbor_ld_available? cbor_ld_decode cbor_ld_encode
      registry_entry: registry_entry_id: registry: contexts: resolver:
      type_tables: callerProvidedTable
      canon_rs::jsonld::cbor_ld
    ].each do |token|
      expect(doc).to include(token), "CBOR-LD token #{token} not documented"
    end
    expect(doc.gsub(/\s+/, " ")).to include(Canon::Cborld::SPEC_STATUS)
    expect(Canon::Jsonld::SPEC_STATUS).to eq(Canon::Cborld::SPEC_STATUS)
    expect(Canon::Jsonld.cbor_ld_available?).to be(true)
  end

  it "cites the CBOR-LD codecs, errors and hazard limits" do
    %w[
      url xsd-date xsd-date-time multibase
      @vocab @propagate @import @protected
      http:// https:// urn:uuid: data: did:v1:nym: did:key:
      base58btc base64url base64pad
      ERR_NON_CBOR_LD_TAG ERR_INVALID_PAYLOAD_STRUCTURE
      ERR_INVALID_DOCUMENT ERR_UNKNOWN_REGISTRY_ENTRY
      ERR_INVALID_REGISTRY_ENTRY ERR_REGISTRY_ENTRY_MISMATCH
      ERR_MISSING_TYPE_TABLE ERR_UNSUPPORTED_CODEC
      ERR_UNDEFINED_COMPRESSED_CONTEXT ERR_INVALID_ENCODED_CONTEXT
      ERR_REMOTE_CONTEXT_REFUSED ERR_CONTEXT_CYCLE ERR_INVALID_CONTEXT
      ERR_UNKNOWN_CBORLD_TERM_ID ERR_UNKNOWN_COMPRESSED_VALUE
      ERR_UNSUPPORTED_JSON_TYPE ERR_INVALID_UUID ERR_INVALID_MULTIBASE
      ERR_COMPRESSION_VALUE_TOO_LARGE ERR_INVALID_TERM_DEFINITION
      ERR_PROTECTED_TERM_REDEFINITION
      Canon::CborLdError Canon::CborLdTagError
      Canon::CborLdMalformedPayloadError Canon::CborLdInvalidDocumentError
      Canon::CborLdRegistryError Canon::CborLdUnknownRegistryEntryError
      Canon::CborLdUnsupportedCodecError Canon::CborLdInvalidContextError
      Canon::CborLdUnknownTermError Canon::CborLdUnknownValueError
      Canon::CborLdTermDefinitionError
      :cbor_depth :cbor_nodes :cborld_depth :cborld_context_depth
      Canon::SizeLimitExceededError
    ].each do |token|
      expect(doc).to include(token), "CBOR-LD token #{token} not documented"
    end
    expect(Canon::CborLdTagError.ancestors).to include(
      Canon::CborLdError, Canon::Error
    )
    expect(Canon::Cborld::MAX_DEPTH).to eq(128)
    expect(Canon::Cborld::MAX_NODES).to eq(1_000_000)
    expect(Canon::Cborld::MAX_CONTEXT_DEPTH).to eq(16)
  end

  it "cites the JSON-LD 1.2 draft tracking" do
    %w[
      JSON-LD\ 1.2 spec/fixtures/jsonld/draft12/
      spec/fixtures/jsonld/draft12/manifest.json #770 #585 #720 #721
      container_null graph_container_array #t0135 #t0200 #t0201 #t0202
      #t0203 #tc039 #tc040 #tpr44
    ].each do |token|
      expect(doc).to include(token), "draft12 token #{token} not documented"
    end
    manifest_path = File.expand_path(
      "../../fixtures/jsonld/draft12/manifest.json", __dir__
    )
    manifest = Canon::JsonParsing.parse(File.read(manifest_path))
    expect(manifest.fetch("tests").length).to eq(8)
    expect(manifest.fetch("tests").count { |entry| entry["ledger_family"] })
      .to eq(5)
  end

  it "exercises the documented canonicalization, limits and refusals" do
    input = '{"@context":{"ex":"http://example.org/"},"@id":' \
            '"http://example.org/a","ex:name":"Alice"}'
    expect(Canon::Jsonld.canonical_rdf(input))
      .to eq("<http://example.org/a> <http://example.org/name> \"Alice\" .\n")
    expect(Canon::jsonld_canonical_digest(input))
      .to eq("25004c257c0e7f52a66392c785deafc1d8e8826dfda0cc3796df1bce05b6cf00")
    expect(Canon::Jsonld.canonical_digest(input))
      .to eq(Canon.jsonld_canonical_digest(input))
    expect { Canon::Jsonld.canonical_rdf('{"@context":"https://e.org/c"}') }
      .to raise_error(Canon::JsonLdRemoteContextError, /remote context refused/)
    two_quads = '{"@context":{"ex":"http://example.org/"},"@id":' \
                '"http://example.org/a","ex:name":"Alice","ex:age":30}'
    expect { Canon::Jsonld.canonical_rdf(two_quads, max_quads: 1) }
      .to raise_error(Canon::SizeLimitExceededError)
    expect { Canon::Jsonld.cbor_ld_decode("") }
      .to raise_error(Canon::CborLdMalformedPayloadError,
                      /malformed CBOR-LD payload/)
    encoded = Canon::Jsonld.cbor_ld_encode(input)
    expect(Canon::Jsonld.cbor_ld_decode(encoded))
      .to eq(Canon::JsonParsing.generate(Canon::JsonParsing.parse(input)))
    expect(Canon::Jsonld.cbor_ld_decode(encoded))
      .to include('"ex:name":"Alice"')
    expect(Canon::Jsonld.equivalent?(
             input,
             '{"@id":"http://example.org/a","@context":' \
             '{"ex":"http://example.org/"},"ex:name":"Alice"}',
           )).to be(true)
  end
end
