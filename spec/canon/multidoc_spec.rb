# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "stringio"

# Multi-document stream canonicalization (moxml/canon#447, the Ruby
# half of moxml/canon-rs#42): YAML multi-document streams and JSON
# Lines / NDJSON. The pinned hex digests are the canon-rs
# tests/multidoc.rs vectors — the cross-runtime identity rows.
#
# The identity vectors are case-counted for the published conformance
# matrix (moxml/canon#409): `MultidocIdentityGate` drives the same
# pinned forms and digests the assertions below check.
module MultidocIdentityGate
  VECTORS = [
    { id: "yaml-many-documents", kind: :yaml,
      input: "a: 1\n---\nb: 2\n---\nc: 3\n",
      canonical: "---\na: 1\n---\nb: 2\n---\nc: 3\n",
      digest: "be89d6fb674c436c99709f4506c84f2700b184723021c60038ff1425381ff350" },
    { id: "yaml-two-document-digests", kind: :yaml,
      input: "a: 1\n---\nb: 2\n",
      canonical: "---\na: 1\n---\nb: 2\n",
      first_document_digest: "5a8370e6ce53158c1b87c4faa088fa4c16227221b38002dd0207123bf58748c6" },
    { id: "yaml-keys-sorted-per-document", kind: :yaml,
      input: "b: 2\na: 1\n---\nd: 4\nc: 3\n",
      canonical: "---\na: 1\nb: 2\n---\nc: 3\nd: 4\n" },
    { id: "yaml-empty-documents", kind: :yaml,
      input: "---\n---\n", canonical: "--- \n--- \n" },
    { id: "yaml-trailing-separator", kind: :yaml,
      input: "a: 1\n---\n", canonical: "---\na: 1\n--- \n" },
    { id: "yaml-document-end-marker", kind: :yaml,
      input: "a: 1\n...\n", canonical: "---\na: 1\n" },
    { id: "yaml-crlf", kind: :yaml,
      input: "a: 1\r\n---\r\nb: 2\r\n", canonical: "---\na: 1\n---\nb: 2\n" },
    { id: "jsonl-many-records", kind: :jsonl,
      input: "{\"b\":1,\"a\":2}\n[3, 2]\n\"x\"\n",
      canonical: "{\"a\":2,\"b\":1}\n[3,2]\n\"x\"\n",
      digest: "2100a5fed506dc7ed1a88b51b5c45f67041668e004ba0434f8c384f6227430af" },
    { id: "jsonl-trailing-newline", kind: :jsonl,
      input: "{\"a\":1}\n{\"a\":2}",
      canonical: "{\"a\":1}\n{\"a\":2}\n",
      digest: "35a4bed300476fba01ebdfc26d809fe0945ce1d3a67f242fa1ec327e727b8279" },
    { id: "jsonl-numeric-records", kind: :jsonl,
      input: "1\n2\n3",
      digest: "ad53e8806d17c82d38902738d1d47d96bddaade27513466322efa0f793149dd0" },
    { id: "jsonl-crlf", kind: :jsonl,
      input: "{\"a\":1}\r\n{\"a\":2}\r\n",
      canonical: "{\"a\":1}\n{\"a\":2}\n" },
    { id: "jsonl-sorted-set", kind: :jsonl, sorted: true,
      input: "3\n1\n2\n", canonical: "1\n2\n3\n",
      digest: "ad53e8806d17c82d38902738d1d47d96bddaade27513466322efa0f793149dd0" },
  ].freeze

  module_function

  def outcome_yaml(vector)
    form = Canon::Multidoc::Yaml.canonical_form(vector[:input])
    return :failed if vector[:canonical] && form != vector[:canonical]
    return :failed unless Canon::Multidoc::Yaml.canonical_form(form) == form

    if vector[:digest] &&
        Canon::Multidoc::Yaml.canonical_digest(vector[:input]) != vector[:digest]
      return :failed
    end

    if vector[:first_document_digest]
      digests = Canon::Multidoc::Yaml.digests(vector[:input])
      return :failed unless digests.first == vector[:first_document_digest]
    end
    :passed
  rescue StandardError
    :failed
  end

  def outcome_jsonl(vector)
    sorted = vector[:sorted] == true
    form = Canon::Multidoc::Jsonl.canonical_form(vector[:input], sorted: sorted)
    return :failed if vector[:canonical] && form != vector[:canonical]
    return :failed unless Canon::Multidoc::Jsonl.canonical_form(form, sorted: sorted) == form

    if vector[:digest]
      digest = Canon::Multidoc::Jsonl.canonical_digest(vector[:input], sorted: sorted)
      return :failed unless digest == vector[:digest]
    end
    :passed
  rescue StandardError
    :failed
  end

  def outcome(vector)
    case vector[:kind]
    when :yaml then outcome_yaml(vector)
    when :jsonl then outcome_jsonl(vector)
    else :failed
    end
  end

  def record_conformance
    outcomes = VECTORS.map { |vector| outcome(vector) }
    ConformanceRegistry.record(
      suite: "multi-document streams (canon-rs identity vectors)",
      lane: "multidoc: Canon::Multidoc",
      total: outcomes.length,
      passed: outcomes.count(:passed),
      notes: "YAML multi-document and JSON Lines canonical form, digest and " \
             "per-document digest vectors pinned against canon-rs " \
             "tests/multidoc.rs",
    )
  end
