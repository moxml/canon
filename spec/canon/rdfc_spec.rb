# frozen_string_literal: true

require "spec_helper"
require "openssl"

# RDF Dataset Canonicalization 1.0 (RDFC-1.0) tests.
#
# Vector provenance:
#
# * W3C RDF Dataset Canonicalization test suite vendored at
#   `spec/fixtures/rdfc10/` (upstream `w3c/rdf-canon` commit
#   `5ffaaa13c0e19a2a2f9e60d0ecd9efaf3edab633`, see `PROVENANCE.md`
#   there): 63 SHA-256 eval tests (`-in.nq` -> `-rdfc10.nq`,
#   byte-for-byte), the `test074` poison-clique negative test (must be
#   refused), and 20 issued-identifiers-map tests (`-rdfc10map.json`).
#   `test075` is skipped: the manifest marks it `SHA384` and RDFC-1.0
#   specifies SHA-256.
# * Spec Examples 2 and 3 (Section 4.4.2: unique and shared hashes,
#   including the issued identifiers map), the Section 9.2 double
#   circle, Appendix A canonical N-Quads serialization vectors, the
#   strict parser's refusal matrix, the dataset/diff API and the hazard
#   limits.
#
# The vendored W3C suite is case-counted for the published conformance
# matrix (moxml/canon#409): `RdfcSuiteGate` drives the same fixtures the
# assertions below run over.
module RdfcSuiteGate
  ROOT = File.join(__dir__, "../fixtures/rdfc10").freeze
  # test075 is marked SHA384 in the suite manifest; RDFC-1.0 specifies
  # SHA-256, so it is outside the contract.
  SKIPPED = %w[test075].freeze
  POISON = "test074"

  module_function

  def eval_tests
    Dir[File.join(ROOT, "*-in.nq")]
      .map { |path| File.basename(path, "-in.nq") }.sort - SKIPPED
  end

  def map_tests
    Dir[File.join(ROOT, "*-rdfc10map.json")]
      .map { |path| File.basename(path, "-rdfc10map.json") }.sort - SKIPPED
  end

  def outcome_eval(test)
    input = File.read(File.join(ROOT, "#{test}-in.nq"))
    if test == POISON
      begin
        Canon::Rdfc.canonicalize(input)
        :failed
      rescue Canon::RdfcError
        :passed
      end
    else
      expected = File.read(File.join(ROOT, "#{test}-rdfc10.nq"))
      Canon::Rdfc.canonicalize(input) == expected ? :passed : :failed
    end
  rescue StandardError
    :failed
  end

  def outcome_map(test)
    input = File.read(File.join(ROOT, "#{test}-in.nq"))
    expected = Canon::JsonParsing.parse(
      File.read(File.join(ROOT, "#{test}-rdfc10map.json")),
    )
    result = Canon::Rdfc.canonicalize_with_identifiers(input)
    result.issued_identifiers == expected ? :passed : :failed
  rescue StandardError
    :failed
  end

  def record_conformance
    outcomes = eval_tests.map { |test| outcome_eval(test) } +
      map_tests.map { |test| outcome_map(test) }
    positive = eval_tests.count { |test| test != POISON }
    ConformanceRegistry.record(
      suite: "W3C RDFC-1.0 test suite (rdf-canon)",
      lane: "rdf: Canon::Rdfc",
      total: outcomes.length,
      passed: outcomes.count(:passed),
      notes: "test075 skipped (SHA384 in the suite manifest; RDFC-1.0 " \
             "specifies SHA-256); #{positive} SHA-256 eval vectors, " \
             "1 poison-graph negative and #{map_tests.length} " \
             "issued-identifier maps",
    )
  end
end

