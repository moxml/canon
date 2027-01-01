# frozen_string_literal: true

require "spec_helper"
require "openssl"

# JSON-LD 1.1 expansion to RDF and RDFC-1.0 canonicalization
# (moxml/canon#486) tests.
#
# Vector provenance:
#
# * W3C JSON-LD 1.1 Processing Algorithms and API `toRdf` evaluation
#   suite subset vendored at `spec/fixtures/jsonld/` (upstream
#   `w3c/json-ld-api` commit
#   `fd4f7eb41f679fb73a54923143c473c3a1d06093`, see `PROVENANCE.md`
#   there): every `manifest.json` entry must produce canonical N-Quads
#   identical to the RDFC-1.0 canonical form of its expected output, and
#   every negative entry must raise `Canon::Error`.
# * The `@json` literal vector transcribes Example 22 of the W3C
#   JSON-LD 1.1 API Recommendation, Section 8.6 (canonicalized JSON
#   literal: `[56,{"1":[],"10":null,"d":true}]`).
# * The fixed digest vectors are SHA-256 digests of canonical N-Quads
#   strings written out literally in the spec and hashed independently
#   (e.g. `printf '...' | shasum -a 256`).
# * The remaining examples pin the module API, the offline context
#   loader, the hazard limits and the CBOR-LD hooks. Ported to
#   canon-rs tests/jsonld.rs.
#
# The vendored W3C toRdf suite subset is case-counted for the published
# conformance matrix (moxml/canon#409): `JsonldSuiteGate` drives the same
# manifest the assertions below run over.
module JsonldSuiteGate
  ROOT = File.expand_path("../fixtures/jsonld", __dir__).freeze

  module_function

  def manifest
    @manifest ||= Canon::JsonParsing.parse(
      File.read(File.join(ROOT, "manifest.json")),
    )
  end

  def contexts_map
    @contexts_map ||= Dir[File.join(ROOT, "toRdf", "**", "*context*.jsonld")]
      .to_h do |path|
        rel = path.delete_prefix("#{ROOT}/")
        ["https://w3c.github.io/json-ld-api/tests/#{rel}", File.read(path)]
      end
  end

  def kwargs_for(entry)
    option = entry["option"] || {}
    kwargs = {
      contexts: contexts_map,
      base: option["base"] || "#{manifest.fetch('baseIri')}#{entry['input']}",
    }
    case option["rdfDirection"]
    when "i18n-datatype" then kwargs[:rdf_direction] = :i18n_datatype
    when "compound-literal" then kwargs[:rdf_direction] = :compound_literal
    end
    if option["expandContext"]
      kwargs[:expand_context] =
        File.read(File.join(ROOT, option["expandContext"]))
    end
    kwargs
  end

  def outcome(entry)
    input = File.read(File.join(ROOT, entry.fetch("input")))
    if entry["expect"]
      expected = Canon::Rdfc.canonicalize(
        File.read(File.join(ROOT, entry["expect"])),
      )
      Canon::Jsonld.canonical_rdf(input, **kwargs_for(entry)) == expected ? :passed : :failed
    else
      begin
        Canon::Jsonld.canonical_rdf(input, **kwargs_for(entry))
        :failed
      rescue Canon::Error
        :passed
      end
    end
  rescue StandardError
    :failed
  end

  def record_conformance
    tests = manifest.fetch("tests")
    outcomes = tests.map { |entry| outcome(entry) }
    positive = tests.count { |entry| entry["expect"] }
    ConformanceRegistry.record(
      suite: "W3C JSON-LD 1.1 toRdf suite subset",
      lane: "jsonld: Canon::Jsonld",
      total: outcomes.length,
      passed: outcomes.count(:passed),
      notes: "#{positive} positive and #{tests.length - positive} negative " \
             "evaluation tests; expected outputs compared as RDFC-1.0 " \
             "canonical N-Quads",
    )
  end
end