end

RSpec.describe "multi-document streams" do
  def sha256(text, algorithm: "sha256")
    OpenSSL::Digest.new(algorithm).hexdigest(text)
  end

  let(:empty_sha256) { sha256("") }

  it "records the multi-document conformance matrix row" do
    expect(MultidocIdentityGate::VECTORS.length).to eq(12)
    MultidocIdentityGate.record_conformance if ConformanceRegistry.enabled?
  end

  describe "Canon::Multidoc hazard limits" do
    it "pins the constants" do
      expect(Canon::Multidoc::DEFAULT_ALGORITHM).to eq("sha256")
      expect(Canon::Multidoc::MAX_DOCUMENTS).to eq(1_000_000)
      expect(Canon::Multidoc::MAX_RECORDS).to eq(1_000_000)
      expect(Canon::Multidoc::MAX_RECORD_BYTES).to eq(64 * 1024 * 1024)
    end
  end

  describe "YAML multi-document streams" do
    let(:yaml) { Canon::Multidoc::Yaml }

    it "canonicalizes a document-less stream to the empty stream" do
      ["", "   \n\n", "# a comment\n# another\n", "  # indented\n"].each do |input|
        expect(yaml.canonical_form(input)).to eq(""), "input #{input.inspect}"
        expect(yaml.canonical_digest(input)).to eq(empty_sha256), "input #{input.inspect}"
        expect(yaml.digests(input)).to eq([]), "input #{input.inspect}"
        expect(yaml.equivalent?(input, "")).to be(true), "input #{input.inspect}"
      end
    end

    it "matches the single-document canonical form and digest for one document" do
      ["a: 1\n", "---\na: 1\n", "b: 2\na: 1\n", "- one\n- two\n", "hello\n",
       "--- 'quoted'\n", "---\n", "null\n"].each do |input|
        single_form = Canon.format_yaml(input)
        single_digest = Canon.digest_yaml(input)
        expect(yaml.canonical_form(input)).to eq(single_form), "input #{input.inspect}"
        expect(yaml.canonical_digest(input)).to eq(single_digest), "input #{input.inspect}"
        expect(yaml.digests(input)).to eq([single_digest]), "input #{input.inspect}"
        expect(yaml.equivalent?(input, single_form)).to be(true), "input #{input.inspect}"
      end
    end

    it "canonicalizes many documents with the canon-rs identity digest" do
      input = "a: 1\n---\nb: 2\n---\nc: 3\n"
      expect(yaml.canonical_form(input)).to eq("---\na: 1\n---\nb: 2\n---\nc: 3\n")
      expect(yaml.canonical_digest(input))
        .to eq("be89d6fb674c436c99709f4506c84f2700b184723021c60038ff1425381ff350")
      expect(yaml.digests(input)).to eq(
        ["a: 1\n", "b: 2\n", "c: 3\n"].map { |doc| Canon.digest_yaml(doc) },
      )
    end

    it "hashes the concatenated canonical stream bytes" do
      input = "a: 1\n---\nb: 2\n"
      expect(yaml.canonical_form(input)).to eq("---\na: 1\n---\nb: 2\n")
      expect(yaml.canonical_digest(input))
        .to eq(sha256("---\na: 1\n---\nb: 2\n"))
      expect(yaml.digests(input)).to eq(
        [
          "5a8370e6ce53158c1b87c4faa088fa4c16227221b38002dd0207123bf58748c6",
          Canon.digest_yaml("b: 2\n"),
        ],
      )
    end

    it "sorts keys per document and makes the first document start implicit" do
      input = "b: 2\na: 1\n---\nd: 4\nc: 3\n"
      expect(yaml.canonical_form(input))
        .to eq("---\na: 1\nb: 2\n---\nc: 3\nd: 4\n")
    end

    it "canonicalizes quoting and formatting per document" do
      quoted = "---\nkey: \"hello world\"\nother: 'single'\n"
      plain = "other: single\nkey: hello world\n"
      expect(yaml.canonical_form(quoted)).to eq(yaml.canonical_form(plain))
      expect(yaml.equivalent?(quoted, plain)).to be(true)

      input = "a: \"1\"\n---\nb: 'true'\n"
      expected = Canon.format_yaml("a: \"1\"\n") + Canon.format_yaml("b: 'true'\n")
      expect(yaml.canonical_form(input)).to eq(expected)
    end

    it "canonicalizes empty documents as null documents" do
      expect(yaml.canonical_form("---\n")).to eq("--- \n")
      expect(yaml.digests("---\n").length).to eq(1)
      expect(yaml.canonical_form("---\n---\n")).to eq("--- \n--- \n")
      expect(yaml.digests("---\n---\n").length).to eq(2)
      expect(yaml.canonical_form("---\na: 1\n"))
        .to eq(yaml.canonical_form("a: 1\n"))
    end

    it "opens a null document for a trailing separator" do
      expect(yaml.canonical_form("a: 1\n---\n")).to eq("---\na: 1\n--- \n")
      expect(yaml.canonical_form("a: 1\n--- \n")).to eq("---\na: 1\n--- \n")
      expect(yaml.canonical_form("a: 1\n---\n---\nb: 2\n"))
        .to eq("---\na: 1\n--- \n---\nb: 2\n")
    end

    it "treats document-end markers as input syntax only" do
      expect(yaml.canonical_form("a: 1\n...\n")).to eq("---\na: 1\n")
      expect(yaml.canonical_form("a: 1\n...\n---\nb: 2\n"))
        .to eq("---\na: 1\n---\nb: 2\n")
      expect(yaml.equivalent?("a: 1\n...\n", "a: 1\n")).to be(true)
    end

    it "normalizes CRLF and lone CR line endings" do
      expect(yaml.canonical_form("a: 1\r\n---\r\nb: 2\r\n"))
        .to eq("---\na: 1\n---\nb: 2\n")
      expect(yaml.equivalent?("a: 1\r\n---\r\nb: 2\r\n", "a: 1\n---\nb: 2\n"))
        .to be(true)
      expect(yaml.canonical_form("a: |\r\n  x\r\n  y\r\n---\r\nb: 2\r\n"))
        .to eq(yaml.canonical_form("a: |\n  x\n  y\n---\nb: 2\n"))
      expect(yaml.canonical_form("a: 1\r---\rb: 2\r"))
        .to eq("---\na: 1\n---\nb: 2\n")
    end

    it "compares streams with document-count-aware equivalence" do
      expect(yaml.equivalent?("a: 1\n---\nb: 2\n", "b: 2\n---\na: 1\n")).to be(false)
      expect(yaml.equivalent?("a: 1\n", "a: 1\n---\n")).to be(false)
      expect(yaml.equivalent?("---\n", "---\n---\n")).to be(false)
      expect(yaml.equivalent?("b: 2\na: 1\n---\nd: 4\nc: 3\n",
                              "a: 1\nb: 2\n---\nc: 3\nd: 4\n")).to be(true)
      expect(yaml.equivalent?("", "# comment\n")).to be(true)
      expect(yaml.equivalent?("", "---\n")).to be(false)
    end

    it "is idempotent" do
      ["", "a: 1\n", "a: 1\n---\nb: 2\n", "---\n---\n", "a: 1\n---\n",
       "- one\n- two\n---\nhello\n---\nkey: \"x: y\"\n",
       "a: |\n  ---\n  b\n---\nc: 1\n"].each do |input|
        once = yaml.canonical_form(input)
        expect(yaml.canonical_form(once)).to eq(once), "input #{input.inspect}"
        expect(yaml.digests(once)).to eq(yaml.digests(input)), "input #{input.inspect}"
      end
    end

    it "raises ValidationError for malformed documents" do
      expect { yaml.canonical_form("a: [1, 2\n") }
        .to raise_error(Canon::ValidationError) { |error|
          expect(error.format).to eq(:yaml)
          # The engine's own position for the truncated first document
          # (yeptris reports the parser's next line, Psych the flow
          # sequence's line); the engine-free second-document position
          # below is exact on both.
          expect(error.line).to be_a(Integer)
        }
      # A malformed later document fails the whole stream.
      expect { yaml.canonical_form("a: 1\n---\nb: [\n") }
        .to raise_error(Canon::ValidationError) { |error|
          expect(error.format).to eq(:yaml)
          expect(error.line).to eq(4)
          expect(error.message).not_to include("at line 0")
        }
      expect { yaml.digests("a: 1\n---\nb: [\n") }
        .to raise_error(Canon::ValidationError)
      expect { yaml.equivalent?("a: 1\n", "a: [\n") }
        .to raise_error(Canon::ValidationError)
    end

    it "refuses invalid UTF-8 and non-String input" do
      invalid = +"a: 1\n\xff\n"
      invalid.force_encoding(Encoding::UTF_8)
      expect { yaml.canonical_form(invalid) }
        .to raise_error(Canon::ValidationError, /UTF-8/)
      expect { yaml.canonical_form("a: 1\n\xff\n".b) }
        .to raise_error(Canon::ValidationError, /UTF-8/)
      expect(yaml.canonical_form("a: 1\n".b)).to eq("---\na: 1\n")
      expect { yaml.canonical_form({ "a" => 1 }) }
        .to raise_error(Canon::Error, /String/)
    end

    it "enforces the document-count limit" do
      stream = "a: 1\n---\nb: 2\n---\nc: 3\n"
      expect(yaml.canonical_form(stream, max_documents: 3))
        .to eq("---\na: 1\n---\nb: 2\n---\nc: 3\n")
      expect { yaml.canonical_form(stream, max_documents: 2) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:multidoc_documents)
          expect(error.actual).to eq(3)
          expect(error.limit).to eq(2)
        }
      expect { yaml.digests(stream, max_documents: 2) }
        .to raise_error(Canon::SizeLimitExceededError)
      expect { yaml.equivalent?(stream, stream, max_documents: 2) }
        .to raise_error(Canon::SizeLimitExceededError)
    end

    it "accepts the digest algorithm keyword" do
      input = "a: 1\n---\nb: 2\n"
      canonical = yaml.canonical_form(input)
      expect(yaml.canonical_digest(input, algorithm: "sha512"))
        .to eq(sha256(canonical, algorithm: "sha512"))
      expect(yaml.digests(input, algorithm: "sha512"))
        .to eq(["a: 1\n", "b: 2\n"].map { |doc| sha256(Canon.format_yaml(doc), algorithm: "sha512") })
    end

    it "exposes the top-level Canon.* wrappers" do
      stream = "a: 1\n---\nb: 2\n"
      expect(Canon.yaml_multidoc_canonical_form(stream))
        .to eq(yaml.canonical_form(stream))
      expect(Canon.yaml_multidoc_canonical_form(stream, max_documents: 2))
        .to eq(yaml.canonical_form(stream))
      expect(Canon.yaml_multidoc_canonical_digest(stream))
        .to eq(yaml.canonical_digest(stream))
      expect(Canon.yaml_multidoc_canonical_digest(stream, algorithm: "sha512"))
        .to eq(yaml.canonical_digest(stream, algorithm: "sha512"))
      expect(Canon.yaml_multidoc_digests(stream))
        .to eq(yaml.digests(stream))
      expect(Canon.yaml_multidoc_equivalent?(stream, "---\na: 1\n---\nb: 2\n"))
        .to be(true)
      expect(Canon.yaml_multidoc_equivalent?(stream, "b: 2\n---\na: 1\n"))
        .to be(false)
      expect { Canon.yaml_multidoc_canonical_form(stream, max_documents: 1) }
        .to raise_error(Canon::SizeLimitExceededError)
    end
  end

  describe "JSON Lines (NDJSON)" do
    let(:jsonl) { Canon::Multidoc::Jsonl }

    it "canonicalizes zero records" do
      expect(jsonl.canonical_form("")).to eq("")
      expect(jsonl.canonical_digest("")).to eq(empty_sha256)
      expect(jsonl.canonical_digest("", sorted: true)).to eq(empty_sha256)
      expect(jsonl.digests("")).to eq([])
      expect(jsonl.equivalent?("", "")).to be(true)
      expect(jsonl.equivalent?("", "", sorted: true)).to be(true)
    end

    it "matches the single-document JCS digest for one record" do
      ['{"b":1,"a":2}', '[1, 2, {"z": null, "y": true}]', '"hello"',
       "123", "null", '  { "a" : 1 }  '].each do |line|
        form = Canon::Json::JCS.canonicalize(line)
        digest = sha256(form)
        [line, "#{line}\n"].each do |input|
          expect(jsonl.canonical_digest(input)).to eq(digest)
          expect(jsonl.canonical_form(input)).to eq("#{form}\n")
          expect(jsonl.equivalent?(input, line)).to be(true)
        end
        expect(jsonl.digests(line)).to eq([digest])
        expect(jsonl.canonical_digest(line, sorted: true)).to eq(digest)
      end
    end

    it "canonicalizes many records with the canon-rs identity digest" do
      input = "{\"b\":1,\"a\":2}\n[3, 2]\n\"x\"\n"
      expect(jsonl.canonical_form(input)).to eq("{\"a\":2,\"b\":1}\n[3,2]\n\"x\"\n")
      expect(jsonl.canonical_digest(input))
        .to eq("2100a5fed506dc7ed1a88b51b5c45f67041668e004ba0434f8c384f6227430af")
    end

    it "hashes records joined by a newline without the final terminator" do
      compact = "{\"a\":1}\n{\"a\":2}"
      terminated = "{\"a\":1}\n{\"a\":2}\n"
      expect(jsonl.canonical_digest(compact))
        .to eq(jsonl.canonical_digest(terminated))
      expect(jsonl.canonical_form(compact))
        .to eq(jsonl.canonical_form(terminated))
      expect(jsonl.canonical_digest(compact))
        .to eq("35a4bed300476fba01ebdfc26d809fe0945ce1d3a67f242fa1ec327e727b8279")
      expect(jsonl.canonical_digest("1\n2\n3"))
        .to eq("ad53e8806d17c82d38902738d1d47d96bddaade27513466322efa0f793149dd0")
      expect(jsonl.canonical_digest(compact))
        .to eq(sha256("{\"a\":1}\n{\"a\":2}"))
    end

    it "returns per-record digests in canonical order" do
      input = "{\"b\":1,\"a\":2}\n[3,2]\n"
      expect(jsonl.digests(input)).to eq(
        [
          sha256(Canon::Json::JCS.canonicalize('{"b":1,"a":2}')),
          sha256(Canon::Json::JCS.canonicalize("[3,2]")),
        ],
      )
      expect(jsonl.digests("2\n1\n", sorted: true)).to eq(
        [sha256("1"), sha256("2")],
      )
    end

    it "normalizes CRLF line endings" do
      crlf = "{\"a\":1}\r\n{\"a\":2}\r\n"
      lf = "{\"a\":1}\n{\"a\":2}\n"
      expect(jsonl.canonical_form(crlf)).to eq("{\"a\":1}\n{\"a\":2}\n")
      expect(jsonl.canonical_digest(crlf)).to eq(jsonl.canonical_digest(lf))
      expect(jsonl.equivalent?(crlf, lf)).to be(true)
      # A final record without a newline may still carry the CRLF CR.
      expect(jsonl.canonical_form("{\"a\":1}\r\n{\"a\":2}\r"))
        .to eq("{\"a\":1}\n{\"a\":2}\n")
      expect(jsonl.canonical_digest("{\"a\":1}\r\n{\"a\":2}\r"))
        .to eq(jsonl.canonical_digest(lf))
      expect(jsonl.digest_io(StringIO.new(crlf), chunk: 1))
        .to eq(jsonl.canonical_digest(lf))
    end

    it "supports the sorted-set dataset mode (a sorted multiset)" do
      order_a = "3\n1\n2\n"
      order_b = "2\n3\n1\n"
      expect(jsonl.equivalent?(order_a, order_b)).to be(false)
      expect(jsonl.canonical_digest(order_a)).not_to eq(jsonl.canonical_digest(order_b))
      expect(jsonl.canonical_form(order_a, sorted: true)).to eq("1\n2\n3\n")
      expect(jsonl.canonical_form(order_b, sorted: true)).to eq("1\n2\n3\n")
      expect(jsonl.canonical_digest(order_a, sorted: true))
        .to eq("ad53e8806d17c82d38902738d1d47d96bddaade27513466322efa0f793149dd0")
      expect(jsonl.canonical_digest(order_a, sorted: true))
        .to eq(jsonl.canonical_digest(order_b, sorted: true))
      expect(jsonl.equivalent?(order_a, order_b, sorted: true)).to be(true)
      # Duplicate records are preserved.
      expect(jsonl.canonical_form("2\n1\n2\n", sorted: true)).to eq("1\n2\n2\n")
      expect(jsonl.equivalent?("1\n2\n", "2\n2\n", sorted: true)).to be(false)
      # Sorted order is bytewise: "10" before "2"; '"' (0x22) before "1".
      expect(jsonl.canonical_form("2\n10\n", sorted: true)).to eq("10\n2\n")
      expect(jsonl.canonical_form("1\n\"b\"\n", sorted: true)).to eq("\"b\"\n1\n")
    end

    it "reports malformed records with their 1-based line numbers" do
      {
        "{\"a\":1}\n\n{\"a\":2}\n" => 2,
        "\n1\n" => 1,
        "1\n   \n2\n" => 2,
        "{\"a\":1}\nnope\n" => 2,
        "{\"a\":1,\"a\":2}\n" => 1,
        "1\n9007199254740993\n" => 2,
        "1\n\n" => 2,
      }.each do |input, line|
        expect { jsonl.canonical_form(input) }
          .to raise_error(Canon::JsonlParseError) { |error|
            expect(error.line).to eq(line)
            expect(error.message).to include("line #{line}")
          }
      end
      expect { jsonl.canonical_form("{\"a\":1,\"a\":2}\n") }
        .to raise_error(Canon::JsonlParseError) { |error|
          expect(error.reason).to include("duplicate key")
        }
      # A trailing lone newline after a valid record is fine.
      expect { jsonl.canonical_form("1\n") }.not_to raise_error
    end

    it "refuses invalid UTF-8 with the line number" do
      invalid = +"1\n\xff\n"
      invalid.force_encoding(Encoding::UTF_8)
      expect { jsonl.canonical_form(invalid) }
        .to raise_error(Canon::JsonlParseError) { |error|
          expect(error.line).to eq(2)
          expect(error.reason).to include("invalid UTF-8")
        }
      expect { jsonl.canonical_form("1\n\xff\n".b) }
        .to raise_error(Canon::JsonlParseError) { |error|
          expect(error.line).to eq(2)
        }
    end

    it "is idempotent and the canonical stream reparses to its digest" do
      modes = [false, true]
      ["", "{\"b\":1,\"a\":2}\n", "3\n1\n2\n", "{\"a\":1}\r\n{\"a\":2}\r\n",
       "[1,2]\n\"x\"\nnull\n"].each do |input|
        modes.each do |sorted|
          once = jsonl.canonical_form(input, sorted: sorted)
          expect(jsonl.canonical_form(once, sorted: sorted)).to eq(once)
          expect(jsonl.canonical_digest(once, sorted: sorted))
            .to eq(jsonl.canonical_digest(input, sorted: sorted))
        end
      end
      input = "{\"b\":1,\"a\":2}\n[3,2]\n\"x\"\n"
      canonical = jsonl.canonical_form(input)
      expect(jsonl.canonical_digest(canonical))
        .to eq(jsonl.canonical_digest(input))
    end

    it "compares canonical record vectors for equivalence" do
      expect(jsonl.equivalent?("{\"a\":1}\n{\"b\":2}\n",
                               "{\"b\":2}\n{\"a\":1}\n")).to be(false)
      expect(jsonl.equivalent?("{\"a\":1}\n{\"b\":2}\n",
                               "{\"b\":2}\n{\"a\":1}\n", sorted: true)).to be(true)
      expect(jsonl.equivalent?("{\"b\":2,\"a\":1}\n",
                               "{ \"a\" : 1, \"b\" : 2 }\n")).to be(true)
      expect(jsonl.equivalent?("{\"a\":1}\n{\"b\":2}\n",
                               "{\"b\":2}\n{\"c\":3}\n")).to be(false)
      expect(jsonl.equivalent?("1\n2\n", "1\n2\n3\n")).to be(false)
      expect(jsonl.equivalent?("", "1\n")).to be(false)
      expect(jsonl.equivalent?("1\n", "1\n1\n")).to be(false)
      expect { jsonl.equivalent?("1\n", "nope\n") }
        .to raise_error(Canon::JsonlParseError)
    end

    it "enforces the record-count limit" do
      expect(jsonl.canonical_form("1\n2\n", max_records: 2)).to eq("1\n2\n")
      expect { jsonl.canonical_form("1\n2\n", max_records: 1) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:jsonl_lines)
          expect(error.actual).to eq(2)
          expect(error.limit).to eq(1)
        }
      expect { jsonl.canonical_digest("1\n2\n", max_records: 1) }
        .to raise_error(Canon::SizeLimitExceededError)
      expect { jsonl.digests("1\n2\n", max_records: 1) }
        .to raise_error(Canon::SizeLimitExceededError)
      expect { jsonl.equivalent?("1\n2\n", "1\n2\n", max_records: 1) }
        .to raise_error(Canon::SizeLimitExceededError)

      oversized = "1\n" * (Canon::Multidoc::MAX_RECORDS + 1)
      expect { jsonl.canonical_form(oversized) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:jsonl_lines)
          expect(error.limit).to eq(Canon::Multidoc::MAX_RECORDS)
          expect(error.actual).to eq(Canon::Multidoc::MAX_RECORDS + 1)
        }
    end

    it "accepts the digest algorithm keyword" do
      input = "1\n2\n"
      expect(jsonl.canonical_digest(input, algorithm: "sha512"))
        .to eq(sha256("1\n2", algorithm: "sha512"))
      expect(jsonl.digests(input, algorithm: "sha512"))
        .to eq([sha256("1", algorithm: "sha512"), sha256("2", algorithm: "sha512")])
      expect(jsonl.digest_io(StringIO.new(input), algorithm: "sha512"))
        .to eq(jsonl.canonical_digest(input, algorithm: "sha512"))
    end

    it "exposes the top-level Canon.* wrappers" do
      input = "{\"b\":1,\"a\":2}\n[3, 2]\n"
      expect(Canon.jsonl_canonical_form(input)).to eq(jsonl.canonical_form(input))
      expect(Canon.jsonl_canonical_form(input, sorted: true))
        .to eq(jsonl.canonical_form(input, sorted: true))
      expect(Canon.jsonl_canonical_digest(input))
        .to eq(jsonl.canonical_digest(input))
      expect(Canon.jsonl_canonical_digest(input, sorted: true))
        .to eq(jsonl.canonical_digest(input, sorted: true))
      expect(Canon.jsonl_digests(input)).to eq(jsonl.digests(input))
      expect(Canon.jsonl_equivalent?("1\n2\n", "2\n1\n")).to be(false)
      expect(Canon.jsonl_equivalent?("1\n2\n", "2\n1\n", sorted: true)).to be(true)
      out = +""
      expect(Canon.jsonl_canonicalize_io(StringIO.new(input), out)).to eq(out)
      expect(out).to eq(jsonl.canonical_form(input))
      expect(Canon.jsonl_digest_io(StringIO.new(input)))
        .to eq(jsonl.canonical_digest(input))
    end
  end

  describe "JSON Lines streaming lanes" do
    let(:jsonl) { Canon::Multidoc::Jsonl }

    it "matches the in-memory lane across chunk sizes and both modes" do
      inputs = [
        "", "{\"b\":1,\"a\":2}\n", "{\"b\":1,\"a\":2}",
        "{\"a\":1}\r\n{\"a\":2}\r\n", "2\n1\n3\n", "1\n2\n3",
        "{ \"x\" : [1, 2] }\n\"text\"\nnull\ntrue\n"
      ]
      modes = [false, true]
      chunks = [1, 2, 3, 7, 64, 4096]
      inputs.each do |input|
        modes.each do |sorted|
          expected_form = jsonl.canonical_form(input, sorted: sorted)
          expected_digest = jsonl.canonical_digest(input, sorted: sorted)
          chunks.each do |chunk|
            out = +""
            expect(jsonl.canonicalize_io(StringIO.new(input), out,
                                         sorted: sorted, chunk: chunk))
              .to eq(out)
            expect(out).to eq(expected_form)
            expect(jsonl.digest_io(StringIO.new(input), sorted: sorted, chunk: chunk))
              .to eq(expected_digest)
          end
        end
      end
    end

    it "writes to any << target and returns it" do
      io = StringIO.new
      returned = jsonl.canonicalize_io(StringIO.new("{\"b\":1,\"a\":2}\n"), io)
      expect(returned).to be(io)
      expect(io.string).to eq("{\"a\":2,\"b\":1}\n")
    end

    it "reports streaming errors with line numbers and limits" do
      expect { jsonl.canonicalize_io(StringIO.new("1\n\n"), +"") }
        .to raise_error(Canon::JsonlParseError) { |error|
          expect(error.line).to eq(2)
        }
      expect { jsonl.digest_io(StringIO.new("1\nnope\n")) }
        .to raise_error(Canon::JsonlParseError) { |error|
          expect(error.line).to eq(2)
        }
      expect { jsonl.digest_io(StringIO.new("1\n\xff\n".b), chunk: 1) }
        .to raise_error(Canon::JsonlParseError) { |error|
          expect(error.line).to eq(2)
        }
      expect { jsonl.digest_io(StringIO.new("1\n2\n"), max_records: 1) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:jsonl_lines)
          expect(error.actual).to eq(2)
        }
      expect { jsonl.digest_io(StringIO.new("123456789\n"), max_record_bytes: 5) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:jsonl_record_bytes)
          expect(error.limit).to eq(5)
        }
      expect do
        jsonl.digest_io(StringIO.new("123456789\n"), chunk: 2, max_record_bytes: 5)
      end.to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:jsonl_record_bytes)
      }
    end
  end
end
