# frozen_string_literal: true

require "spec_helper"
require "json"

# CBOR-LD 1.0 (moxml/canon#528) tests.
#
# Vector provenance:
#
# * The specification's encoded event-ticket examples and the Results
#   table sizes are vendored in `spec/fixtures/cborld/` (`manifest.json`
#   + `spec-encoded-examples.json` + `PROVENANCE.md`/`LICENSE.md`): all
#   eight combinations of semantic compression, codecs and registry
#   dictionaries, with the specification's diagnostic notation verbatim
#   for the four displayed stages, encoded as byte-exact deterministic
#   CBOR vectors with the spec `` (2026-12-29) registry entries.
# * The published CBOR-LD Registry snapshot (`spec/fixtures/cborld/
#   registry/`) is checked against the bundled copy.
# * The codec vectors marked "reference implementation cross-check" are
#   taken from `digitalbazaar/cborld` tests (BSD-3-Clause, the
#   specification's cited reference implementation) to pin the
#   specification's under-specified codec details (base64 data URLs,
#   scoped context byte layouts, type-table byte conversion).
# * The remaining examples pin the module API, error surface, offline
#   context loader, hazard limits and JSON-LD integration.
module CborldSuiteGate
  ROOT = File.expand_path("../fixtures/cborld", __dir__).freeze

  module_function

  def manifest
    @manifest ||= Canon::JsonParsing.parse(
      File.read(File.join(ROOT, "manifest.json")),
    )
  end

  def vectors
    manifest.fetch("suites").flat_map do |suite|
      data = Canon::JsonParsing.parse(
        File.read(File.join(ROOT, suite.fetch("vector_file"))),
      )
      data.fetch("vectors").map do |vector|
        vector.merge("suite" => suite.fetch("id"))
      end
    end
  end

  def load_contexts(vector)
    (vector["contexts"] || {}).to_h do |url, relative|
      [url, Canon::JsonParsing.parse(File.read(File.join(ROOT, relative)))]
    end
  end

  def document(vector)
    Canon::JsonParsing.parse(File.read(File.join(ROOT, vector.fetch("input"))))
  end

  def outcome(vector)
    doc = document(vector)
    contexts = load_contexts(vector)
    entry = vector.fetch("registry_entry")
    payload = Canon::Cborld.encode(doc, registry_entry: entry,
                                        contexts: contexts)
    return :failed unless payload.unpack1("H*") ==
      vector.fetch("expected_payload_hex")
    return :failed unless Canon::Cbor.canonical_form(payload) == payload

    suffix = Canon::Cbor.parse(payload).content.items[1]
    suffix_bytes = Canon::Cbor.encode_deterministic(suffix)
    return :failed unless suffix_bytes.unpack1("H*") ==
      vector.fetch("expected_suffix_hex")
    return :failed unless suffix_bytes.bytesize ==
      vector.fetch("expected_suffix_size")
    return :failed unless Canon::Cbor.canonical_form(suffix_bytes) ==
      suffix_bytes
    return :failed unless Canon::Cbor.parse(suffix_bytes).to_s ==
      vector.fetch("expected_diagnostic_notation")
    return :failed unless diagnostic_matches_spec?(vector)

    decoded = Canon::Cborld.decode(payload, registry_entry: entry,
                                            contexts: contexts)
    decoded == doc ? :passed : :failed
  rescue StandardError
    :failed
  end

  def diagnostic_matches_spec?(vector)
    notation = vector["spec_diagnostic_notation"]
    return true if notation.nil?

    if vector["id"] == "no-strategies"
      notation.include?('"@context": "https://example.org/contexts/ticket/v1"')
    else
      notation.gsub(/\s+/, "") ==
        vector.fetch("expected_diagnostic_notation").gsub(/\s+/, "")
    end
  end

  def record_conformance
    list = vectors
    outcomes = list.map { |vector| outcome(vector) }
    ConformanceRegistry.record(
      suite: "CBOR-LD 1.0 specification encoded examples",
      lane: "cborld: Canon::Cborld",
      total: outcomes.length,
      passed: outcomes.count(:passed),
      notes: "8 strategy combinations of the specification's ticket example " \
             "(sizes 400/337/356/299/231/236/255/136 bytes); deterministic " \
             "CBOR, byte-exact round-trip, W3C test suite not yet published",
    )
  end
end

