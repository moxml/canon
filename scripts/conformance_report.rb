# frozen_string_literal: true

require "yaml"

# Renders the published conformance matrix (docs/_references/
# conformance-matrix.adoc) from the report the corpus gates write when
# CANON_CONFORMANCE_REPORT is set (moxml/canon#409).
#
# The rendered page carries the reference run's date, Ruby and engine
# versions, one row per suite and lane (cases, passed, ledgered findings
# by family, the gate's own example counts), and the one-line posture of
# every ledgered divergence family.
class ConformanceReport
  # The gate specs `rake conformance:report` runs with the report variable
  # set: the corpus/vector gates that record case counts plus the vendored
  # vector suites whose gates are example-counted.
  GATE_SPECS = %w[
    spec/canon/corpora/xml_conformance_spec.rb
    spec/canon/corpora/json_test_suite_spec.rb
    spec/canon/corpora/json_csc_spec.rb
    spec/canon/corpora/yaml_test_suite_spec.rb
    spec/canon/json/jcs_spec.rb
    spec/canon/json/jcs_vectors_spec.rb
    spec/canon/xml/c14n_w3c_examples_spec.rb
    spec/canon/cbor_spec.rb
    spec/canon/cborld_spec.rb
    spec/canon/rdfc_spec.rb
    spec/canon/toml_spec.rb
    spec/canon/jsonld_spec.rb
    spec/canon/agent_payload_spec.rb
    spec/canon/multidoc_spec.rb
  ].freeze

  OUTPUT = "docs/_references/conformance-matrix.adoc"

  # Suite name => the gate spec file its example counts come from.
  SUITE_SPECS = {
    "XML Conformance (libxml2 instance corpus)" => "xml_conformance_spec.rb",
    "JSONTestSuite" => "json_test_suite_spec.rb",
    "json-csc (RFC 8785 JCS reference vectors)" => "json_csc_spec.rb",
    "yaml-test-suite" => "yaml_test_suite_spec.rb",
    "JCS conformance vectors (RFC 8785 / OSTERA TS 1000)" => "jcs_vectors_spec.rb",
    "CBOR deterministic encoding (RFC 8949)" => "cbor_spec.rb",
    "CBOR-LD 1.0 specification encoded examples" => "cborld_spec.rb",
    "W3C RDFC-1.0 test suite (rdf-canon)" => "rdfc_spec.rb",
    "toml-test corpus" => "toml_spec.rb",
    "W3C JSON-LD 1.1 toRdf suite subset" => "jsonld_spec.rb",
    "W3C JSON-LD 1.2 draft toRdf delta subset" => "jsonld_spec.rb",
    "agent-payload canonicalization vectors" => "agent_payload_spec.rb",
    "multi-document streams (canon-rs identity vectors)" => "multidoc_spec.rb",
  }.freeze

  # Suites whose gate is example-counted rather than case-counted (no
  # corpus ledger): spec file => suite name.
  EXAMPLE_SUITES = {
    "jcs_spec.rb" => "RFC 8785 (JCS) vectors",
    "c14n_w3c_examples_spec.rb" => "W3C C14N 1.1 examples",
  }.freeze

  # One-line posture per ledgered divergence family:
  # [suite, family] => posture.
  POSTURES = {
    ["XML Conformance (libxml2 instance corpus)", "inequivalent"] =>
      "engine-dependent: DTD ATTLIST default attributes (`xml:space`, " \
      "`id` ID) are not materialized by the moxml/leptris lane (DTD " \
      "attribute defaults are opt-in there) while libxml2 applies them — " \
      "ledgered for the two C14N 1.1 xml:base cases on the moxml lane only " \
      "(equivalent on the raw-nokogiri lane)",
    ["XML Conformance (libxml2 instance corpus)", "non_idempotent"] =>
      "spec-strict: a canonical form that is not a fixed point is a canon " \
      "defect — this family has no entries",
    ["yaml-test-suite", "inequivalent"] =>
      "engine-dependent: yaml-test-suite's ambiguous constructs " \
      "(flow collections, anchors, directive forms) where the resolved " \
      "engine's canonical form normalizes beyond the source comparison — " \
      "ledgered by case id, hard gate for anything new",
    ["yaml-test-suite", "non_idempotent"] =>
      "spec-strict: a canonical form that is not a fixed point is a canon " \
      "defect — ledgered by case id at the current engine, hard gate for " \
      "anything new",
    ["yaml-test-suite", "validator_rejected"] =>
      "engine-dependent validator coverage: Psych rejects suite-valid " \
      "directive variants that yeptris accepts — informational family, " \
      "not a product gate",
    ["JSONTestSuite", "strict duplicate-key rejection"] =>
      "spec-strict: canon's strict JSON surface rejects duplicate object " \
      "keys by contract where RFC 8259 allows them syntactically " \
      "(JSONTestSuite tags them y_) — an owned strict-surface design " \
      "decision, not a parse bug",
    ["toml-test corpus", "engine_unavailable"] =>
      "optional engine: TOML 1.1 parsing runs on the teptris gem, which is " \
      "not a gemspec dependency (owner decision); a bundle without teptris " \
      "cannot exercise the TOML source lane — install the teptris gem to " \
      "run the corpus gate",
    ["W3C JSON-LD 1.2 draft toRdf delta subset", "container_null"] =>
      "draft delta: W3C PR #770 (`@container: null`) — canon's context " \
      "validator still rejects null as a container mapping instead of " \
      "treating it as no container mapping; ledgered until the JSON-LD 1.2 " \
      "draft surface lands",
    ["W3C JSON-LD 1.2 draft toRdf delta subset", "graph_container_array"] =>
      "draft delta: W3C PR #585 (`@graph` container with plain-literal " \
      "arrays) — canon aggregates the values into blank-node graph objects " \
      "where the draft expects them dropped (empty N-Quads); ledgered until " \
      "the JSON-LD 1.2 draft surface lands",
  }.freeze

  def initialize(report_path)
    @report = YAML.safe_load_file(report_path) || {}
  end

  def self.render(report_path)
    new(report_path).render
  end

  def render
    lines = []
    lines << "= Conformance matrix"
    lines << ":toc:"
    lines << ":toclevels: 3"
    lines << ""
    lines << "This document is the published conformance matrix of every"
    lines << "vendored suite canon gates on: the case counts, the pass"
    lines << "counts, the ledgered divergences by family, and each family's"
    lines << "posture in one line. It is generated by `rake conformance:report`"
    lines << "— the gates run with `CANON_CONFORMANCE_REPORT` set and their"
    lines << "counts are rendered here. The committed page is the reference"
    lines << "run; the docs workflow regenerates it on `main`."
    lines << ""
    lines.concat(reference_run)
    lines.concat(matrix)
    lines.concat(postures)
    lines.concat(provenance)
    "#{lines.join("\n").rstrip}\n"
  end

  private

  def records
    @report["records"] || []
  end

  def examples
    @report["examples"] || {}
  end

  def reference_run
    engines = (@report["engines"] || {}).map do |name, version|
      "#{name} #{version}"
    end.join(", ")
    xml_lane = [@report["xml_backend"], @report["xml_adapter"]].compact
      .reject(&:empty?).join(" / ")
    [
      "== Reference run",
      "",
      "[cols=\"1,3\"]",
      "|===",
      "| Generated | #{@report['generated_at']}",
      "| Ruby | #{@report['ruby']} on #{@report['platform']}",
      "| XML lane | #{xml_lane}",
      "| YAML lane | #{@report['yaml_backend']}",
      "| Engines | #{engines}",
      "|===",
      "",
    ]
  end

  def matrix
    records.each do |record|
      file = SUITE_SPECS[record["suite"]]
      record["_examples"] = examples[file] if file
    end
    rows = records.map { |record| record_row(record) }
    EXAMPLE_SUITES.each do |file, suite|
      bucket = examples[file]
      next if bucket.nil?

      total, text = example_result(bucket)
      pending = bucket["pending"].to_i
      notes = pending.positive? ? "example-counted gate; #{pending} pending" : "example-counted gate"
      rows << [
        suite, "—", total.to_s, bucket["passed"].to_s, "—", text, notes
      ]
    end
    [
      "== The matrix",
      "",
      "One row per suite and lane: the corpus cases run, the cases",
      "meeting their gate contract, the ledgered divergences by family,",
      "the gate's own RSpec example count, and row qualifiers. Gate",
      "examples counts passed/failed examples; pending examples (a lane",
      "whose optional engine is not installed in this run) are noted",
      "separately.",
      "",
      "[cols=\"3,2,1,1,2,2,3\"]",
      "|===",
      "| Suite | Lane | Cases | Passed | Ledgered findings | Gate examples | Notes",
      "",
      *rows.map { |row| "| #{row.join(' | ')}" },
      "|===",
      "",
    ]
  end

  def record_row(record)
    ledger = record["ledger"] || {}
    ledger_text = if ledger.empty?
                    "—"
                  else
                    ledger.map { |family, count| "#{family}: #{count}" }
                      .join("; ")
                  end
    [
      record["suite"],
      record["lane"],
      record["total"].to_s,
      record["passed"].to_s,
      ledger_text,
      example_count(record),
      record["notes"] || "—",
    ]
  end

  def example_count(record)
    bucket = record["_examples"]
    return "—" if bucket.nil?

    example_result(bucket).last
  end

  # [examples run (passed + failed), "passed/total (pending pending)"]
  # — pending examples are skipped lanes (an optional engine or native
  # extension absent in this run), not gate failures.
  def example_result(bucket)
    passed = bucket["passed"].to_i
    failed = bucket["failed"].to_i
    pending = bucket["pending"].to_i
    total = passed + failed
    text = "#{passed}/#{total}"
    text = "#{text} (#{pending} pending)" if pending.positive?
    [total, text]
  end

  def postures
    families = []
    records.each do |record|
      (record["ledger"] || {}).each_key do |family|
        families << [record["suite"], family]
      end
    end
    families.uniq!
    return [] if families.empty?

    lines = [
      "== Ledgered divergences and posture",
      "",
      "Every divergence the gates ledger, with canon's posture in one line.",
      "A ledger entry is a disposition, not a pass: the gate fails on any",
      "finding beyond the ledger and on any stale entry.",
      "",
      "[cols=\"3,2,4\"]",
      "|===",
      "| Suite | Family | Posture",
      "",
    ]
    families.each do |suite, family|
      posture = POSTURES.fetch([suite, family],
                               "ledgered finding — see the suite's " \
                               "canon-findings.yml for the disposition")
      lines << "| #{suite} | #{family} | #{posture}"
    end
    lines.push("|===", "")
    lines
  end

  def provenance
    [
      "== Provenance",
      "",
      "* Corpora: `spec/fixtures/corpora/` — the libxml2 XML instance",
      "  corpus (MIT), JSONTestSuite (MIT), yaml-test-suite (MIT), the",
      "  RFC 8785 (JCS) reference vectors from json-canonicalization",
      "  (Apache-2.0), the W3C C14N 1.1 examples (`spec/fixtures/c14n/`),",
      "  the RFC 8785 / OSTERA TS 1000 dual vectors",
      "  (`spec/fixtures/jcs_vectors/`), the W3C RDFC-1.0 test suite",
      "  (`spec/fixtures/rdfc10/`), the toml-test corpus",
      "  (`spec/fixtures/toml/toml-test/`), the W3C JSON-LD 1.1 toRdf",
      "  suite subset (`spec/fixtures/jsonld/`) and the JSON-LD 1.2 draft",
      "  toRdf delta subset (`spec/fixtures/jsonld/draft12/`), the CBOR-LD 1.0",
      "  specification encoded-example vectors and published registry",
      "  snapshot (`spec/fixtures/cborld/`), the shared agent-payload",
      "  vectors (`spec/fixtures/agent_payload/`), and the RFC 8949",
      "  Appendix A CBOR vectors and canon-rs multi-document identity",
      "  vectors carried in the gate specs. Licence files are vendored",
      "  alongside the corpora.",
      "* Gates: `spec/canon/corpora/*_spec.rb`, `spec/canon/json/jcs_spec.rb`,",
      "  `spec/canon/json/jcs_vectors_spec.rb`,",
      "  `spec/canon/xml/c14n_w3c_examples_spec.rb`, `spec/canon/cbor_spec.rb`,",
      "  `spec/canon/cborld_spec.rb`, `spec/canon/rdfc_spec.rb`,",
      "  `spec/canon/toml_spec.rb`,",
      "  `spec/canon/jsonld_spec.rb`, `spec/canon/agent_payload_spec.rb`,",
      "  `spec/canon/multidoc_spec.rb` — each records its row through",
      "  `spec/support/conformance_registry.rb`.",
      "* Regenerate: `rake conformance:report`.",
      "",
    ]
  end
end