# Gate for the vendored JSON-LD 1.2 draft toRdf delta subset
# (moxml/canon#529): open W3C draft PR cases alongside the 1.1 fixtures.
# Draft tests without a ledger family must pass; tests with a ledger
# family must reproduce their recorded divergence (a stale ledger entry
# fails this gate).
module Jsonld12DraftGate
  ROOT = File.expand_path("../fixtures/jsonld/draft12", __dir__).freeze

  module_function

  def manifest
    @manifest ||= Canon::JsonParsing.parse(
      File.read(File.join(ROOT, "manifest.json")),
    )
  end

  def kwargs_for(entry)
    option = entry["option"] || {}
    {
      base: option["base"] || "#{manifest.fetch('baseIri')}#{entry['input']}",
    }
  end

  def outcome(entry)
    input = File.read(File.join(ROOT, entry.fetch("input")))
    expected_raw = File.read(File.join(ROOT, entry.fetch("expect")))
    expected = expected_raw.strip.empty? ? "" : Canon::Rdfc.canonicalize(expected_raw)
    canonical = Canon::Jsonld.canonical_rdf(input, **kwargs_for(entry))
    canonical == expected ? :passed : :failed
  rescue StandardError
    :failed
  end

  def ledger_counts
    manifest.fetch("tests").each_with_object({}) do |entry, counts|
      family = entry["ledger_family"]
      next unless family && outcome(entry) == :failed

      counts[family] = counts.fetch(family, 0) + 1
    end
  end

  def record_conformance
    tests = manifest.fetch("tests")
    passed = tests.count { |entry| outcome(entry) == :passed }
    ledger = ledger_counts
    ledger_summary = ledger.map { |family, count| "#{family}: #{count}" }.join(", ")
    ConformanceRegistry.record(
      suite: "W3C JSON-LD 1.2 draft toRdf delta subset",
      lane: "jsonld: Canon::Jsonld",
      total: tests.length,
      passed: passed,
      ledger: ledger,
      notes: "#{passed} draft tests pass, #{tests.length - passed} ledgered " \
             "(#{ledger_summary}); open W3C PR drafts #770, #585, #720, #721",
    )
  end
end