RSpec.describe Canon::Cborld do
  def fixture_path(*parts)
    File.join(CborldSuiteGate::ROOT, *parts)
  end

  def ticket_document
    @ticket_document ||= CborldSuiteGate.document(
      "input" => "documents/ticket.json",
    )
  end

  def ticket_contexts
    @ticket_contexts ||= begin
      context = Canon::JsonParsing.parse(
        File.read(fixture_path("contexts/ticket-v1.jsonld")),
      )
      { "https://example.org/contexts/ticket/v1" => context }
    end
  end

  def vector_by_id(id)
    CborldSuiteGate.vectors.find { |vector| vector["id"] == id }
  end

  def encode_ticket(entry)
    described_class.encode(ticket_document, registry_entry: entry,
                                            contexts: ticket_contexts)
  end

  def default_codecs
    Canon::Cborld::DEFAULT_CODECS
  end

  def jsonld_doc(hash)
    Canon::JsonParsing.generate(hash)
  end

  describe "W3C CBOR-LD 1.0 specification vectors" do
    it "passes every vendored spec vector byte-for-byte" do
      failures = []
      CborldSuiteGate.vectors.each do |vector|
        next if CborldSuiteGate.outcome(vector) == :passed

        failures << "#{vector['id']} (#{vector['name']})"
      end
      expect(failures).to eq([])
    end

    it "records the conformance row" do
      CborldSuiteGate.record_conformance if ConformanceRegistry.enabled?
      expect(CborldSuiteGate.vectors.length).to eq(8)
    end

    it "vendors the 435-byte compact JSON-LD document from the spec" do
      text = File.read(fixture_path("documents/ticket.json")).chomp
      expect(text.bytesize).to eq(435)
      expect(Canon::JsonParsing.parse(text)).to eq(ticket_document)
    end

    it "matches the specification's diagnostic notation for all four stages" do # rubocop:disable RSpec/MultipleExpectations
      semantic = vector_by_id("semantic")
      expect(semantic["spec_diagnostic_notation"])
        .to include("114: \"EventTicket\"")
      expect(semantic["spec_diagnostic_notation"])
        .to include("116: \"2027-03-01T09:00:00Z\"")
      expect(semantic["expected_suffix_size"]).to eq(337)

      codecs = vector_by_id("semantic-codecs")
      notation = codecs["spec_diagnostic_notation"]
      expect(notation).to include(
        "102: h'7a1220a8780b7af7226216552a7da2c7b3acdc808d10637d19e009ecdb6d1fc624532a'",
      )
      expect(notation).to include(
        '104: [2, "events.example/2027/annual-conference"]',
      )
      expect(notation).to include(
        "106: [1025, h'ed012e6fcce36701dc791488e0d0b1745cc1e33a4c1c9fcc41c63bd343dbbe0970e6']",
      )
      expect(notation).to include(
        "108: [3, h'188e8450269e11ebb545d3692cf35398']",
      )
      expect(notation).to include("114: 100")
      expect(notation).to include("116: 1803891600")
      expect(notation).to include("118: 1804096800")
      expect(codecs["expected_diagnostic_notation"])
        .to include("102: h'7a1220a8780b7af7226216552a7da2c7b3acdc808d10637d19e009ecdb6d1fc624532a'")
      expect(codecs["expected_suffix_size"]).to eq(231)

      all = vector_by_id("all-strategies")
      expect(all["spec_diagnostic_notation"]).to include("0: 1")
      expect(all["spec_diagnostic_notation"]).to include("104: h'01'")
      expect(all["spec_diagnostic_notation"]).to include("112: 1")
      expect(all["expected_suffix_size"]).to eq(136)

      none = vector_by_id("no-strategies")
      expect(none["expected_suffix_size"]).to eq(400)
    end

    it "re-encodes decoded vectors to identical bytes" do
      CborldSuiteGate.vectors.each do |vector|
        contexts = CborldSuiteGate.load_contexts(vector)
        entry = vector.fetch("registry_entry")
        decoded = described_class.decode(
          [vector.fetch("expected_payload_hex")].pack("H*"),
          registry_entry: entry, contexts: contexts,
        )
        expect(described_class.encode(decoded, registry_entry: entry,
                                               contexts: contexts))
          .to eq([vector.fetch("expected_payload_hex")].pack("H*"))
      end
    end
  end

  describe "fixture provenance and registry snapshot" do
    it "records the upstream spec revision, pending W3C suite and schema" do
      manifest = CborldSuiteGate.manifest
      expect(manifest.fetch("format")).to eq("canon-cborld-vectors/1")
      upstream = manifest.fetch("upstream")
      expect(upstream.fetch("specification_revision"))
        .to eq(Canon::Cborld::UPSTREAM_REVISION)
      expect(upstream.fetch("registry_revision"))
        .to eq(Canon::Cborld::REGISTRY_REVISION)
      expect(upstream.fetch("specification_repository"))
        .to eq("https://github.com/w3c/cbor-ld")
      expect(upstream.fetch("registry_repository"))
        .to eq("https://github.com/json-ld/cborld-registry")
      pending = manifest.fetch("pending_suites")
      expect(pending.length).to eq(1)
      expect(pending.first.fetch("name")).to include("W3C CBOR-LD")
      expect(pending.first.fetch("status")).to eq("pending")
      expect(manifest.fetch("vector_schema")).to include("expected_payload_hex")
      expect(File.exist?(fixture_path("PROVENANCE.md"))).to be(true)
      expect(File.exist?(fixture_path("LICENSE.md"))).to be(true)
    end

    it "mirrors the vendored published registry YAML byte-for-byte" do
      files = Dir[fixture_path("registry", "*.yml")]
      expect(files.length).to eq(9)
      entries = files.to_h do |path|
        id = File.basename(path, ".yml").to_i
        raw = Canon::YamlParsing.safe_load(File.read(path),
                                           permitted_classes: [])
        [id, raw]
      end
      expect(entries.keys.sort)
        .to eq(Canon::Cborld::PublishedRegistry::ENTRIES.keys.sort)
      expect(entries.keys.sort).to eq(Canon::Cborld::Registry.default.ids)

      entries.each do |id, raw|
        from_yaml = Canon::Cborld::RegistryEntry.from_hash(raw, id: id)
        bundled = Canon::Cborld::Registry.default.fetch(id)
        expect(bundled.domain).to eq(from_yaml.domain)
        expect(bundled.contact).to eq(from_yaml.contact)
        expect(bundled.provisional).to eq(from_yaml.provisional)
        expect(bundled.type_tables).to eq(from_yaml.type_tables)
        expect(bundled.processing_model).to eq(from_yaml.processing_model)
      end
    end

    it "normalizes the published registry entries" do
      registry = Canon::Cborld::Registry.default
      entry_zero = registry.fetch(0)
      expect(entry_zero.domain).to eq("Uncompressed CBOR-LD")
      expect(entry_zero.processing_model).to eq(
        "semanticCompression" => false, "codecs" => {},
      )
      entry_one = registry.fetch(1)
      expect(entry_one.processing_model).to be_nil
      expect(entry_one.type_tables).to eq({})

      entry_barcodes = registry.fetch(100)
      expect(entry_barcodes.provisional).to be(true)
      expect(entry_barcodes.type_tables.fetch("context")).to include(
        "https://www.w3.org/ns/credentials/v2" => 32_768,
        "https://w3id.org/vc-barcodes/v1" => 32_769,
      )
      expect(entry_barcodes.type_tables.fetch(
               "https://w3id.org/security#cryptosuiteString",
             )).to include("ecdsa-rdfc-2019" => 1, "ecdsa-xi-2023" => 4)

      entry_dmv = registry.fetch(10_001)
      expect(entry_dmv.type_tables.fetch("url")).to include(
        "https://dmv.ca.gov/statuses/12345/status-lists" => 3,
      )
      expect(entry_dmv.reverse_type_tables.fetch("context"))
        .to include(1 => "https://www.w3.org/ns/credentials/v2")
    end

    it "encodes with the published uncompressed and default entries" do
      raw = described_class.encode(ticket_document,
                                   registry_entry_id: 0,
                                   contexts: ticket_contexts)
      expect(raw.unpack1("H*")).to start_with("d9cb1d8200")
      suffix = Canon::Cbor.parse(raw).content.items[1]
      expect(Canon::Cbor.encode_deterministic(suffix).bytesize).to eq(400)

      compressed = described_class.encode(ticket_document,
                                          registry_entry_id: 1,
                                          contexts: ticket_contexts)
      suffix = Canon::Cbor.parse(compressed).content.items[1]
      expect(Canon::Cbor.encode_deterministic(suffix).bytesize).to eq(231)
      expect(described_class.decode(compressed,
                                    contexts: ticket_contexts))
        .to eq(ticket_document)
    end

    it "encodes with published entry 100 (context and cryptosuite tables)" do
      url = "https://www.w3.org/ns/credentials/v2"
      context = {
        "@context" => {
          "@protected" => true,
          "id" => "@id",
          "type" => "@type",
          "issuer" => {
            "@id" => "https://www.w3.org/2018/credentials#issuer",
            "@type" => "@id",
          },
          "cryptosuite" => {
            "@id" => "https://w3id.org/security#cryptosuiteString",
            "@type" => "https://w3id.org/security#cryptosuiteString",
          },
        },
      }
      doc = {
        "@context" => url,
        "id" => "urn:uuid:188e8450-269e-11eb-b545-d3692cf35398",
        "type" => "VerifiableCredential",
        "issuer" => "did:key:z6MkhaXgBZDvotDkL5257faiztiGiC2QtKLGpbnnEGta2doK",
        "cryptosuite" => "ecdsa-rdfc-2019",
      }
      bytes = described_class.encode(doc, registry_entry_id: 100,
                                          contexts: { url => context })
      parsed = Canon::Cbor.parse(bytes).content.items[1]
      entries = parsed.entries.to_h { |key, value| [key, value] }
      expect(entries.fetch(Canon::Cbor::Value.unsigned(0)).to_s)
        .to eq("32768")
      expect(entries.fetch(Canon::Cbor::Value.unsigned(100)).to_s).to eq("1")
      expect(described_class.decode(bytes, contexts: { url => context }))
        .to eq(doc)
    end
  end

  describe "encoding and decoding" do
    it "encodes JSON text, Hash and Array documents identically" do
      doc = {
        "@context" => { "foo" => "ex:foo" },
        "foo" => ["a", 1, true, nil, 1.5],
      }
      from_text = described_class.encode(jsonld_doc(doc))
      from_hash = described_class.encode(doc)
      expect(from_text).to eq(from_hash)
      expect(described_class.decode(from_text)).to eq(doc)
    end

    it "uses the CBOR-LD tag 51997 and tag-array wire structure" do
      payload = described_class.encode({ "@context" => { "foo" => "ex:foo" },
                                         "foo" => "bar" })
      expect(payload.unpack1("H*")).to start_with("d9cb1d8201")
      value = Canon::Cbor.parse(payload)
      expect(value).to be_a(Canon::Cbor::TagValue)
      expect(value.tag).to eq(51_997)
      expect(value.content).to be_a(Canon::Cbor::ArrayValue)
      expect(value.content.items.length).to eq(2)
      expect(value.content.items.first).to eq(
        Canon::Cbor::Value.unsigned(1),
      )
      expect(described_class.decode_json(payload))
        .to eq('{"@context":{"foo":"ex:foo"},"foo":"bar"}')
    end

    it "produces deterministic CBOR that parses strictly" do
      payload = encode_ticket(vector_by_id("all-strategies")
        .fetch("registry_entry"))
      expect(Canon::Cbor.parse_strict(payload).tag).to eq(51_997)
      expect(Canon::Cbor.canonical_form(payload)).to eq(payload)
    end

    it "accepts well-formed non-deterministic CBOR payloads" do
      # Unsorted map keys and an indefinite-length array/map.
      payload = [
        0xd9, 0xcb, 0x1d, 0x9f, 0x00,
        0xbf, 0x61, 0x62, 0x01, 0x61, 0x61, 0x02, 0xff,
        0xff
      ].pack("C*")
      expect(described_class.decode(payload, registry_entry_id: 0))
        .to eq("b" => 1, "a" => 2)

      # Non-preferred registry entry ID argument encoding (1 as uint8).
      non_preferred = [0xd9, 0xcb, 0x1d, 0x82, 0x18, 0x01, 0xa0].pack("C*")
      expect(described_class.decode(non_preferred)).to eq({})
    end

    it "encodes an empty document with the default and uncompressed entries" do
      expect(described_class.encode({}).unpack1("H*"))
        .to eq("d9cb1d8201a0")
      expect(described_class.encode({}, registry_entry_id: 0).unpack1("H*"))
        .to eq("d9cb1d8200a0")
      expect(described_class.encode(
        {}, registry_entry: { "id" => 128 }
      ).unpack1("H*")).to eq("d9cb1d821880a0")
      expect(described_class.encode(
        {}, registry_entry: { "id" => 16 }
      ).unpack1("H*")).to eq("d9cb1d8210a0")
    end

    it "encodes a top-level array document and array values" do
      doc = [
        { "@context" => { "foo" => "ex:foo" }, "foo" => "a" },
        { "@context" => { "bar" => "ex:bar" }, "bar" => ["b", "c"] },
      ]
      expect(described_class.decode(described_class.encode(doc))).to eq(doc)
    end

    it "delegates from Canon::Jsonld CBOR-LD hooks" do
      expect(Canon::Jsonld.cbor_ld_available?).to be(true)
      doc = { "@context" => { "ex" => "http://example.org/" },
              "@id" => "http://example.org/a", "ex:name" => "Alice" }
      bytes = Canon::Jsonld.cbor_ld_encode(doc)
      expect(bytes).to eq(described_class.encode(doc))
      decoded = Canon::Jsonld.cbor_ld_decode(bytes)
      expect(decoded).to eq(jsonld_doc(doc))
      expect(Canon::Jsonld.canonical_rdf(decoded))
        .to eq(Canon::Jsonld.canonical_rdf(jsonld_doc(doc)))
    end

    it "pushes a decoded document through canonical_rdf unchanged" do
      url = "https://example.org/contexts/ticket/v1"
      bytes = described_class.encode(ticket_document,
                                     contexts: ticket_contexts)
      decoded_json = described_class.decode_json(bytes,
                                                 contexts: ticket_contexts)
      expect(Canon::Jsonld.canonical_rdf(decoded_json,
                                         contexts: ticket_contexts))
        .to eq(Canon::Jsonld.canonical_rdf(jsonld_doc(ticket_document),
                                           contexts: ticket_contexts))
      expect(Canon::Jsonld.canonical_rdf(decoded_json,
                                         contexts: ticket_contexts))
        .not_to be_empty
      expect(url).to include("ticket")
    end
  end

  describe "contexts and registry entries" do
    let(:context_url) { "urn:test:context" }

    def entry_with(id: 2, tables: {}, codecs: default_codecs,
                   semantic: true)
      {
        "id" => id,
        "typeTables" => tables,
        "processingModel" => {
          "semanticCompression" => semantic,
          "codecs" => codecs,
        },
      }
    end

    it "accepts contexts as JSON text and through an explicit resolver" do
      context_json = '{"@context":{"foo":"ex:foo"}}'
      doc = { "@context" => context_url, "foo" => "bar" }
      from_text = described_class.encode(
        doc, contexts: { context_url => context_json }
      )
      from_hash = described_class.encode(
        doc, contexts: { context_url => {
          "@context" => { "foo" => "ex:foo" },
        } }
      )
      expect(from_text).to eq(from_hash)

      resolved = described_class.encode(
        doc, resolver: ->(url) { url == context_url ? context_json : nil }
      )
      expect(resolved).to eq(from_text)
    end

    it "refuses contexts that are not supplied offline" do
      expect do
        described_class.encode({ "@context" => "https://example.org/ctx",
                                 "foo" => "bar" })
      end.to raise_error(Canon::CborLdInvalidContextError,
                         /remote context refused/) do |error|
        expect(error.code).to eq("ERR_REMOTE_CONTEXT_REFUSED")
        expect(error.message).to include("no network access")
      end
    end

    it "loads @import chains and detects cycles and depth" do
      base_url = "urn:base"
      main_url = "urn:main"
      contexts = {
        base_url => { "@context" => { "foo" => "ex:foo" } },
        main_url => { "@context" => { "@import" => base_url,
                                      "bar" => "ex:bar" } },
      }
      doc = { "@context" => main_url, "foo" => "a", "bar" => "b" }
      bytes = described_class.encode(doc, contexts: contexts)
      expect(described_class.decode(bytes, contexts: contexts)).to eq(doc)

      cyclic = {
        "urn:a" => { "@context" => { "@import" => "urn:b" } },
        "urn:b" => { "@context" => { "@import" => "urn:a" } },
      }
      expect do
        described_class.encode({ "@context" => "urn:a", "x" => 1 },
                               contexts: cyclic)
      end.to raise_error(Canon::CborLdInvalidContextError,
                         /cyclic remote context/) do |error|
        expect(error.code).to eq("ERR_CONTEXT_CYCLE")
      end

      chain = {}
      (0..17).each do |index|
        url = "urn:c:#{index}"
        next_url = index.zero? ? nil : "urn:c:#{index - 1}"
        chain[url] = {
          "@context" => next_url ? { "@import" => next_url } : {},
        }
      end
      expect do
        described_class.encode({ "@context" => "urn:c:17", "x" => 1 },
                               contexts: chain)
      end.to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:cborld_context_depth)
        expect(error.limit).to eq(Canon::Cborld::MAX_CONTEXT_DEPTH)
      end
    end

    it "supports remote context documents whose @context is an array" do
      url = "urn:array"
      contexts = {
        url => {
          "@context" => [
            { "foo" => "ex:foo" },
            { "bar" => "ex:bar" },
          ],
        },
      }
      doc = { "@context" => url, "foo" => 1, "bar" => 2 }
      bytes = described_class.encode(doc, contexts: contexts)
      expect(described_class.decode(bytes, contexts: contexts)).to eq(doc)
    end

    it "supplies callerProvidedTable type tables" do
      entry = {
        "id" => 2,
        "typeTables" => { "context" => "callerProvidedTable" },
        "processingModel" => { "semanticCompression" => true,
                               "codecs" => {} },
      }
      doc = { "@context" => context_url, "foo" => "bar" }
      contexts = { context_url => { "@context" => { "foo" => "ex:foo" } } }
      expect do
        described_class.encode(doc, registry_entry: entry, contexts: contexts)
      end.to raise_error(Canon::CborLdRegistryError,
                         /caller-provided type tables/) do |error|
        expect(error.code).to eq("ERR_MISSING_TYPE_TABLE")
      end

      tables = { "context" => { context_url => 7 } }
      bytes = described_class.encode(doc, registry_entry: entry,
                                          contexts: contexts,
                                          type_tables: tables)
      suffix = Canon::Cbor.parse(bytes).content.items[1]
      expect(suffix.entries.to_h { |k, v| [k, v] }.fetch(
        Canon::Cbor::Value.unsigned(0),
      ).to_s).to eq("7")
      expect(described_class.decode(bytes, registry_entry: entry,
                                           contexts: contexts,
                                           type_tables: tables)).to eq(doc)
    end

    it "normalizes spec-shaped and published-shaped registry entries" do
      spec_entry = {
        "id" => 42,
        "typeTables" => {
          "context" => { "urn:c" => 5 },
          "url" => { "https://example.org/a" => 3 },
          "https://example.org/Type" => { "a" => 1, "b" => 2 },
        },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
      entry = described_class::RegistryEntry.from_hash(spec_entry, id: 42)
      expect(entry.type_tables.fetch("context")).to eq("urn:c" => 5)
      expect(entry.reverse_type_tables.fetch("url"))
        .to eq(3 => "https://example.org/a")

      published = {
        "id" => 43,
        "mode" => "default",
        "compressionTable" => [
          { "type" => "context", "table" => { 1 => "urn:a" } },
          { "type" => "url", "table" => { 2 => "https://e.org/b" } },
        ],
      }
      entry2 = described_class::RegistryEntry.from_hash(published, id: 43)
      expect(entry2.type_tables.fetch("context")).to eq("urn:a" => 1)
      expect(entry2.type_tables.fetch("url")).to eq("https://e.org/b" => 2)
      expect(entry2.processing_model).to be_nil

      array_tables = {
        "id" => 44,
        "typeTables" => [
          { "type" => "context", "table" => { "urn:x" => 9 } },
        ],
      }
      entry3 = described_class::RegistryEntry.from_hash(array_tables, id: 44)
      expect(entry3.type_tables).to eq("context" => { "urn:x" => 9 })
    end

    it "refuses malformed registry entries and unknown entries" do # rubocop:disable RSpec/ExampleLength
      expect do
        described_class::RegistryEntry.from_hash(
          { "id" => 1, "typeTables" => { "context" => { "a" => -1 } } },
          id: 1,
        )
      end.to raise_error(Canon::CborLdRegistryError,
                         /non-negative integer/)
      expect do
        described_class::RegistryEntry.from_hash(
          { "id" => 1, "typeTables" => { "context" => { 1 => "a", 2 => "a" } } },
          id: 1,
        )
      end.to raise_error(Canon::CborLdRegistryError, /same value/)
      expect do
        described_class::RegistryEntry.from_hash(
          { "id" => 1, "mode" => "mystery" }, id: 1
        )
      end.to raise_error(Canon::CborLdRegistryError, /unknown registry entry mode/)
      expect do
        described_class::RegistryEntry.from_hash(
          { "id" => 1, "processingModel" => "bad" }, id: 1
        )
      end.to raise_error(Canon::CborLdRegistryError, /processingModel must be a map/)
      expect do
        described_class.decode(
          [0xd9, 0xcb, 0x1d, 0x82, 0x18, 0xff, 0xa0].pack("C*"),
        )
      end.to raise_error(Canon::CborLdUnknownRegistryEntryError,
                         /unknown CBOR-LD registry entry/) do |error|
        expect(error.code).to eq("ERR_UNKNOWN_REGISTRY_ENTRY")
      end
      expect do
        described_class.encode({}, registry_entry: { "id" => 9,
                                                     "processingModel" => { "codecs" => { "url" => "bogus" } } })
      end.to raise_error(Canon::CborLdUnsupportedCodecError,
                         /unsupported CBOR-LD codec/) do |error|
        expect(error.code).to eq("ERR_UNSUPPORTED_CODEC")
      end
      expect do
        described_class.decode(
          [0xd9, 0xcb, 0x1d, 0x82, 0x01, 0xa0].pack("C*"),
          registry_entry: { "id" => 2 },
        )
      end.to raise_error(Canon::CborLdRegistryError,
                         /does not match|names registry entry/) do |error|
        expect(error.code).to eq("ERR_REGISTRY_ENTRY_MISMATCH")
      end
    end
  end

  describe "URL codec" do
    let(:context_url) { "urn:foo" }
    let(:context) do
      {
        "@context" => {
          "id" => "@id",
          "arbitraryPrefix" => "http://www.w3.org/2001/XMLSchema#",
          "foo" => {
            "@id" => "ex:foo",
            "@type" => "arbitraryPrefix:dateTime",
          },
        },
      }
    end
    let(:did_context) do
      {
        "@context" => {
          "id" => "@id",
          "event" => { "@id" => "ex:event", "@type" => "@id" },
        },
      }
    end
    let(:entry) do
      {
        "id" => 2,
        "typeTables" => { "context" => { context_url => 0x8000 } },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
    end

    def encode_doc(doc, registry_entry: entry, ctx: context)
      described_class.encode(doc, registry_entry: registry_entry,
                                  contexts: { context_url => ctx })
    end

    def roundtrip(doc, registry_entry: entry, ctx: context)
      bytes = encode_doc(doc, registry_entry: registry_entry, ctx: ctx)
      decoded = described_class.decode(
        bytes, registry_entry: registry_entry,
               contexts: { context_url => ctx }
      )
      expect(decoded).to eq(doc)
      bytes
    end

    it "encodes https and http URLs (reference implementation cross-check)" do
      doc = {
        "@context" => context_url,
        "id" => "https://test.example",
        "foo" => "2021-04-09T20:38:55Z",
      }
      bytes = roundtrip(doc)
      expect(bytes.unpack1("H*")).to eq(
        "d9cb1d8202a30019800018661a6070bb5f" \
        "186882026c746573742e6578616d706c65",
      )

      http_doc = {
        "@context" => context_url,
        "id" => "http://test.example",
        "foo" => "2021-04-09T20:38:55Z",
      }
      http_bytes = roundtrip(http_doc)
      expect(http_bytes.unpack1("H*")).to eq(
        "d9cb1d8202a30019800018661a6070bb5f" \
        "186882016c746573742e6578616d706c65",
      )
    end

    it "prioritizes the url dictionary and writes table codes as bytes" do
      doc = {
        "@context" => context_url,
        "id" => "https://test.example",
        "foo" => "2021-04-09T20:38:55Z",
      }
      url_entry = {
        "id" => 2,
        "typeTables" => {
          "context" => { context_url => 0x8000 },
          "url" => { "https://test.example" => 0x8001 },
        },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
      bytes = roundtrip(doc, registry_entry: url_entry)
      expect(bytes.unpack1("H*")).to eq(
        "d9cb1d8202a30019800018661a6070bb5f1868428001",
      )
    end

    it "encodes and decodes urn:uuid (lowercase binary, uppercase text)" do
      lower = {
        "@context" => context_url,
        "id" => "urn:uuid:188e8450-269e-11eb-b545-d3692cf35398",
      }
      lower_bytes = roundtrip(lower)
      expect(lower_bytes.unpack1("H*")).to include(
        "820350188e8450269e11ebb545d3692cf35398",
      )

      upper = {
        "@context" => context_url,
        "id" => "urn:uuid:75EF3FCC-9AE3-11EB-8E3E-10BF48838A41",
      }
      upper_bytes = roundtrip(upper)
      expect(upper_bytes.unpack1("H*")).to include(
        "8203782437354546334643432d394145332d313145422d384533452d313042463438383338413431",
      )

      expect do
        encode_doc({ "@context" => context_url,
                     "id" => "urn:uuid:not-a-uuid" })
      end.to raise_error(Canon::CborLdUnknownValueError,
                         /invalid UUID/) do |error|
        expect(error.code).to eq("ERR_INVALID_UUID")
      end
    end

    it "encodes and decodes did:key and did:v1:nym base58btc DID URLs" do
      key = "did:key:z6MkpTHR8VNsBxYAAWHut2Geadd9jSwuBV8xRoAnwWsdvktH"
      did_doc = {
        "@context" => context_url,
        "id" => key,
        "event" => "#{key}#z6MkpTHR8VNsBxYAAWHut2Geadd9jSwuBV8xRoAnwWsdvktH",
      }
      bytes = roundtrip(did_doc, ctx: did_context)
      expect(bytes.unpack1("H*")).to include(
        "821904015822ed0194966b7c08e405775f8de6cc1c4508f6eb227403e1025b2c8ad2d7477398c5b2",
      )

      nym = "did:v1:nym:z6MkpTHR8VNsBxYAAWHut2Geadd9jSwuBV8xRoAnwWsdvktH"
      nym_doc = {
        "@context" => context_url,
        "id" => nym,
        "event" => "#{nym}#not-base58-0",
      }
      nym_bytes = roundtrip(nym_doc, ctx: did_context)
      expect(nym_bytes.unpack1("H*")).to include("821904005822ed019496")

      # A DID URL outside the prefix table stays uncompressed.
      other = {
        "@context" => context_url,
        "id" => "did:web:example.org",
      }
      other_bytes = roundtrip(other, ctx: did_context)
      expect(other_bytes.unpack1("H*")).to include("7765623a6578616d706c652e6f7267")
    end

    it "encodes and decodes data URLs (reference implementation vectors)" do # rubocop:disable RSpec/ExampleLength
      data_url_context = {
        "@context" => {
          "data" => { "@id" => "ex:data", "@type" => "@id" },
        },
      }
      url = "https://example.org/context/v1"
      data_entry = {
        "id" => 2,
        "typeTables" => { "context" => { url => 0x8000 } },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
      vectors = [
        ["data:", "d9cb1d8202a2001980001864820460"],
        ["data:,", "d9cb1d8202a20019800018648204612c"],
        [["data:", "data:"],
         "d9cb1d8202a200198000186582820460820460"],
        ["data:;base64,", "d9cb1d8202a200198000186483046040"],
        ["data:image/gif;base64,",
         "d9cb1d8202a2001980001864830469696d6167652f67696640"],
        ["data:image/gif;base64," \
         "R0lGODdhAQABAIABAAAAAAAAACwAAAAAAQABAAACAkwBADs=",
         "d9cb1d8202a2001980001864830469696d6167652f67696658234749463837" \
         "61010001008001000000000000002c00000000010001000002024c01003b"],
        ["data:text/plain,test",
         "d9cb1d8202a200198000186482046f746578742f706c61696e2c74657374"],
        ["data:image/gif;base64," \
         "R0lGODdhAQABAIABAAAAAAAAACwAAAAAAQABAAACAkwBADs",
         "d9cb1d8202a200198000186482047840696d6167652f6769663b62617365" \
         "36342c52306c474f44646841514142414941424141414141414141414377" \
         "41414141414151414241414143416b7742414473"],
        ["data:,A%20brief%20note",
         "d9cb1d8202a20019800018648204712c4125323062726965662532306e6f7465"],
        ["data:text/plain;base64,SGVsbG8sIFdvcmxkIQ==",
         "d9cb1d8202a200198000186483046a746578742f706c61696e4d48656c6c6f2c20576f726c6421"],
      ]
      vectors.each do |data, expected|
        doc = { "@context" => url, "data" => data }
        bytes = described_class.encode(doc, registry_entry: data_entry,
                                            contexts: { url => data_url_context })
        expect(bytes.unpack1("H*")).to eq(expected)
        expect(described_class.decode(
                 bytes, registry_entry: data_entry,
                        contexts: { url => data_url_context }
               )).to eq(doc)
      end
    end
  end

  describe "XSD date and dateTime codecs" do
    let(:context_url) { "urn:foo" }
    let(:date_context) do
      {
        "@context" => {
          "arbitraryPrefix" => "http://www.w3.org/2001/XMLSchema#",
          "date" => { "@id" => "ex:date",
                      "@type" => "arbitraryPrefix:date" },
          "when" => { "@id" => "ex:when",
                      "@type" => "arbitraryPrefix:dateTime" },
        },
      }
    end
    let(:entry) do
      {
        "id" => 2,
        "typeTables" => { "context" => { context_url => 0x8000 } },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
    end

    def roundtrip(doc, registry_entry: entry)
      bytes = described_class.encode(doc, registry_entry: registry_entry,
                                          contexts: { context_url => date_context })
      expect(described_class.decode(
               bytes, registry_entry: registry_entry,
                      contexts: { context_url => date_context }
             )).to eq(doc)
      bytes
    end

    it "encodes xsd date and dateTime with prefix contexts" do
      date = { "@context" => context_url, "date" => "2021-04-09" }
      expect(roundtrip(date).unpack1("H*")).to eq(
        "d9cb1d8202a20019800018661a606f9900",
      )

      date_time = { "@context" => context_url,
                    "when" => "2021-04-09T20:38:55Z" }
      expect(roundtrip(date_time).unpack1("H*")).to eq(
        "d9cb1d8202a20019800018681a6070bb5f",
      )
    end

    it "encodes pre-epoch and millisecond timestamps losslessly" do
      pre = { "@context" => context_url, "date" => "1969-12-31" }
      bytes = roundtrip(pre)
      expect(bytes.unpack1("H*")).to include("3a0001517f")

      # Proleptic Gregorian calendar (ISO 8601 / ECMAScript), not Ruby's
      # default Julian-to-Gregorian switch.
      gregorian = { "@context" => context_url, "date" => "1000-01-01" }
      gregorian_suffix = Canon::Cbor.parse(roundtrip(gregorian))
        .content.items[1]
      gregorian_values = gregorian_suffix.entries.to_h do |key, item|
        [key, item]
      end.values
      expect(gregorian_values.map(&:to_s)).to include("-30610224000")

      millis = { "@context" => context_url,
                 "when" => "2021-04-09T20:38:55.123Z" }
      ms_bytes = roundtrip(millis)
      seconds = Time.utc(2021, 4, 9, 20, 38, 55).to_i
      array_hex = Canon::Cbor.encode_deterministic(
        Canon::Cbor::Value.array([
                                   Canon::Cbor::Value.unsigned(seconds),
                                   Canon::Cbor::Value.unsigned(123),
                                 ]),
      ).unpack1("H*")
      expect(ms_bytes.unpack1("H*")).to include("1868#{array_hex}")
    end

    it "leaves lossy or non-canonical date values as strings" do
      values = [
        "2021-04-09T20:38:55+01:00",
        "2021-04-09T20:38:55.5Z",
        "2021-04-09T20:38:55.1234Z",
        "2021-02-30",
        "2021-04-09T20:38:55",
        "-1000-01-01",
        "10000-01-01",
        "not-a-date",
      ]
      values.each do |value|
        doc = { "@context" => context_url, "when" => value }
        bytes = roundtrip(doc)
        suffix = Canon::Cbor.parse(bytes).content.items[1]
        entries = suffix.entries.to_h { |key, item| [key, item] }
        value_item = entries.values.find { |item| item.is_a?(Canon::Cbor::TextValue) }
        expect(value_item.text).to eq(value)
      end
    end

    it "round-trips a wide date and dateTime range" do
      doc = {
        "@context" => context_url,
        "date" => ["-1000-01-01", "0-01-01", "1000-01-01", "1969-12-31",
                   "1970-01-01", "2000-01-01", "3000-01-01", "10000-01-01"],
        "when" => ["-1000-01-01T00:00:00Z", "0-01-01T00:00:00Z",
                   "1000-01-01T00:00:00Z", "1960-01-01T00:00:00Z",
                   "1969-12-31T23:59:59Z", "1970-01-01T00:00:00Z",
                   "1000-01-01T00:00:00.123Z", "10000-01-01T00:00:00Z"],
      }
      expect(roundtrip(doc)).not_to be_empty
    end

    it "uses dictionary entries before the codec and encodes them as bytes" do
      table_entry = {
        "id" => 2,
        "typeTables" => {
          "context" => { context_url => 0x8000 },
          "http://www.w3.org/2001/XMLSchema#dateTime" => {
            "2021-04-09T20:38:55Z" => 0x8001,
          },
        },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
      doc = { "@context" => context_url, "when" => "2021-04-09T20:38:55Z" }
      bytes = roundtrip(doc, registry_entry: table_entry)
      expect(bytes.unpack1("H*")).to eq(
        "d9cb1d8202a2001980001868428001",
      )
    end
  end

  describe "multibase codec and scoped contexts" do
    let(:context_url) { "urn:foo" }
    let(:entry) do
      {
        "id" => 2,
        "typeTables" => { "context" => { context_url => 0x8000 } },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
    end

    def multibase_context
      {
        "@context" => {
          "foo" => {
            "@id" => "ex:foo",
            "@type" => "https://w3id.org/security#multibase",
          },
        },
      }
    end

    def scoped_bytes(doc, context)
      described_class.encode(doc, registry_entry: entry,
                                  contexts: { context_url => context })
    end

    def roundtrip(doc, context)
      bytes = scoped_bytes(doc, context)
      expect(described_class.decode(
               bytes, registry_entry: entry, contexts: { context_url => context }
             )).to eq(doc)
      bytes
    end

    it "encodes base58btc, base64url and base64pad multibase values" do
      doc = { "@context" => context_url, "foo" => ["MAQID", "zLdp", "uAQID"] }
      bytes = roundtrip(doc, multibase_context)
      expect(bytes.unpack1("H*")).to eq(
        "d9cb1d8202a200198000186583444d010203447a0102034475010203",
      )
    end

    it "compresses scoped-context values exactly like the reference impl" do
      type_scope = {
        "@context" => {
          "Foo" => {
            "@id" => "ex:Foo",
            "@context" => {
              "foo" => {
                "@id" => "ex:foo",
                "@type" => "https://w3id.org/security#multibase",
              },
            },
          },
          "other" => "ex:other",
        },
      }
      doc = { "@context" => context_url, "@type" => "Foo",
              "other" => { "foo" => ["MAQID", "zLdp", "uAQID"] } }
      expect(roundtrip(doc, type_scope).unpack1("H*")).to eq(
        "d9cb1d8202a3001980000218641866a1186983654d41514944647a4c6470657541514944",
      )

      property_scope = {
        "@context" => {
          "nest" => {
            "@id" => "ex:nest",
            "@context" => {
              "foo" => {
                "@id" => "ex:foo",
                "@type" => "https://w3id.org/security#multibase",
              },
            },
          },
        },
      }
      property_doc = { "@context" => context_url,
                       "nest" => { "foo" => ["MAQID", "zLdp", "uAQID"] } }
      expect(roundtrip(property_doc, property_scope).unpack1("H*")).to eq(
        "d9cb1d8202a2001980001864a1186783444d010203447a0102034475010203",
      )
    end

    it "honors @propagate=false and reverts type-scoped terms" do
      context = {
        "@context" => {
          "foo" => "ex:foo",
          "other" => "ex:other",
          "nest" => {
            "@id" => "ex:nest",
            "@context" => {
              "@propagate" => false,
              "foo" => {
                "@id" => "ex:foo",
                "@type" => "https://w3id.org/security#multibase",
              },
            },
          },
        },
      }
      doc = {
        "@context" => context_url,
        "nest" => {
          "foo" => ["MAQID", "zLdp", "uAQID"],
          "other" => { "foo" => ["MAQID", "zLdp", "uAQID"] },
        },
      }
      expect(roundtrip(doc, context).unpack1("H*")).to eq(
        "d9cb1d8202a2001980001866a2186583444d010203447a0102034475010203" \
        "1868a1186583654d41514944647a4c6470657541514944",
      )
    end

    it "allows protected redefinition with the same definition only" do
      protected_context = {
        "@context" => {
          "@protected" => true,
          "foo" => "ex:foo",
          "Foo" => {
            "@id" => "ex:Foo",
            "@context" => { "foo" => "ex:foo" },
          },
        },
      }
      doc = { "@context" => context_url, "@type" => "Foo" }
      expect(roundtrip(doc, protected_context).unpack1("H*")).to eq(
        "d9cb1d8202a200198000021864",
      )

      conflicting = {
        "@context" => [
          { "@protected" => true, "foo" => "ex:foo" },
          { "foo" => "ex:bar" },
        ],
        "foo" => "x",
      }
      expect do
        scoped_bytes(conflicting, multibase_context)
      end.to raise_error(Canon::CborLdTermDefinitionError,
                         /protected term/) do |error|
        expect(error.code).to eq("ERR_PROTECTED_TERM_REDEFINITION")
      end
    end

    it "compresses multibase values through a type dictionary" do
      table_entry = {
        "id" => 2,
        "typeTables" => {
          "context" => { context_url => 0x8000 },
          "https://w3id.org/security#multibase" => {
            "MAQID" => 0x8001, "zLdp" => 0x8002, "uAQID" => 0x8003
          },
        },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
      doc = { "@context" => context_url, "foo" => ["MAQID", "zLdp", "uAQID"] }
      bytes = described_class.encode(
        doc, registry_entry: table_entry,
             contexts: { context_url => multibase_context }
      )
      expect(bytes.unpack1("H*")).to eq(
        "d9cb1d8202a200198000186583198001198002198003",
      )
      expect(described_class.decode(
               bytes, registry_entry: table_entry,
                      contexts: { context_url => multibase_context }
             )).to eq(doc)
    end

    it "refuses malformed multibase payloads cleanly" do
      ["z0OIl", "uA", "uAQID=", "u!"].each do |value|
        expect do
          described_class.encode(
            { "@context" => context_url, "foo" => value },
            registry_entry: entry,
            contexts: { context_url => multibase_context },
          )
        end.to raise_error(Canon::CborLdUnknownValueError,
                           /invalid .* multibase/) do |error|
          expect(error.code).to eq("ERR_INVALID_MULTIBASE")
        end
      end
    end

    it "handles native JSON values and none/typed dictionaries" do
      doc = {
        "@context" => { "foo" => "ex:foo" },
        "foo" => [-1, 0, 1, true, false, 1.1, 1.0, -1.1, "text"],
      }
      entry_without_tables = { "id" => 1 }
      bytes = described_class.encode(doc,
                                     registry_entry: entry_without_tables)
      expect(bytes.unpack1("H*")).to eq(
        "d9cb1d8201a200a163666f6f6665783a666f6f186589200001f5f4" \
        "fb3ff199999999999a01fbbff199999999999a6474657874",
      )
      expect(described_class.decode(bytes)).to eq(doc)

      none_entry = {
        "id" => 2,
        "typeTables" => { "none" => { "abcde" => 0x8000 } },
        "processingModel" => {
          "semanticCompression" => true,
          "codecs" => default_codecs,
        },
      }
      none_doc = { "@context" => { "foo" => "example.com/bar#foo" },
                   "foo" => "abcde" }
      none_bytes = described_class.encode(none_doc,
                                          registry_entry: none_entry)
      expect(none_bytes.unpack1("H*")).to include("1864428000")
      expect(described_class.decode(none_bytes,
                                    registry_entry: none_entry))
        .to eq(none_doc)
    end
  end

  describe "malformed inputs and structured errors" do
    let(:tag) { Canon::Cborld::TAG }

    def wire(id, document_bytes, tag_value: tag)
      Canon::Cbor.encode_deterministic(
        Canon::Cbor::Value.tag(
          tag_value,
          Canon::Cbor::Value.array([id, document_bytes]),
        ),
      )
    end

    def text(value)
      Canon::Cbor::Value.text(value)
    end

    it "refuses malformed CBOR-LD payloads with structured errors" do # rubocop:disable RSpec/ExampleLength, RSpec/MultipleExpectations
      expect { described_class.decode("\x00") }
        .to raise_error(Canon::CborLdTagError,
                        /not tagged|requires tag/) do |error|
          expect(error.code).to eq("ERR_NON_CBOR_LD_TAG")
        end
      expect { described_class.decode([0xc0, 0xa0].pack("C*")) }
        .to raise_error(Canon::CborLdTagError) do |error|
          expect(error.code).to eq("ERR_NON_CBOR_LD_TAG")
        end
      expect do
        described_class.decode([0xd9, 0xcb, 0x1d, 0x81, 0x00].pack("C*"))
      end.to raise_error(Canon::CborLdMalformedPayloadError,
                         /two-element array/) do |error|
        expect(error.code).to eq("ERR_INVALID_PAYLOAD_STRUCTURE")
      end
      expect do
        described_class.decode([0xd9, 0xcb, 0x1d, 0x82, 0x20, 0xa0].pack("C*"))
      end.to raise_error(Canon::CborLdMalformedPayloadError,
                         /unsigned integer/)
      expect do
        described_class.decode("\xd9\xcb\x1d\x82".b)
      end.to raise_error(Canon::CborLdMalformedPayloadError,
                         /malformed CBOR-LD payload/)
      expect { described_class.decode(nil) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /String of bytes/)
      expect { described_class.decode(123) }
        .to raise_error(Canon::CborLdMalformedPayloadError)

      scalar_document = wire(Canon::Cbor::Value.unsigned(1), text("x"))
      expect { described_class.decode(scalar_document) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /map or an array/)
      nested_tag = wire(
        Canon::Cbor::Value.unsigned(1),
        Canon::Cbor::Value.tag(1, text("x")),
      )
      expect { described_class.decode(nested_tag) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /nested CBOR tag/)
      undefined_item = wire(
        Canon::Cbor::Value.unsigned(1),
        Canon::Cbor::Value.undefined,
      )
      expect { described_class.decode(undefined_item) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /undefined/)
      simple_item = wire(
        Canon::Cbor::Value.unsigned(1),
        Canon::Cbor::Value.simple(5),
      )
      expect { described_class.decode(simple_item) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /simple value/)
      nan = wire(
        Canon::Cbor::Value.unsigned(1),
        Canon::Cbor::Value.float(Float::NAN),
      )
      expect { described_class.decode(nan) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /non-finite/)

      bytes = described_class.encode({ "a" => 1 })
      expect { described_class.decode(bytes + "\x00".b) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /trailing bytes/)
    end

    it "refuses invalid documents at encode time" do
      expect { described_class.encode('{"a":1,"a":2}') }
        .to raise_error(Canon::CborLdInvalidDocumentError,
                        /duplicate key/) do |error|
          expect(error.code).to eq("ERR_INVALID_DOCUMENT")
        end
      expect { described_class.encode("{bad") }
        .to raise_error(Canon::CborLdInvalidDocumentError)
      expect { described_class.encode("123") }
        .to raise_error(Canon::CborLdInvalidDocumentError)
      expect { described_class.encode({ 1 => "a" }) }
        .to raise_error(Canon::CborLdInvalidDocumentError,
                        /key .* must be a string/)
      expect { described_class.encode({ "a" => Float::INFINITY }) }
        .to raise_error(Canon::CborLdInvalidDocumentError,
                        /non-finite/)
      expect { described_class.encode({ "a" => Object.new }) }
        .to raise_error(Canon::CborLdInvalidDocumentError,
                        /unsupported JSON type/) do |error|
        expect(error.code).to eq("ERR_UNSUPPORTED_JSON_TYPE")
      end
    end

    it "refuses invalid term definitions and payload term identifiers" do
      expect do
        described_class.encode({ "@context" => { "foo" => [] },
                                 "foo" => "x" })
      end.to raise_error(Canon::CborLdTermDefinitionError,
                         /must be a string or an object/) do |error|
        expect(error.code).to eq("ERR_INVALID_TERM_DEFINITION")
      end

      unknown_term = wire(
        Canon::Cbor::Value.unsigned(1),
        Canon::Cbor::Value.map([
                                 [Canon::Cbor::Value.unsigned(100), text("x")],
                               ]),
      )
      expect { described_class.decode(unknown_term) }
        .to raise_error(Canon::CborLdUnknownTermError,
                        /unknown CBOR-LD term identifier/) do |error|
        expect(error.code).to eq("ERR_UNKNOWN_CBORLD_TERM_ID")
      end

      entry = {
        "id" => 2,
        "typeTables" => { "none" => { "x" => 1 } },
        "processingModel" => { "semanticCompression" => false,
                               "codecs" => {} },
      }
      integer_key = wire(
        Canon::Cbor::Value.unsigned(2),
        Canon::Cbor::Value.map([
                                 [Canon::Cbor::Value.unsigned(1), text("x")],
                               ]),
      )
      expect { described_class.decode(integer_key, registry_entry: entry) }
        .to raise_error(Canon::CborLdUnknownTermError,
                        /must be a string/)
    end

    it "refuses unknown compressed values and contexts" do # rubocop:disable RSpec/ExampleLength, RSpec/MultipleExpectations
      entry = {
        "id" => 2,
        "typeTables" => { "url" => { "x" => 1 } },
        "processingModel" => { "semanticCompression" => false,
                               "codecs" => {} },
      }
      payload = wire(
        Canon::Cbor::Value.unsigned(2),
        Canon::Cbor::Value.map([
                                 [text("@context"), Canon::Cbor::Value.map([
                                                                             [text("id"), text("@id")],
                                                                           ])],
                                 [text("id"), Canon::Cbor::Value.bytes("\x05".b)],
                               ]),
      )
      expect { described_class.decode(payload, registry_entry: entry) }
        .to raise_error(Canon::CborLdUnknownValueError,
                        /unknown compressed value/) do |error|
        expect(error.code).to eq("ERR_UNKNOWN_COMPRESSED_VALUE")
      end

      context_entry = {
        "id" => 2,
        "typeTables" => { "none" => { "x" => 1 } },
        "processingModel" => { "semanticCompression" => false,
                               "codecs" => {} },
      }
      payload = wire(
        Canon::Cbor::Value.unsigned(2),
        Canon::Cbor::Value.map([
                                 [text("@context"), Canon::Cbor::Value.unsigned(1)],
                               ]),
      )
      expect do
        described_class.decode(payload, registry_entry: context_entry)
      end.to raise_error(Canon::CborLdInvalidContextError,
                         /undefined compressed context/) do |error|
        expect(error.code).to eq("ERR_UNDEFINED_COMPRESSED_CONTEXT")
      end

      both_contexts = wire(
        Canon::Cbor::Value.unsigned(1),
        Canon::Cbor::Value.map([
                                 [Canon::Cbor::Value.unsigned(0), text("https://e.org/c")],
                                 [Canon::Cbor::Value.unsigned(1),
                                  Canon::Cbor::Value.array([])],
                               ]),
      )
      expect do
        described_class.decode(both_contexts)
      end.to raise_error(Canon::CborLdInvalidContextError,
                         /both singular and plural/) do |error|
        expect(error.code).to eq("ERR_INVALID_ENCODED_CONTEXT")
      end

      plural_context = wire(
        Canon::Cbor::Value.unsigned(1),
        Canon::Cbor::Value.map([
                                 [Canon::Cbor::Value.unsigned(1), text("not-an-array")],
                               ]),
      )
      expect do
        described_class.decode(plural_context)
      end.to raise_error(Canon::CborLdInvalidContextError,
                         /must be an array/)
    end

    it "refuses decoded byte sequences and non-string map keys" do
      byte_payload = wire(
        Canon::Cbor::Value.unsigned(0),
        Canon::Cbor::Value.map([
                                 [text("a"), Canon::Cbor::Value.bytes("\x01".b)],
                               ]),
      )
      expect { described_class.decode(byte_payload) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /byte sequence/)

      int_key_payload = wire(
        Canon::Cbor::Value.unsigned(0),
        Canon::Cbor::Value.map([
                                 [Canon::Cbor::Value.unsigned(1), text("x")],
                               ]),
      )
      expect { described_class.decode(int_key_payload) }
        .to raise_error(Canon::CborLdMalformedPayloadError,
                        /non-string map key/)
    end

    it "enforces the CBOR and conversion hazard limits" do
      nested = "leaf"
      140.times { nested = [nested] }
      expect do
        described_class.encode({ "a" => nested })
      end.to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:cborld_depth).or eq(:cbor_depth)
      end

      # 140 nested one-element arrays after the tagged array header.
      payload = Canon::Cborld::PREFIX + "\x00".b +
        ("\x81".b * 139) + "\x80".b
      expect { described_class.decode(payload) }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:cbor_depth)
      end
    end
  end
end
