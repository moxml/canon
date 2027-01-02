# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "stringio"

# W6.3 review gate for docs/_references/multidoc-streams.adoc: the
# multi-document stream document must match SHIPPED behavior — the law
# tokens read the implementation's own constants and methods, so a
# stream-lane change without a doc update fails.
RSpec.describe "multidoc-streams document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/multidoc-streams.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists and cites the issue and the canon-rs parity contract" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("moxml/canon#447")
    expect(doc).to include("moxml/canon-rs#42")
    expect(doc).to include("canon_rs::multidoc")
    expect(doc).to include("Moxml::YAML.parse_stream")
    expect(doc).to include("Canon::YamlParsing.safe_load_stream")
  end

  it "cites the entry points and the top-level wrappers" do
    %w[Canon::Multidoc
       Canon::Multidoc::Yaml
       Canon::Multidoc::Jsonl
       canonical_form
       canonical_digest
       digests
       equivalent?
       canonicalize_io
       digest_io
       Canon.yaml_multidoc_canonical_form
       Canon.yaml_multidoc_canonical_digest
       Canon.yaml_multidoc_digests
       Canon.yaml_multidoc_equivalent?
       Canon.jsonl_canonical_form
       Canon.jsonl_canonical_digest
       Canon.jsonl_digests
       Canon.jsonl_equivalent?
       Canon.jsonl_canonicalize_io
       Canon.jsonl_digest_io].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
  end

  it "cites the error classes, constants and limit kinds" do
    %w[Canon::ValidationError
       Canon::JsonlParseError
       Canon::SizeLimitExceededError
       Canon::Json::JCS
       Canon::Formatters::YamlFormatter
       Canon::YamlParsing.dump
       MAX_DOCUMENTS
       MAX_RECORDS
       MAX_RECORD_BYTES
       DEFAULT_ALGORITHM
       DEFAULT_CHUNK_SIZE
       :multidoc_documents
       :jsonl_lines
       :jsonl_record_bytes].each do |token|
      expect(doc).to include(token), "token #{token} not documented"
    end
    expect(doc).to include(Canon::Multidoc::DEFAULT_ALGORITHM)
    expect(doc).to include(Canon::Multidoc::MAX_DOCUMENTS.to_s.reverse
      .scan(/\d{1,3}/).join("_").reverse)
    expect(doc).to include(Canon::Multidoc::Jsonl::DEFAULT_CHUNK_SIZE.to_s.reverse
      .scan(/\d{1,3}/).join("_").reverse)
    expect(doc).to include(Canon::Multidoc::MAX_RECORD_BYTES.to_s.reverse
      .scan(/\d{1,3}/).join("_").reverse)
    expect(doc).to include("64 MiB")
  end

  it "exercises the YAML framing laws the doc states" do
    yaml = Canon::Multidoc::Yaml
    expect(yaml.canonical_form("")).to eq("")
    expect(yaml.canonical_form("# comment\n")).to eq("")
    expect(yaml.canonical_form("---\n")).to eq("--- \n")
    expect(yaml.canonical_form("---\n")).to eq(Canon::YamlParsing.dump(nil))
    expect(yaml.canonical_form("a: 1\n---\n")).to eq("---\na: 1\n--- \n")
    expect(yaml.canonical_form("a: 1\n...\n")).to eq("---\na: 1\n")
    expect(yaml.canonical_form("a: 1\r\n---\r\nb: 2\r\n"))
      .to eq("---\na: 1\n---\nb: 2\n")
  end

  it "exercises the YAML digest and equivalence laws the doc states" do
    yaml = Canon::Multidoc::Yaml
    # One document == the single-document canonical form and digest.
    expect(yaml.canonical_form("b: 2\na: 1\n")).to eq(Canon.format_yaml("b: 2\na: 1\n"))
    expect(yaml.canonical_digest("a: 1\n")).to eq(Canon.digest_yaml("a: 1\n"))
    # Stream digest is the hash of the canonical stream bytes; the
    # per-document digests are the hashes of each canonical document.
    stream = "a: 1\n---\nb: 2\n"
    canonical = yaml.canonical_form(stream)
    expect(yaml.canonical_digest(stream))
      .to eq(OpenSSL::Digest::SHA256.hexdigest(canonical))
    expect(yaml.digests(stream)).to eq(
      ["---\na: 1\n", "---\nb: 2\n"].map { |d| OpenSSL::Digest::SHA256.hexdigest(d) },
    )
    # Document-count-aware equivalence.
    expect(yaml.equivalent?(stream, "b: 2\n---\na: 1\n")).to be(false)
    expect(yaml.equivalent?("a: 1\n", "a: 1\n---\n")).to be(false)
    expect(yaml.equivalent?("", "---\n")).to be(false)
    expect(yaml.equivalent?(stream, "---\na: 1\n---\nb: 2\n")).to be(true)
    # Idempotence and malformed input.
    expect(yaml.canonical_form(canonical)).to eq(canonical)
    expect { yaml.canonical_form("a: 1\n---\nb: [\n") }
      .to raise_error(Canon::ValidationError) { |error|
        expect(error.format).to eq(:yaml)
      }
  end

  it "exercises the JSON Lines laws the doc states" do
    jsonl = Canon::Multidoc::Jsonl
    expect(jsonl.canonical_form("")).to eq("")
    expect(jsonl.canonical_digest("")).to eq(OpenSSL::Digest::SHA256.hexdigest(""))
    # One record: the SHA-256 of its JCS form, independent of the
    # trailing newline.
    record = "{\"b\":1,\"a\":2}"
    jcs = Canon::Json::JCS.canonicalize(record)
    expect(jsonl.canonical_form(record)).to eq("#{jcs}\n")
    expect(jsonl.canonical_digest(record))
      .to eq(OpenSSL::Digest::SHA256.hexdigest(jcs))
    expect(jsonl.canonical_digest("#{record}\n"))
      .to eq(jsonl.canonical_digest(record))
    # The digest joins records with \n without the final terminator.
    expect(jsonl.canonical_digest("{\"a\":1}\n{\"a\":2}"))
      .to eq(OpenSSL::Digest::SHA256.hexdigest("{\"a\":1}\n{\"a\":2}"))
    # Sorted-set mode: a sorted multiset, bytewise.
    expect(jsonl.equivalent?("3\n1\n2\n", "2\n3\n1\n")).to be(false)
    expect(jsonl.equivalent?("3\n1\n2\n", "2\n3\n1\n", sorted: true)).to be(true)
    expect(jsonl.canonical_form("2\n1\n2\n", sorted: true)).to eq("1\n2\n2\n")
    expect(jsonl.canonical_form("2\n10\n", sorted: true)).to eq("10\n2\n")
    # Malformed records carry the 1-based line.
    expect { jsonl.canonical_form("{\"a\":1}\n\n{\"a\":2}\n") }
      .to raise_error(Canon::JsonlParseError) { |error|
        expect(error.line).to eq(2)
        expect(error.message).to include("line 2")
      }
    # Streaming lanes agree with the in-memory lane.
    input = "{\"b\":1,\"a\":2}\n[3, 2]\n"
    out = +""
    jsonl.canonicalize_io(StringIO.new(input), out, chunk: 3)
    expect(out).to eq(jsonl.canonical_form(input))
    expect(jsonl.digest_io(StringIO.new(input), chunk: 3))
      .to eq(jsonl.canonical_digest(input))
  end

  it "pins the cross-runtime identity digests the doc tabulates" do
    yaml = Canon::Multidoc::Yaml
    jsonl = Canon::Multidoc::Jsonl
    identities = {
      yaml.canonical_digest("a: 1\n---\nb: 2\n---\nc: 3\n") =>
        "be89d6fb674c436c99709f4506c84f2700b184723021c60038ff1425381ff350",
      yaml.digests("a: 1\n---\nb: 2\n").first =>
        "5a8370e6ce53158c1b87c4faa088fa4c16227221b38002dd0207123bf58748c6",
      jsonl.canonical_digest("{\"b\":1,\"a\":2}\n[3, 2]\n\"x\"\n") =>
        "2100a5fed506dc7ed1a88b51b5c45f67041668e004ba0434f8c384f6227430af",
      jsonl.canonical_digest("{\"a\":1}\n{\"a\":2}") =>
        "35a4bed300476fba01ebdfc26d809fe0945ce1d3a67f242fa1ec327e727b8279",
      jsonl.canonical_digest("1\n2\n3") =>
        "ad53e8806d17c82d38902738d1d47d96bddaade27513466322efa0f793149dd0",
      jsonl.canonical_digest("1\n2\n3", sorted: true) =>
        "ad53e8806d17c82d38902738d1d47d96bddaade27513466322efa0f793149dd0",
    }
    identities.each do |actual, pinned|
      expect(actual).to eq(pinned)
      expect(doc).to include(pinned)
    end
  end
end