RSpec.describe Canon::Jsonld do
  def fixture_dir
    File.join(__dir__, "../fixtures/jsonld")
  end

  def contexts_map
    @contexts_map ||= Dir[File.join(fixture_dir, "toRdf", "**",
                                    "*context*.jsonld")].to_h do |path|
      rel = path.delete_prefix("#{fixture_dir}/")
      ["https://w3c.github.io/json-ld-api/tests/#{rel}", File.read(path)]
    end
  end

  def manifest
    @manifest ||= Canon::JsonParsing.parse(File.read(File.join(fixture_dir, "manifest.json")))
  end

  def jsonld_doc(hash)
    Canon::JsonParsing.generate(hash)
  end

  describe "W3C JSON-LD 1.1 toRdf suite subset" do
    it "passes every vendored positive and negative evaluation test" do
      tests = JsonldSuiteGate.manifest.fetch("tests")
      failures = []
      tests.each do |entry|
        input = File.read(File.join(fixture_dir, entry.fetch("input")))
        kwargs = JsonldSuiteGate.kwargs_for(entry)
        if entry["expect"]
          expected = Canon::Rdfc.canonicalize(
            File.read(File.join(fixture_dir, entry["expect"])),
          )
          actual = described_class.canonical_rdf(input, **kwargs)
          failures << "#{entry['id']} #{entry['name']}" if actual != expected
        else
          begin
            described_class.canonical_rdf(input, **kwargs)
            failures << "#{entry['id']} #{entry['name']} (no error)"
          rescue Canon::Error
            nil
          end
        end
      end
      expect(tests.length).to eq(78)
      expect(failures).to be_empty
    end

    it "records the W3C JSON-LD toRdf conformance matrix row" do
      expect(JsonldSuiteGate.manifest.fetch("tests").length).to eq(78)
      JsonldSuiteGate.record_conformance if ConformanceRegistry.enabled?
    end
  end

  describe "W3C JSON-LD 1.2 draft toRdf delta subset" do
    it "passes the draft12 expected-pass tests" do
      tests = Jsonld12DraftGate.manifest.fetch("tests")
        .reject { |entry| entry["ledger_family"] }
      expect(tests.map { |entry| entry["id"] })
        .to contain_exactly("#tc039", "#tc040", "#tpr44")
      failures = tests.reject do |entry|
        Jsonld12DraftGate.outcome(entry) == :passed
      end
      expect(failures.map { |entry| "#{entry['id']} #{entry['name']}" })
        .to be_empty
    end

    it "ledgers the known draft12 divergences without stale entries" do
      tests = Jsonld12DraftGate.manifest.fetch("tests")
      ledgered = tests.select { |entry| entry["ledger_family"] }
      expect(ledgered.map { |entry| entry["ledger_family"] }.tally).to eq(
        "container_null" => 1,
        "graph_container_array" => 4,
      )
      unexpected = tests.reject { |entry| entry["ledger_family"] }
        .reject { |entry| Jsonld12DraftGate.outcome(entry) == :passed }
      expect(unexpected).to be_empty
      stale = ledgered.select do |entry|
        Jsonld12DraftGate.outcome(entry) == :passed
      end
      expect(stale.map { |entry| entry["id"] }).to be_empty
    end

    it "records the W3C JSON-LD 1.2 draft conformance matrix row" do
      expect(Jsonld12DraftGate.manifest.fetch("tests").length).to eq(8)
      Jsonld12DraftGate.record_conformance if ConformanceRegistry.enabled?
    end
  end

  describe "entry points and canonical digests" do
    let(:simple_json) do
      jsonld_doc(
        "@context" => { "ex" => "http://example.org/" },
        "@id" => "http://example.org/a",
        "ex:name" => "Alice",
      )
    end

    it "expands to an RDF dataset of quads" do
      dataset = described_class.expand(simple_json)
      expect(dataset).to be_a(Canon::Rdfc::Dataset)
      expect(dataset.quads.length).to eq(1)
      quad = dataset.quads.first
      expect(quad.subject).to eq(Canon::Rdfc::Iri.new("http://example.org/a"))
      expect(quad.predicate).to eq("http://example.org/name")
      expect(quad.object).to be_a(Canon::Rdfc::Literal)
      expect(quad.object.lexical_form).to eq("Alice")
      expect(quad.object.datatype).to eq(Canon::Rdfc::XSD_STRING)
    end

    it "produces canonical N-Quads and the fixed SHA-256 digest" do
      expect(described_class.canonical_rdf(simple_json))
        .to eq("<http://example.org/a> <http://example.org/name> \"Alice\" .\n")
      expect(described_class.canonical_digest(simple_json))
        .to eq("25004c257c0e7f52a66392c785deafc1d8e8826dfda0cc3796df1bce05b6cf00")
      expect(Canon.jsonld_canonical_rdf(simple_json))
        .to eq(described_class.canonical_rdf(simple_json))
      expect(Canon.jsonld_canonical_digest(simple_json))
        .to eq(described_class.canonical_digest(simple_json))
    end

    it "pins the integer canonical literal digest" do
      doc = jsonld_doc(
        "@context" => { "chem" => "http://example/chem#" },
        "chem:protons" => 12,
      )
      expect(described_class.canonical_rdf(doc)).to eq(
        "_:c14n0 <http://example/chem#protons> " \
        "\"12\"^^<http://www.w3.org/2001/XMLSchema#integer> .\n",
      )
      expect(described_class.canonical_digest(doc))
        .to eq("9952c019ab9f0b3a4b4f6ee0b5a352d79c00511ca945131a8506b99d59f3ae05")
    end

    it "pins the empty-list canonical digest" do
      doc = jsonld_doc(
        "@context" => { "ex" => "http://example.org/" },
        "@id" => "http://example.org/a",
        "ex:list" => { "@list" => [] },
      )
      expect(described_class.canonical_rdf(doc)).to eq(
        "<http://example.org/a> <http://example.org/list> " \
        "<http://www.w3.org/1999/02/22-rdf-syntax-ns#nil> .\n",
      )
      expect(described_class.canonical_digest(doc))
        .to eq("238b9023f43709a693c530cfafb16dc165b7c0ed9a0a86d64dc98e1d18b40db9")
    end

    it "is deterministic and idempotent under RDFC-1.0" do
      canonical = described_class.canonical_rdf(simple_json)
      expect(described_class.canonical_rdf(simple_json)).to eq(canonical)
      expect(Canon::Rdfc.canonicalize(canonical)).to eq(canonical)
      expect(described_class.canonical_digest(simple_json))
        .to eq(OpenSSL::Digest::SHA256.hexdigest(canonical))
    end
  end

  describe "equivalence and blank node relabeling" do
    def node_doc(id, label)
      jsonld_doc(
        "@context" => { "ex" => "http://example.org/" },
        "@id" => id,
        "ex:name" => { "@value" => label, "@language" => "en" },
        "ex:knows" => { "@id" => "_:target" },
      )
    end

    it "treats relabeled blank nodes and reordered properties as equivalent" do
      first = jsonld_doc(
        "@context" => { "ex" => "http://example.org/" },
        "ex:knows" => [{ "@id" => "_:a" }, { "@id" => "_:b" }],
        "ex:owner" => { "ex:name" => "Alice" },
      )
      second = jsonld_doc(
        "@context" => { "ex" => "http://example.org/" },
        "ex:owner" => { "ex:name" => "Alice" },
        "ex:knows" => [{ "@id" => "_:x" }, { "@id" => "_:y" }],
      )
      expect(described_class.equivalent?(first, second)).to be(true)
      expect(Canon.jsonld_equivalent?(first, second)).to be(true)
      expect(described_class.canonical_digest(first))
        .to eq(described_class.canonical_digest(second))
      expect(described_class.equivalent?(first, node_doc("_:x", "Bob")))
        .to be(false)
    end

    it "relabels the same blank node consistently" do
      doc = jsonld_doc(
        "@context" => { "ex" => "http://example.org/" },
        "ex:a" => { "@id" => "_:b0" },
        "ex:b" => { "@id" => "_:b0" },
      )
      expect(described_class.canonical_rdf(doc).scan("_:c14n0").length).to eq(2)
    end
  end

  describe "literals, numbers and JSON literals" do
    it "round-trips booleans, integers and doubles in canonical XSD form" do
      doc = jsonld_doc(
        "@context" => {
          "ex" => "http://example.org/",
          "double" => { "@id" => "http://example.org/double",
                        "@type" => "http://www.w3.org/2001/XMLSchema#double" },
        },
        "@id" => "http://example.org/n",
        "ex:flag" => [true, false],
        "ex:int" => [8, 1.0, -0.0],
        "ex:float" => [5.3, 2.2, 1e21],
        "double" => 1,
      )
      canonical = described_class.canonical_rdf(doc)
      expect(canonical).to include(
        "<http://example.org/n> <http://example.org/flag> " \
        "\"true\"^^<http://www.w3.org/2001/XMLSchema#boolean> .",
      )
      expect(canonical).to include(
        "\"8\"^^<http://www.w3.org/2001/XMLSchema#integer>",
      )
      expect(canonical).to include(
        "\"1\"^^<http://www.w3.org/2001/XMLSchema#integer>",
      )
      expect(canonical).not_to include("-0")
      expect(canonical).to include(
        "\"5.3E0\"^^<http://www.w3.org/2001/XMLSchema#double>",
      )
      expect(canonical).to include(
        "\"2.2E0\"^^<http://www.w3.org/2001/XMLSchema#double>",
      )
      expect(canonical).to include(
        "\"1.0E21\"^^<http://www.w3.org/2001/XMLSchema#double>",
      )
      expect(canonical).to include(
        "\"1.0E0\"^^<http://www.w3.org/2001/XMLSchema#double>",
      )
    end

    it "canonicalizes @json literals with RFC 8785 JCS (spec Example 22)" do
      doc = jsonld_doc(
        "@context" => {
          "@version" => 1.1,
          "e" => { "@id" => "http://example.org/vocab#json",
                   "@type" => "@json" },
        },
        "e" => [56.0, { "d" => true, "10" => nil, "1" => [] }],
      )
      dataset = described_class.expand(doc)
      literal = dataset.quads.first.object
      expect(literal).to be_a(Canon::Rdfc::Literal)
      expect(literal.lexical_form)
        .to eq('[56,{"1":[],"10":null,"d":true}]')
      expect(literal.datatype)
        .to eq("http://www.w3.org/1999/02/22-rdf-syntax-ns#JSON")
    end

    it "renders @direction as i18n datatype and compound literal" do
      doc = jsonld_doc(
        "http://example.org/label" => {
          "@value" => "no language", "@direction" => "rtl"
        },
      )
      i18n = described_class.canonical_rdf(doc, rdf_direction: :i18n_datatype)
      expect(i18n).to include(
        "\"no language\"^^<https://www.w3.org/ns/i18n#_rtl>",
      )
      compound = described_class.canonical_rdf(
        doc, rdf_direction: :compound_literal
      )
      expect(compound).to include(
        "<http://www.w3.org/1999/02/22-rdf-syntax-ns#value> " \
        "\"no language\" .",
      )
      expect(compound).to include(
        "<http://www.w3.org/1999/02/22-rdf-syntax-ns#direction> \"rtl\" .",
      )
      plain = described_class.canonical_rdf(doc)
      expect(plain).not_to include("i18n")
      expect do
        described_class.canonical_rdf(doc, rdf_direction: :bogus)
      end.to raise_error(Canon::JsonLdError, /unsupported rdf_direction/)
    end
  end

  describe "offline context loader" do
    let(:remote_doc) do
      jsonld_doc("@context" => "https://example.org/ctx.jsonld",
                 "@id" => "http://example.org/a",
                 "name" => "Alice")
    end
    let(:context_text) do
      '{"@context":{"name":"http://example.org/name"}}'
    end

    it "refuses remote contexts by default with a clear error" do
      expect { described_class.canonical_rdf(remote_doc) }
        .to raise_error(Canon::JsonLdRemoteContextError,
                        /remote context refused: https:\/\/example\.org\/ctx\.jsonld/)
    end

    it "resolves remote contexts from the static context map" do
      canonical = described_class.canonical_rdf(
        remote_doc,
        contexts: { "https://example.org/ctx.jsonld" => context_text },
      )
      expect(canonical)
        .to eq("<http://example.org/a> <http://example.org/name> \"Alice\" .\n")
    end

    it "accepts an explicit resolver and refuses a nil answer" do
      resolved = described_class.canonical_rdf(
        remote_doc,
        resolver: ->(url) { url == "https://example.org/ctx.jsonld" ? context_text : nil },
      )
      expect(resolved).to include("<http://example.org/name> \"Alice\"")
      expect do
        described_class.canonical_rdf(remote_doc, resolver: ->(_url) {})
      end.to raise_error(Canon::JsonLdRemoteContextError, /remote context refused/)
    end

    it "resolves relative context URLs against the document base" do
      doc = jsonld_doc("@context" => "ctx.jsonld",
                       "@id" => "http://example.org/a",
                       "name" => "Alice")
      canonical = described_class.canonical_rdf(
        doc,
        base: "https://example.org/dir/doc.jsonld",
        contexts: {
          "https://example.org/dir/ctx.jsonld" =>
            '{"@context":{"name":"http://example.org/name"}}',
        },
      )
      expect(canonical).to include("<http://example.org/name> \"Alice\"")
    end

    it "applies expand_context before the document's own context" do
      doc = jsonld_doc("@id" => "http://example.org/a", "name" => "Alice")
      canonical = described_class.canonical_rdf(
        doc,
        expand_context: { "@context" => { "name" => "http://example.org/name" } },
      )
      expect(canonical).to include("<http://example.org/name> \"Alice\"")
    end
  end

  describe "hazard limits" do
    it "refuses documents nested deeper than max_depth" do
      depth = 12
      nested = "#{'[' * depth}1#{']' * depth}"
      doc = %({"@context":{"ex":"http://example.org/"},"ex:p":#{nested}})
      expect { described_class.canonical_rdf(doc, max_depth: 4) }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:jsonld_depth)
        expect(error.limit).to eq(4)
        expect(error.actual).to be > 4
      end
    end

    it "refuses documents past max_nodes" do
      doc = jsonld_doc(
        "@context" => { "ex" => "http://example.org/" },
        "ex:p" => (1..10).to_a,
      )
      expect { described_class.canonical_rdf(doc, max_nodes: 3) }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:jsonld_nodes)
        expect(error.limit).to eq(3)
        expect(error.actual).to eq(4)
      end
    end

    it "refuses documents producing more quads than max_quads" do
      doc = jsonld_doc(
        "@context" => { "ex" => "http://example.org/" },
        "@id" => "http://example.org/a",
        "ex:p" => %w[one two three],
      )
      expect(described_class.expand(doc, max_quads: 3).quads.length).to eq(3)
      expect { described_class.canonical_rdf(doc, max_quads: 2) }
        .to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:jsonld_quads)
        expect(error.limit).to eq(2)
        expect(error.actual).to eq(3)
      end
    end

    it "bounds remote context chaining with max_context_depth" do
      cyclic = '{"@context":"https://example.org/loop.jsonld"}'
      doc = jsonld_doc("@context" => "https://example.org/loop.jsonld")
      expect do
        described_class.canonical_rdf(
          doc, contexts: { "https://example.org/loop.jsonld" => cyclic }
        )
      end.to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:jsonld_context_depth)
        expect(error.limit).to eq(described_class::MAX_CONTEXT_DEPTH)
        expect(error.actual).to eq(described_class::MAX_CONTEXT_DEPTH + 1)
      end
      expect do
        described_class.canonical_rdf(
          doc, max_context_depth: 2,
               contexts: { "https://example.org/loop.jsonld" => cyclic }
        )
      end.to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:jsonld_context_depth)
        expect(error.limit).to eq(2)
        expect(error.actual).to eq(3)
      end
    end

    it "exports the default limits" do
      expect(described_class::MAX_DEPTH).to eq(128)
      expect(described_class::MAX_NODES).to eq(1_000_000)
      expect(described_class::MAX_QUADS).to eq(1_000_000)
      expect(described_class::MAX_CONTEXT_DEPTH).to eq(16)
    end
  end

  describe "malformed and invalid input" do
    def expect_jsonld_error(input)
      expect { described_class.canonical_rdf(input) }
        .to raise_error(Canon::JsonLdError)
    end

    it "raises Canon::JsonLdError for malformed JSON and duplicate keys" do
      expect_jsonld_error("{not json")
      expect_jsonld_error('{"a": 1, "a": 2}')
    end

    it "refuses invalid value objects, keywords and type mappings" do
      expect_jsonld_error(jsonld_doc(
                            "@context" => { "ex" => "http://example.org/" },
                            "ex:bad" => { "@value" => "x", "@id" => "http://example.org/i" },
                          ))
      expect_jsonld_error(jsonld_doc(
                            "@context" => { "ex" => "http://example.org/" },
                            "ex:bad" => { "@value" => "x", "@language" => "en",
                                          "@type" => "http://example.org/t" },
                          ))
      expect_jsonld_error(jsonld_doc(
                            "@context" => { "ex" => "http://example.org/" },
                            "ex:bad" => { "@value" => "x", "@type" => "http://example.org/a b" },
                          ))
      expect_jsonld_error(jsonld_doc(
                            "@context" => { "ex" => "http://example.org/" },
                            "@id" => 5,
                          ))
      expect_jsonld_error(jsonld_doc(
                            "@context" => { "ex" => { "@id" => "http://example.org/p" },
                                            "@type" => {} },
                          ))
      expect_jsonld_error(jsonld_doc(
                            "@context" => { "@version" => 1.1,
                                            "@vocab" => "http://example.org/" },
                            "@included" => "string",
                          ))
    end

    it "refuses protected term redefinition" do
      doc = jsonld_doc(
        "@context" => [
          { "@version" => 1.1, "@protected" => true,
            "protected" => "http://example.org/p" },
          { "protected" => "http://example.org/other" },
        ],
        "protected" => "x",
      )
      expect { described_class.canonical_rdf(doc) }
        .to raise_error(Canon::JsonLdError, /protected term redefinition/)
    end
  end

  describe "CBOR-LD 1.0 hooks" do
    it "delegates to the shipped Canon::Cborld codec" do
      expect(described_class.cbor_ld_available?).to be(true)
      expect(described_class::SPEC_STATUS).to include("CBOR-LD 1.0")
      expect(described_class::SPEC_STATUS).to include("Working Draft")
      expect(described_class::SPEC_STATUS)
        .to eq(Canon::Cborld::SPEC_STATUS)

      doc = { "@context" => { "ex" => "http://example.org/" },
              "@id" => "http://example.org/a", "ex:name" => "Alice" }
      bytes = described_class.cbor_ld_encode(doc)
      expect(bytes).to eq(Canon::Cborld.encode(doc))
      expect(described_class.cbor_ld_decode(bytes))
        .to eq(jsonld_doc(doc))
      expect { described_class.cbor_ld_decode("\x00") }
        .to raise_error(Canon::CborLdError) do |error|
        expect(error.code).to eq("ERR_NON_CBOR_LD_TAG")
      end
      expect { described_class.cbor_ld_encode("123") }
        .to raise_error(Canon::CborLdInvalidDocumentError)
    end
  end
end