RSpec.describe Canon::Rdfc do
  def fixture_dir
    File.join(__dir__, "../fixtures/rdfc10")
  end

  def read_fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  def fixture_inputs
    Dir[File.join(fixture_dir, "*-in.nq")].map do |path|
      File.basename(path, "-in.nq")
    end.sort
  end

  def blank_node_labels(quad)
    [quad.subject, quad.object, quad.graph].filter_map do |term|
      term.label if term.is_a?(described_class::BlankNode)
    end
  end

  def relabel_term(term, mapping, prefix)
    return term unless term.is_a?(described_class::BlankNode)

    label = term.label
    mapping[label] ||= "#{prefix}#{mapping.length}"
    described_class::BlankNode.new(mapping[label])
  end

  # Rewrites every blank node label to `<prefix><n>` (first-appearance
  # order) and reverses the quad order, producing an isomorphic dataset
  # under a different serialization.
  def relabel_dataset(input, prefix)
    dataset = described_class::NQuads.parse(input)
    mapping = {}
    quads = dataset.quads.map do |quad|
      described_class::Quad.new(
        relabel_term(quad.subject, mapping, prefix),
        quad.predicate,
        relabel_term(quad.object, mapping, prefix),
        quad.graph ? relabel_term(quad.graph, mapping, prefix) : nil,
      )
    end
    quads.reverse.map do |quad|
      described_class::NQuads.serialize_quad(quad)
    end.join
  end

  def sha256_hex(string)
    OpenSSL::Digest::SHA256.hexdigest(string)
  end

  # Checks canonicalize, idempotence, equivalence and digest agreement
  # for a hand-derived vector and returns the canonical form.
  def assert_canonical(input, expected)
    canonical = described_class.canonicalize(input)
    expect(canonical).to eq(expected)
    expect(described_class.canonicalize(expected)).to eq(expected)
    expect(described_class.equivalent?(input, expected)).to be(true)
    expect(described_class.equivalent?(expected, input)).to be(true)
    expect(described_class.canonical_digest(input)).to eq(sha256_hex(expected))
    expect(described_class.canonical_digest(expected))
      .to eq(described_class.canonical_digest(input))
    canonical
  end

  def assert_canonical_properties(test, input, expected)
    canonical = described_class.canonicalize(input)
    expect(canonical).to eq(expected), "#{test}: canonical N-Quads mismatch"
    expect(described_class.canonicalize(expected)).to eq(expected)
    expect(described_class.equivalent?(input, expected)).to be(true)
    diff = described_class.diff(input, expected)
    expect(diff.equivalent?).to be(true), test
    expect(diff.differences).to be_empty, test
    digest = described_class.canonical_digest(input)
    expect(digest).to eq(sha256_hex(expected)), "#{test}: digest"
    expect(described_class.canonical_digest(expected)).to eq(digest), test
    expect(digest).to match(/\A[0-9a-f]{64}\z/), test
    relabeled = relabel_dataset(input, "alt")
    expect(described_class.canonicalize(relabeled)).to eq(expected),
                                                       "#{test}: relabeling"
    expect(described_class.equivalent?(input, relabeled)).to be(true), test
    expect(described_class.diff(input, relabeled).differences).to be_empty, test
    lines = canonical.lines
    expect(lines).to eq(lines.sort), "#{test}: not sorted"
    expect(canonical.empty? || canonical.end_with?(" .\n")).to be(true), test
  end

  def parse_error_message(input)
    described_class.canonicalize(input)
    raise "expected a parse error for #{input.inspect}"
  rescue Canon::NQuadsParseError => e
    e.message
  end

  def malformed_cases
    [
      ["<urn:s> <urn:p> <urn:o>", "expected '.' terminator"],
      ["<urn:s> <urn:p> <urn:o> . extra", "unexpected content"],
      ["<urn:s> <urn:p> <urn:o> .\n_:a <urn:p> <urn:o> . _:b <urn:p> <urn:o> .\n",
       "unexpected content"],
      ["\"lit\" <urn:p> <urn:o> .", "literal is not allowed as subject"],
      ["<urn:s> _:p <urn:o> .", "IRI predicate"],
      ["<urn:s> <urn:p> <urn:o> \"x\" .", "graph label"],
      ["<urn:s> <urn:p> \"unterminated .", "unterminated string literal"],
      ["<urn:s> <urn:p> \"bad\\q\" .", "invalid escape"],
      ["<urn:s> <urn:p> \"\\uD800\" .", "not a Unicode scalar value"],
      ["<urn:s> <urn:p> \"\\U00110000\" .", "not a Unicode scalar value"],
      ["<urn:s> <urn:p> \"\\u12\" .", "invalid hex digit"],
      ["<urn:s> <urn:p> <relative> .", "invalid IRI"],
      ["<urn:s> <urn:p> <> .", "invalid IRI"],
      ["<urn:s> <urn:p> <http://a b> .", "invalid character"],
      ["<urn:s> <urn:p> <urn:o", "unterminated IRI"],
      ["_: <urn:p> <urn:o> .", "blank node label"],
      ["<urn:s> <urn:p> \"x\"@ .", "invalid language tag"],
      ["<urn:s> <urn:p> \"x\"@en- .", "empty subtag"],
      ["<urn:s> <urn:p> \"x\"@en^^<urn:dt> .", "unexpected character"],
      ["<urn:s> <urn:p> \"x\"^^ .", "expected an IRI"],
      ["<urn:s> <urn:p> \"x\"^^<urn:dt", "unterminated IRI"],
      ["<urn:s>", "expected predicate"],
      ["<urn:s> # comment", "expected predicate"],
      ["<urn:s> <urn:p> <urn:o> <urn:g>", "expected '.' terminator"],
      ["_:a.. <urn:p> <urn:o> .", "unexpected character"],
    ]
  end

  # -- W3C RDFC-1.0 test suite --------------------------------------------

  describe "the W3C RDFC-1.0 test suite" do
    it "canonicalizes every SHA-256 eval vector byte-for-byte" do
      inputs = fixture_inputs
      expect(inputs.length).to eq(65)
      compared = 0
      inputs.each do |test|
        next if test == "test075"

        input = read_fixture("#{test}-in.nq")
        if test == "test074"
          # NegativeEvalTest: "poison - Clique Graph" must exhaust the
          # Hash N-Degree Quads work budget.
          expect { described_class.canonicalize(input) }
            .to raise_error(Canon::RdfcError,
                            /Hash N-Degree Quads iterations/)
          next
        end
        expected = read_fixture("#{test}-rdfc10.nq")
        assert_canonical_properties(test, input, expected)
        compared += 1
      end
      expect(compared).to eq(63)
    end

    it "reproduces the issued identifiers maps for every map vector" do
      maps = Dir[File.join(fixture_dir, "*-rdfc10map.json")].map do |path|
        File.basename(path, "-rdfc10map.json")
      end.sort
      expect(maps.length).to eq(21)
      compared = 0
      maps.each do |test|
        next if test == "test075"

        input = read_fixture("#{test}-in.nq")
        expected = Canon::JsonParsing.parse(
          read_fixture("#{test}-rdfc10map.json"),
        )
        result = described_class.canonicalize_with_identifiers(input)
        expect(result.issued_identifiers).to eq(expected), "#{test}: map"
        dataset = described_class::NQuads.parse(input)
        input_labels = dataset.quads.flat_map { |q| blank_node_labels(q) }
          .uniq.sort
        expect(result.issued_identifiers.keys.sort).to eq(input_labels),
                                                       "#{test}: map keys"
        expect(result.issued_identifiers.values.all? do |label|
          label.start_with?("c14n")
        end).to be(true), "#{test}: map values"
        expect(result.canonical_nquads)
          .to eq(read_fixture("#{test}-rdfc10.nq")), test
        compared += 1
      end
      expect(compared).to eq(20)
    end

    it "records the W3C RDFC-1.0 conformance matrix row" do
      expect(RdfcSuiteGate.eval_tests.length + RdfcSuiteGate.map_tests.length)
        .to eq(84)
      RdfcSuiteGate.record_conformance if ConformanceRegistry.enabled?
    end
  end

  # -- W3C spec informative examples --------------------------------------

  describe "the RDFC-1.0 Recommendation examples" do
    it "labels unique first-degree hashes (Example 2)" do
      input = <<~NQUADS
        <http://example.com/#p> <http://example.com/#q> _:e0 .
        <http://example.com/#p> <http://example.com/#r> _:e1 .
        _:e0 <http://example.com/#s> <http://example.com/#u> .
        _:e1 <http://example.com/#t> <http://example.com/#u> .
      NQUADS
      expected = <<~NQUADS
        <http://example.com/#p> <http://example.com/#q> _:c14n0 .
        <http://example.com/#p> <http://example.com/#r> _:c14n1 .
        _:c14n0 <http://example.com/#s> <http://example.com/#u> .
        _:c14n1 <http://example.com/#t> <http://example.com/#u> .
      NQUADS
      assert_canonical(input, expected)
      result = described_class.canonicalize_with_identifiers(input)
      expect(result.issued_identifiers).to eq(
        "e0" => "c14n0", "e1" => "c14n1",
      )
    end

    it "refines shared hashes with N-degree hashes (Example 3)" do
      input = <<~NQUADS
        <http://example.com/#p> <http://example.com/#q> _:e0 .
        <http://example.com/#p> <http://example.com/#q> _:e1 .
        _:e0 <http://example.com/#p> _:e2 .
        _:e1 <http://example.com/#p> _:e3 .
        _:e2 <http://example.com/#r> _:e3 .
      NQUADS
      expected = <<~NQUADS
        <http://example.com/#p> <http://example.com/#q> _:c14n2 .
        <http://example.com/#p> <http://example.com/#q> _:c14n3 .
        _:c14n0 <http://example.com/#r> _:c14n1 .
        _:c14n2 <http://example.com/#p> _:c14n1 .
        _:c14n3 <http://example.com/#p> _:c14n0 .
      NQUADS
      assert_canonical(input, expected)
      result = described_class.canonicalize_with_identifiers(input)
      expect(result.issued_identifiers).to eq(
        "e0" => "c14n3", "e1" => "c14n2", "e2" => "c14n0", "e3" => "c14n1",
      )
    end

    it "canonicalizes the symmetric double circle (Section 9.2)" do
      input = <<~NQUADS
        _:e0 <http://example.org/vocab#next> _:e1 .
        _:e0 <http://example.org/vocab#prev> _:e1 .
        _:e1 <http://example.org/vocab#next> _:e0 .
        _:e1 <http://example.org/vocab#prev> _:e0 .
      NQUADS
      expected = <<~NQUADS
        _:c14n0 <http://example.org/vocab#next> _:c14n1 .
        _:c14n0 <http://example.org/vocab#prev> _:c14n1 .
        _:c14n1 <http://example.org/vocab#next> _:c14n0 .
        _:c14n1 <http://example.org/vocab#prev> _:c14n0 .
      NQUADS
      canonical = assert_canonical(input, expected)
      result = described_class.canonicalize_with_identifiers(input)
      expect(result.canonical_nquads).to eq(canonical)
      expect(result.issued_identifiers.values.sort).to eq(%w[c14n0 c14n1])
    end
  end

  # -- Canonical N-Quads serialization (Appendix A) -----------------------

  describe "canonical N-Quads serialization" do
    it "escapes literals and omits the xsd:string datatype" do
      input = [
        "<urn:s> <urn:p> \"plain\" .",
        "<urn:s> <urn:p> \"plain2\"^^<http://www.w3.org/2001/XMLSchema#string> .",
        "<urn:s> <urn:p> \"tagged\"@en .",
        "<urn:s> <urn:p> \"\\u0000\\u0007\\b\\t\\n\\u000B\\f\\r\\u000E\\u001F\\u007f\" .",
      ].map { |line| "#{line}\n" }.join
      expected = [
        "<urn:s> <urn:p> \"\\u0000\\u0007\\b\\t\\n\\u000B\\f\\r\\u000E\\u001F\\u007F\" .",
        "<urn:s> <urn:p> \"plain\" .",
        "<urn:s> <urn:p> \"plain2\" .",
        "<urn:s> <urn:p> \"tagged\"@en .",
      ].map { |line| "#{line}\n" }.join
      assert_canonical(input, expected)
    end

    it "keeps Unicode native and escapes the XML 1.1 non-characters" do
      input = "<urn:s> <urn:p> \"\\U0001F303\" .\n" \
              "<urn:s> <urn:p> \"\\uFFFE\\uFFFF\" .\n" \
              "<urn:s> <urn:p> \"\\u00e9\" .\n"
      expected = "<urn:s> <urn:p> \"\\uFFFE\\uFFFF\" .\n" \
                 "<urn:s> <urn:p> \"\u00e9\" .\n" \
                 "<urn:s> <urn:p> \"\u{1F303}\" .\n"
      assert_canonical(input, expected)
    end

    it "preserves literal lexical forms (RDF term equality is lexical)" do
      input = "<urn:s> <urn:p> \"1\"^^<urn:int> .\n" \
              "<urn:s> <urn:p> \"01\"^^<urn:int> .\n"
      expected = "<urn:s> <urn:p> \"01\"^^<urn:int> .\n" \
                 "<urn:s> <urn:p> \"1\"^^<urn:int> .\n"
      assert_canonical(input, expected)
    end

    it "keeps an explicit rdf:langString datatype without a language tag" do
      input =
        "<urn:s> <urn:p> \"x\"^^<http://www.w3.org/1999/02/22-rdf-syntax-ns#langString> .\n"
      assert_canonical(input, input)
    end

    it "escapes IRI characters outside the IRIREF production" do
      input = "<urn:ex:a\\u0020b> <urn:p> <urn:ex:\\u0065> .\n" \
              "<urn:ex:\\u003c> <urn:p> <urn:ex:\u00e9> .\n"
      expected = "<urn:ex:\\u003C> <urn:p> <urn:ex:\u00e9> .\n" \
                 "<urn:ex:a\\u0020b> <urn:p> <urn:ex:e> .\n"
      assert_canonical(input, expected)
    end

    it "sorts statements and normalizes whitespace" do
      input = "<urn:b>\t<urn:p>\t<urn:o> .\n" \
              "<urn:a> <urn:p> <urn:o> <urn:g> .\n" \
              "<urn:a> <urn:p> <urn:o>.\n"
      expected = "<urn:a> <urn:p> <urn:o> .\n" \
                 "<urn:a> <urn:p> <urn:o> <urn:g> .\n" \
                 "<urn:b> <urn:p> <urn:o> .\n"
      assert_canonical(input, expected)
    end

    it "handles comments, blank lines and CRLF line endings" do
      input = "# leading comment\r\n" \
              "<urn:s> <urn:p> <urn:o> . # trailing\r\n\r\n# end"
      assert_canonical(input, "<urn:s> <urn:p> <urn:o> .\n")
    end

    it "accepts whitespace before language tags and datatypes" do
      input = "<urn:s> <urn:p> \"x\" @en .\n" \
              "<urn:s> <urn:p> \"y\" ^^ <urn:dt> .\n"
      expected = "<urn:s> <urn:p> \"x\"@en .\n" \
                 "<urn:s> <urn:p> \"y\"^^<urn:dt> .\n"
      assert_canonical(input, expected)
    end

    it "labels a single blank node c14n0" do
      assert_canonical("_:x <urn:p> \"v\" .\n", "_:c14n0 <urn:p> \"v\" .\n")
    end

    it "treats a blank node graph label as the same node" do
      assert_canonical("_:g <urn:p> <urn:o> _:g .\n",
                       "_:c14n0 <urn:p> <urn:o> _:c14n0 .\n")
    end

    it "accepts the Turtle blank node label grammar" do
      ["a", "a.b", "0", "A-b_1", "\u00e9"].each do |label|
        input = "_:#{label} <urn:p> <urn:o> .\n"
        expect(described_class.canonicalize(input))
          .to eq("_:c14n0 <urn:p> <urn:o> .\n"), "label #{label.inspect}"
      end
    end

    it "deduplicates identical quads" do
      assert_canonical(
        "<urn:s> <urn:p> <urn:o> .\n<urn:s> <urn:p> <urn:o> .\n",
        "<urn:s> <urn:p> <urn:o> .\n",
      )
      assert_canonical(
        "_:o <urn:p> _:o .\n_:o <urn:p> _:o .\n",
        "_:c14n0 <urn:p> _:c14n0 .\n",
      )
      assert_canonical(
        "<urn:s> <urn:p> \"\\u0061\" .\n<urn:s> <urn:p> \"a\" .\n",
        "<urn:s> <urn:p> \"a\" .\n",
      )
      assert_canonical(
        "<urn:s> <urn:p> \"a\" .\n" \
        "<urn:s> <urn:p> \"a\"^^<http://www.w3.org/2001/XMLSchema#string> .\n",
        "<urn:s> <urn:p> \"a\" .\n",
      )
    end

    it "has an empty canonical form for an empty dataset" do
      expect(described_class.canonicalize("")).to eq("")
      expect(described_class.canonicalize("\n\n# only a comment\n")).to eq("")
      expect(described_class.canonical_digest("")).to eq(
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      )
      expect(described_class.equivalent?("", "# nothing here\n")).to be(true)
      expect(described_class.diff("", "").equivalent?).to be(true)
      expect(described_class.diff("", "").differences).to be_empty
    end
  end

  # -- Blank nodes, equivalence and diff ----------------------------------

  describe "equivalence and diff" do
    let(:original) do
      <<~NQUADS
        <http://example.com/#p> <http://example.com/#q> _:e0 .
        <http://example.com/#p> <http://example.com/#r> _:e1 .
        _:e0 <http://example.com/#s> <http://example.com/#u> .
        _:e1 <http://example.com/#t> <http://example.com/#u> .
      NQUADS
    end

    it "treats isomorphic datasets as equivalent" do
      renamed = <<~NQUADS
        _:zz1 <http://example.com/#s> <http://example.com/#u> .
        _:zz2 <http://example.com/#t> <http://example.com/#u> .
        <http://example.com/#p> <http://example.com/#r> _:zz2 .
        <http://example.com/#p> <http://example.com/#q> _:zz1 .
      NQUADS
      expect(described_class.equivalent?(original, renamed)).to be(true)
      expect(described_class.canonicalize(original))
        .to eq(described_class.canonicalize(renamed))
      diff = described_class.diff(original, renamed)
      expect(diff.equivalent?).to be(true)
      expect(diff.differences).to be_empty
    end

    it "reports differing literals as missing and extra quads" do
      first = "<urn:s> <urn:p> \"a\" .\n"
      second = "<urn:s> <urn:p> \"b\" .\n"
      expect(described_class.equivalent?(first, second)).to be(false)
      diff = described_class.diff(first, second)
      expect(diff.equivalent?).to be(false)
      expect(diff.differences.length).to eq(2)
      missing = diff.differences[0]
      expect(missing.kind).to eq(:missing_quad)
      expect(missing.graph).to eq("")
      expect(missing.statement).to eq("<urn:s> <urn:p> \"a\" .")
      expect(missing.message).to include("first dataset")
      extra = diff.differences[1]
      expect(extra.kind).to eq(:extra_quad)
      expect(extra.graph).to eq("")
      expect(extra.statement).to eq("<urn:s> <urn:p> \"b\" .")
      expect(extra.message).to include("second dataset")
    end

    it "treats a blank node label change inside a triple as equivalent" do
      first = "_:a <urn:p> <urn:o> .\n"
      second = "_:zzz <urn:p> <urn:o> .\n"
      expect(described_class.equivalent?(first, second)).to be(true)
      expect(described_class.canonicalize(first))
        .to eq("_:c14n0 <urn:p> <urn:o> .\n")
      expect(described_class.canonicalize(second))
        .to eq("_:c14n0 <urn:p> <urn:o> .\n")
      third = "_:a <urn:p> <urn:o> .\n_:b <urn:p> <urn:o> .\n"
      expect(described_class.equivalent?(first, third)).to be(false)
    end

    it "groups diff entries by graph and sorts by statement" do
      first = "<urn:s> <urn:p> <urn:o> <urn:g> .\n" \
              "<urn:s> <urn:p> <urn:o2> .\n"
      second = "<urn:s> <urn:p> <urn:o1> .\n" \
               "<urn:s> <urn:p> <urn:o3> <urn:g> .\n"
      diff = described_class.diff(first, second)
      expect(diff.equivalent?).to be(false)
      entries = diff.differences.map do |d|
        [d.graph, d.kind, d.statement]
      end
      expect(entries).to eq([
                              ["", :extra_quad, "<urn:s> <urn:p> <urn:o1> ."],
                              ["", :missing_quad, "<urn:s> <urn:p> <urn:o2> ."],
                              ["<urn:g>", :extra_quad, "<urn:s> <urn:p> <urn:o3> <urn:g> ."],
                              ["<urn:g>", :missing_quad, "<urn:s> <urn:p> <urn:o> <urn:g> ."],
                            ])
    end
  end

  # -- N-Quads parser refusals ---------------------------------------------

  describe "the strict N-Quads parser" do
    it "rejects malformed statements with a positioned parse error" do
      malformed_cases.each do |input, needle|
        message = parse_error_message(input)
        expect(message).to include(needle),
                           "#{input.inspect}: #{message.inspect} lacks #{needle.inspect}"
        expect(message).to start_with("line ")
      end
    end

    it "reports the line number of the failing statement" do
      input = "<urn:s> <urn:p> <urn:o> .\n" \
              "<urn:s> <urn:p> <urn:o> .\n" \
              "broken line\n"
      expect(parse_error_message(input)).to start_with("line 3, column 1:")
    end

    it "accepts raw NUL in a literal and refuses it in an IRI" do
      assert_canonical(
        "<urn:s> <urn:p> \"a\u0000b\" .\n",
        "<urn:s> <urn:p> \"a\\u0000b\" .\n",
      )
      message = parse_error_message("<urn:s> <urn:p> <urn:a\u0000b> .")
      expect(message).to include("invalid character")
    end
  end

  # -- Dataset / NQuads types ----------------------------------------------

  describe "the N-Quads value types" do
    it "parses and serializes a dataset" do
      input = "_:x <urn:p> \"v\"@en .\n" \
              "<urn:s> <urn:p> <urn:o> <urn:g> .\n" \
              "<urn:s> <urn:p> <urn:o> <urn:g> .\n"
      dataset = described_class::NQuads.parse(input)
      expect(dataset.size).to eq(2)
      expect(dataset.empty?).to be(false)
      first = dataset.quads[0]
      expect(first.subject).to eq(described_class::BlankNode.new("x"))
      expect(first.predicate).to eq("urn:p")
      expect(first.object).to eq(
        described_class::Literal.new("v", described_class::RDF_LANGSTRING, "en"),
      )
      expect(first.graph).to be_nil
      expect(dataset.quads[1].graph)
        .to eq(described_class::Iri.new("urn:g"))
      expect(described_class::NQuads.serialize(dataset)).to eq(
        "<urn:s> <urn:p> <urn:o> <urn:g> .\n_:x <urn:p> \"v\"@en .\n",
      )
      expect(described_class::NQuads.serialize_term(
               described_class::Iri.new("urn:ex:a b"),
             )).to eq("<urn:ex:a\\u0020b>")
      expect(described_class::NQuads.parse("").empty?).to be(true)
      expect(described_class::NQuads.serialize(
               described_class::Dataset.new,
             )).to eq("")
    end

    it "gives a plain literal the xsd:string datatype" do
      dataset = described_class::NQuads.parse("<urn:s> <urn:p> \"v\" .\n")
      literal = dataset.quads[0].object
      expect(literal.lexical_form).to eq("v")
      expect(literal.datatype).to eq(described_class::XSD_STRING)
      expect(literal.language).to be_nil
    end
  end

  # -- Hazard limits and the work budget -----------------------------------

  describe "hazard limits" do
    it "pins the hazard limit constants" do
      expect(described_class::MAX_QUADS).to eq(1_000_000)
      expect(described_class::MAX_RECURSION_DEPTH).to eq(512)
    end

    it "enforces the Hash N-Degree Quads work budget" do
      poison = read_fixture("test074-in.nq")
      expect { described_class.canonicalize(poison) }
        .to raise_error(Canon::RdfcError, /Hash N-Degree Quads iterations/)

      shared = read_fixture("test044-in.nq")
      expect(described_class.canonicalize(shared)).to be_a(String)
      expect do
        described_class.canonicalize(shared, max_deep_iterations: 0)
      end.to raise_error(
        Canon::RdfcError,
        /Hash N-Degree Quads iterations exceeded \(0\)/,
      )

      expect do
        described_class.canonicalize(poison, max_deep_iterations: 1_000)
      end.to raise_error(Canon::RdfcError)
    end

    it "rejects a negative or non-integer work budget" do
      expect { described_class.canonicalize("", max_deep_iterations: -1) }
        .to raise_error(ArgumentError)
    end

    it "refuses digest algorithms other than SHA-256" do
      input = "<urn:s> <urn:p> <urn:o> .\n"
      expect(described_class.canonical_digest(input, algorithm: "SHA-256"))
        .to eq(described_class.canonical_digest(input))
      expect do
        described_class.canonical_digest(input, algorithm: "sha384")
      end.to raise_error(Canon::RdfcError, /SHA-256/)
    end
  end

  # -- Top-level Canon wrappers --------------------------------------------

  describe "the top-level Canon rdfc wrappers" do
    let(:input) { "<http://example.com/#p> <http://example.com/#q> _:e0 .\n" }
    let(:other) { "<http://example.com/#p> <http://example.com/#q> _:e9 .\n" }

    it "delegates to Canon::Rdfc" do
      expect(Canon.rdfc_canonicalize(input))
        .to eq(described_class.canonicalize(input))
      expect(Canon.rdfc_canonical_digest(input))
        .to eq(described_class.canonical_digest(input))
      expect(Canon.rdfc_equivalent?(input, other)).to be(true)
      expect(Canon.rdfc_diff(input, other).equivalent?).to be(true)
      expect(Canon.rdfc_diff(input, input).differences).to be_empty
    end

    it "forwards the work budget" do
      shared = read_fixture("test044-in.nq")
      expect do
        Canon.rdfc_canonicalize(shared, max_deep_iterations: 0)
      end.to raise_error(Canon::RdfcError)
    end
  end

  describe "native engine fast path (moxml/canon#482)" do
    before do
      skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?
    end

    def diff_shape(result)
      [
        result.equivalent?,
        result.differences.map do |difference|
          [difference.graph, difference.kind, difference.statement,
           difference.message]
        end,
      ]
    end

    it "matches the pure-Ruby lane across the W3C RDFC-1.0 eval corpus" do
      compared = 0
      poisoned = %w[test074 test075]
      fixture_inputs.each do |test|
        next if poisoned.include?(test)

        input = read_fixture("#{test}-in.nq")
        pure = described_class.canonicalize(input, native: false)
        expect(described_class.canonicalize(input, native: true))
          .to eq(pure), test
        expect(described_class.canonicalize(input)).to eq(pure), test
        expect(described_class.canonical_digest(input, native: true))
          .to eq(sha256_hex(pure)), test
        expect(described_class.canonical_digest(input))
          .to eq(sha256_hex(pure)), test
        expect(described_class.canonicalize_with_identifiers(input)
          .canonical_nquads).to eq(pure), test
        compared += 1
      end
      expect(compared).to eq(63)
    end

    it "keeps the pure-Ruby refusal for the test074 poison dataset" do
      poison = read_fixture("test074-in.nq")
      pure_error = nil
      begin
        described_class.canonicalize(poison, native: false)
      rescue Canon::RdfcError => e
        pure_error = e
      end
      expect(pure_error).not_to be_nil
      expect { described_class.canonicalize(poison) }
        .to raise_error(pure_error.class, pure_error.message)
    end

    it "matches the pure-Ruby lane on equivalence and diff shapes" do
      cases = [
        ["<urn:s> <urn:p> \"a\" .\n", "<urn:s> <urn:p> \"b\" .\n"],
        ["_:a <urn:p> \"a\" .\n_:a <urn:q> \"b\" .\n",
         "_:x <urn:p> \"a\" .\n"],
        ["", "<urn:s> <urn:p> <urn:o> .\n"],
        ["_:a <urn:p> _:b .\n_:b <urn:p> \"x\" .\n",
         "_:y <urn:p> _:z .\n_:z <urn:p> \"x\" .\n"],
      ]
      cases.each do |first, second|
        expect(described_class.equivalent?(first, second, native: true))
          .to eq(described_class.equivalent?(first, second, native: false))
        expect(diff_shape(described_class.diff(first, second, native: true)))
          .to eq(diff_shape(described_class.diff(first, second, native: false)))
        expect(diff_shape(described_class.diff(first, second)))
          .to eq(diff_shape(described_class.diff(first, second, native: false)))
      end
    end

    it "keeps the pure-Ruby refusals for malformed N-Quads and bad inputs" do
      ["<urn:s> <urn:p> <urn:o>", "<urn:s> <urn:p> \"x\"@ .",
       "_:a.. <urn:p> <urn:o> ."].each do |input|
        pure_error = nil
        begin
          described_class.canonicalize(input, native: false)
        rescue Canon::NQuadsParseError => e
          pure_error = e
        end
        expect(pure_error).not_to be_nil
        expect { described_class.canonicalize(input) }
          .to raise_error(pure_error.class, pure_error.message)
      end
      expect { described_class.canonicalize(123) }
        .to raise_error(Canon::NQuadsParseError, /must be a String/)
      expect { described_class.canonicalize("\xff".b) }
        .to raise_error(Canon::NQuadsParseError, /not valid UTF-8/)
    end

    it "keeps the pure-Ruby lane for an explicit work budget" do
      shared = read_fixture("test044-in.nq")
      expect do
        described_class.canonicalize(shared, max_deep_iterations: 0,
                                             native: true)
      end.to raise_error(Canon::RdfcError, /Hash N-Degree Quads iterations/)
      expect(described_class.canonicalize(shared, max_deep_iterations: 1_000_000,
                                                  native: true))
        .to eq(described_class.canonicalize(shared, native: false))
    end

    it "refuses non-SHA-256 digests before the native lane" do
      input = "<urn:s> <urn:p> <urn:o> .\n"
      expect do
        described_class.canonical_digest(input, algorithm: "sha384",
                                                native: true)
      end.to raise_error(Canon::RdfcError, /SHA-256/)
    end

    it "validates the native option" do
      expect { described_class.canonicalize("", native: :nope) }
        .to raise_error(Canon::Error, /Unsupported native option/)
    end
  end
end
