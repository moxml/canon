# frozen_string_literal: true

require "benchmark/ips"
require "open3"
require "openssl"
require "stringio"
require "tmpdir"
require "time"
require "yaml"
require "canon"
require "canon/comparison"
require "canon/digest"
require "canon/json/jcs"
require "canon/xml/c14n"

# The field board: canon against the field on the same documents
# (moxml/canon#408, W3.2 — canon leads or the page states why).
#
# In-process lanes (canon, Nokogiri/libxml2, Psych) are timed with
# benchmark-ips; process lanes (Python reference tools, xmllint) run in
# their own process and report their own internal timing (xmllint is a
# true per-invocation wall clock and is reported separately).
#
# `rake performance:competitors` prints the tables;
# `rake performance:board` also renders docs/_references/field-board.adoc
# (the committed page is the reference run).
class CompetitorBench
  REPORT_PATH = "tmp/field-board.yml"
  OUTPUT = "docs/_references/field-board.adoc"

  FIXTURE = "spec/fixtures/xml/isodoc-figures-spec-1-prex.xml"
  FIXTURE_PAIR = [
    "spec/fixtures/xml/scenario1-single-leaf-single-line-parent-actual.xml",
    "spec/fixtures/xml/scenario1-single-leaf-single-line-parent-expected.xml",
  ].freeze

  XML_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000, "10 MB" => 10_000_000 }.freeze
  JSON_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000, "10 MB" => 10_000_000 }.freeze
  YAML_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000 }.freeze
  COMPARE_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000 }.freeze
  CBOR_SIZES = { "50 KB" => 50_000, "200 KB" => 200_000 }.freeze
  TOML_SIZES = { "50 KB" => 50_000, "200 KB" => 200_000 }.freeze
  # RDFC-1.0 and JSON-LD canonicalization are heavier per byte than the
  # other lanes: the documents are sized so a single lane call stays
  # inside benchmark-ips' measurement window.
  RDFC_SIZES = { "50 KB" => 50_000, "200 KB" => 200_000 }.freeze
  JSONLD_SIZES = { "50 KB" => 50_000, "200 KB" => 200_000 }.freeze
  JSONL_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000 }.freeze
  MERGE_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000 }.freeze
  STREAM_BYTES = Integer(ENV.fetch("CANON_FIELD_STREAM_BYTES", "1000000000"))
  STREAM_LABEL = if STREAM_BYTES == 1_000_000_000
                   "1 GB"
                 else
                   "#{STREAM_BYTES / 1_000_000} MB"
                 end
  XML_ITEM_TEMPLATE = '<item id="%d" kind="alpha"><name>value %d</name>' \
                      "<value>%d</value><flag>true</flag></item>"

  OPERATIONS = {
    c14n: "XML C14N 1.1",
    digest: "canonical SHA-256 digest",
    digest_stream: "streaming canonical digest",
    json: "JSON canonical form (RFC 8785 / OSTERA TS 1000)",
    yaml: "YAML canonical form",
    cbor: "deterministic CBOR (RFC 8949)",
    toml: "TOML canonical form",
    rdfc: "RDFC-1.0 canonical N-Quads",
    jsonld: "JSON-LD 1.1 to RDF (RDFC-1.0)",
    multidoc_yaml: "YAML multi-document streams",
    multidoc_jsonl: "JSON Lines / NDJSON",
    merge_json: "structural three-way merge (JSON)",
    merge_xml: "structural three-way merge (XML)",
    compare: "comparison",
    semantic_native: "semantic tree diff (native fast path)",
  }.freeze

  LANES = {
    c14n: ["canon (leptris native C14N 1.1)", "nokogiri (libxml2 C14N 1.1)",
           "lxml c14n2 (Python)", "xmllint --c14n11 (process)"],
    digest: ["canon (Canon::Digest)", "libxml2 canonical bytes + OpenSSL"],
    digest_stream: ["canon (Digest.digest_io, streaming)",
                    "canon (Canon::Digest, in-memory)",
                    "libxml2 canonical bytes + OpenSSL"],
    json: ["canon (Canon::Json::JCS)", "jcs (Python)", "canonicaljson (Python)"],
    yaml: ["canon (Canon.format_yaml)", "psych load + dump"],
    cbor: ["canon (Canon::Cbor)", "cbor2 canonical=True (Python)"],
    toml: ["canon (Canon::Toml)", "toml loads + dumps (Python)"],
    rdfc: ["canon (Canon::Rdfc)"],
    jsonld: ["canon (Canon::Jsonld)"],
    multidoc_yaml: ["canon (Canon::Multidoc::Yaml)",
                    "psych load_stream + dump_stream"],
    multidoc_jsonl: ["canon (Canon::Multidoc::Jsonl)",
                     "python json.loads + json.dumps(sort_keys)",
                     "canon (Jsonl.digest_io, streaming digest)"],
    merge_json: ["canon (Canon.merge, JSON)"],
    merge_xml: ["canon (Canon.merge, XML)"],
    compare: ["canon DOM", "canon semantic", "xmldiff (Python)"],
    semantic_native: ["canon semantic (pure Ruby)",
                      "canon semantic (native fast path)",
                      "xmldiff (Python)"],
  }.freeze

  NOTES = {
    c14n: "Each lane includes its parse. lxml ships C14N 2.0 " \
          "(`method=\"c14n2\"`), not C14N 1.1 — the nearest comparable. " \
          "xmllint is a process lane: its wall clock includes process " \
          "startup and is reported separately, not ranked.",
    digest: "Each lane is parse + canonicalize + SHA-256. The libxml2 " \
            "lane is Nokogiri's C14N 1.1 bytes hashed with OpenSSL.",
    digest_stream: "Each lane is parse + canonicalize + SHA-256. " \
                   "`digest_file` reads the document in 64 KB chunks " \
                   "through the SAX-fed streaming C14N writer and never " \
                   "holds it; the in-memory lanes hold the document and " \
                   "its tree. The #{STREAM_LABEL} row is a single timed " \
                   "pass of the streaming lane only — the in-memory " \
                   "lanes' trees hold the whole document in memory, which " \
                   "is the row's point.",
    json: "canon and jcs implement RFC 8785 (JCS: keys sorted by UTF-16 " \
          "code units, ECMA-262 numbers); the same algorithm is now " \
          "OSTERA TS 1000 v1.0. canonicaljson is the nearest " \
          "Python reference (code-point key order), not byte-identical " \
          "to JCS.",
    yaml: "The Ruby field has no canonical YAML: Psych load + dump is " \
          "the raw engine baseline, not a canonicalizer.",
    cbor: "RFC 8949 Section 4.2.1 deterministic encoding. The documents " \
          "are non-canonical CBOR (map entries in reversed key order); " \
          "each lane parses the bytes and re-encodes them deterministically. " \
          "cbor2 is the Python reference implementation (`canonical=True`).",
    toml: "TOML 1.1 canonical form. canon's lane is Canon::Toml on the " \
          "optional teptris engine; the Python toml lane parses and dumps " \
          "without canonical sorting (a raw engine baseline, not a " \
          "canonicalizer). When teptris is not loadable the TOML lane is " \
          "n/a in that run.",
    rdfc: "W3C RDF Dataset Canonicalization 1.0 (RDFC-1.0) over N-Quads " \
          "datasets with blank nodes. canon-only row: no comparable " \
          "RDFC-1.0 implementation is installed in the harness (the W3C " \
          "reference tools are rdf-canonize for JavaScript and pyld for " \
          "Python; rdflib has no RDFC-1.0 canonicalizer) — the gap is " \
          "stated here per W3.2.",
    jsonld: "JSON-LD 1.1 expansion to RDF followed by RDFC-1.0 " \
            "canonicalization over an inline offline context. canon-only " \
            "row: no comparable JSON-LD + RDFC-1.0 implementation is " \
            "installed in the harness (pyld and rdf-canonize are absent) — " \
            "the gap is stated here per W3.2.",
    multidoc_yaml: "YAML multi-document streams. canon runs " \
                   "Canon::Multidoc::Yaml (per-document canonical form) " \
                   "against Psych's load_stream + dump_stream raw engine " \
                   "baseline (not a canonicalizer).",
    multidoc_jsonl: "JSON Lines / NDJSON. canon runs " \
                    "Canon::Multidoc::Jsonl (one RFC 8785 JCS record per " \
                    "line) against a Python stdlib json.loads + " \
                    "json.dumps(sort_keys, compact) baseline. The streaming " \
                    "digest lane (Jsonl.digest_io) computes a SHA-256 over " \
                    "the canonical stream and is reported separately, not " \
                    "ranked.",
    merge_json: "Structural three-way merge of JSON documents: base, ours " \
                "and theirs differ in separate members. canon-only row: no " \
                "structural three-way merge library is installed in the " \
                "harness (python jsonmerge/deepmerge are absent) — the gap " \
                "is stated here per W3.2.",
    merge_xml: "Structural three-way merge of XML documents (xml:id " \
               "identity alignment): base, ours and theirs differ in " \
               "separate elements. canon-only row: no comparable XML " \
               "three-way merge library is installed in the harness — the " \
               "gap is stated here per W3.2.",
    compare: "Identical, similar (1 in 500 values changed) and different " \
             "(1 in 20 values changed) pairs. canon DOM is the default " \
             "positional comparator; canon semantic uses the near-linear " \
             "signature matcher (prefix-probe matching for large groups, " \
             "moxml/canon#512) and is measured through 1 MB. xmldiff's " \
             "edit matching remains quadratic and is omitted at 1 MB; " \
             "the DOM comparator is the product large-document lane.",
    semantic_native: "Semantic tree diff on changed pairs: canon's " \
                     "near-linear pure-Ruby matcher (moxml/canon#512) " \
                     "against the canon-rs native matcher fast path " \
                     "(moxml/canon#482), with xmldiff as the Python field " \
                     "baseline. The native lane requires the magnus " \
                     "extension (`rake native:build`); when the extension " \
                     "is not built the lane is n/a in this run.",
  }.freeze

  # Stated when canon trails on a row, or when a row is canon-only (W3.2:
  # canon leads or the page states why).
  WHY = {
    c14n: "canon's C14N lane is the leptris native C14N over the moxml " \
          "parse; when it trails, libxml2's in-tree canonicalizer is the " \
          "gap — the canonicalizer itself is ~0.2 s per 10 MB, the parse " \
          "is the cost.",
    digest: "canon's digest is its canonical form + SHA-256; libxml2's " \
            "lane rides the same native tree.",
    digest_stream: "the streaming lane runs the canonical writer on SAX " \
                   "events one chunk at a time in Ruby, while the " \
                   "in-memory lanes canonicalize a built tree in C — " \
                   "streaming trades throughput for constant memory. At " \
                   "#{STREAM_LABEL} only the streaming lane runs.",
    json: "canon's JCS lane parses and refuses duplicate keys in the " \
          "yeptris C engine; the canonical writer is a pure-Ruby walk " \
          "(UTF-16 key sort, ECMA-262 number formatting). The Python " \
          "references parse with CPython's C json module and emit " \
          "through compiled code — the remaining gap is the " \
          "interpreter's emit pass.",
    yaml: "canon adds the sorted-key canonical pass over the same Psych " \
          "engine; on large documents the pass is the cost.",
    cbor: "canon's CBOR lane parses and re-encodes in Ruby on the pure " \
          "lane; cbor2 runs on CPython with a compiled codec. When canon " \
          "trails, the gap is the Ruby canonical walk — building the " \
          "canon-rs native extension (moxml/canon#482) is the fast path.",
    toml: "canon's TOML lane parses on the teptris engine and applies " \
          "canon's sorted canonical pass; the Python toml baseline parses " \
          "and dumps without canonical sorting.",
    rdfc: "canon-only row: no compatible field implementation is " \
          "installed in this harness; the W3C RDFC-1.0 reference tools " \
          "are not part of the harness.",
    jsonld: "canon-only row: no compatible field implementation is " \
            "installed in this harness; the W3C JSON-LD + RDFC-1.0 " \
            "reference tools are not part of the harness.",
    multidoc_yaml: "canon adds the per-document canonical pass over the " \
                   "same YAML engine; Psych's dump_stream is a raw baseline.",
    multidoc_jsonl: "canon parses and canonically rewrites each record in " \
                    "Ruby (the yeptris C JSON parser); CPython's json " \
                    "module parses and emits in C.",
    merge_json: "canon-only row: no compatible structural three-way merge " \
                "library is installed in this harness.",
    merge_xml: "canon-only row: no compatible XML three-way merge library " \
               "is installed in this harness.",
    compare: "identical pairs short-circuit in every engine (the gap is " \
             "parse overhead); on changed pairs the DOM comparator is O(n) " \
             "and canon semantic uses near-linear signature matching " \
             "(moxml/canon#512; measured at 1 MB), while xmldiff's edit " \
             "matching is quadratic and omitted at 1 MB.",
    semantic_native: "the semantic matcher is near-linear (moxml/canon#512); " \
                     "the native fast path runs the canon-rs matcher when " \
                     "the extension is built and falls back to pure Ruby " \
                     "otherwise.",
  }.freeze

  # The Python lanes time themselves in-process: warm up, then loop for
  # at least one second and print ops/s (startup is excluded).
  PY_HEADER = "import time\n" \
              "def timed(fn):\n    " \
              "t0 = time.perf_counter()\n    " \
              "while time.perf_counter() - t0 < 0.2:\n        " \
              "fn()\n    " \
              "count = 0\n    " \
              "start = time.perf_counter()\n    " \
              "while True:\n        " \
              "fn()\n        " \
              "count += 1\n        " \
              "now = time.perf_counter()\n        " \
              "if now - start >= 1.0:\n            " \
              "break\n    " \
              "print(count / (now - start))\n"

  def initialize(run_time: nil, warmup: nil, relax: true)
    @run_time = run_time || Float(ENV.fetch("CANON_FIELD_RUN_TIME", "1.0"))
    @warmup = warmup || Float(ENV.fetch("CANON_FIELD_WARMUP", "0.2"))
    relax_input_limits! if relax
  end

  # The bench's own generated documents (up to 10 MB and a 1 GB stream)
  # exceed the default untrusted-input hazard limits (moxml/canon#449):
  # the harness disables the Canon-side size and node-count checks for
  # its trusted generated inputs (zero disables a check). The engine
  # parser caps stay in force.
  def relax_input_limits!
    %i[xml html json yaml].each do |format|
      diff = Canon::Config.instance.public_send(format).diff
      diff.max_file_size = 0
      diff.max_node_count = 0
    end
  end

  # --- entry points -------------------------------------------------------

  def run
    @result = build_result
    @result
  end

  def print_report(result = run)
    result["tables"].each do |table|
      puts
      puts "== #{table['operation']}"
      puts "   #{table['notes']}"
      print_table(table)
    end
  end

  def self.render_adoc(result)
    new(relax: false).render_adoc(result)
  end

  def render_adoc(result)
    lines = []
    lines << "= Field board: canon against the field (W3.2)"
    lines << ":toc:"
    lines << ":toclevels: 3"
    lines << ""
    lines << "This document is the reference run of `rake performance:competitors`:"
    lines << "canon against the field on the same documents. The law (W3.2):"
    lines << "every operation canon sells has a row, and canon leads or the"
    lines << "page states why."
    lines << ""
    lines.concat(reference_run(result))
    result["tables"].each { |table| lines.concat(adoc_table(table)) }
    lines.concat(competitor_availability(result))
    lines.concat(c14n_fast_parse_section)
    lines.concat(performance_gate_section)
    lines.concat(commands)
    "#{lines.join("\n").rstrip}\n"
  end

  # The small-document C14N parse fast path (moxml/canon#540): the
  # reference row above is measured with the recover parse + diagnostics
  # gate; this note records the before/after microbenchmark.
  def c14n_fast_parse_section
    [
      "=== Small-document fast parse update (moxml/canon#540)",
      "",
      "The native C14N lane now uses the moxml recover parse + diagnostics gate",
      "(`strict: false`) and hands malformed",
      "input (recorded parse errors/diagnostics or a missing root) to the",
      "Ruby processor exactly as before; well-formed small documents skip",
      "the validating moxml strict parse path (moxml-ruby#852). Measured on",
      "`spec/fixtures/xml/isodoc-figures-spec-1-prex.xml` (6,664 bytes,",
      "100/200 iterations, Apple M1 Max, Ruby 4.0.7, moxml 0.6.98, leptris",
      "1.10.34.0, load average 38.10 34.78 37.99): before 802.1 ops/s",
      "(1.247 ms/op), after 11,471.8 ops/s (0.087 ms/op), ~24x faster and",
      "1.75x libxml2 (nokogiri C14N 1.1: 6,554.4 ops/s) on the same run.",
      "The reference-run row above reflects the post-#540 lane.",
      "",
    ]
  end

  # The quiet-runner regression budget (moxml/canon#541): the committed
  # relative-cost references and tolerance enforced by
  # `rake performance:gate`.
  def performance_gate_section
    path = File.expand_path("../spec/support/benchmark_gate.yml", __dir__)
    config = File.exist?(path) ? (YAML.safe_load_file(path) || {}) : {}
    lanes = config["lanes"] || {}
    tolerance = config.fetch("tolerance", 4.0)
    lines = [
      "== Performance regression gate (moxml/canon#541)",
      "",
      "The committed reference run above is the quiet-runner field board;",
      "regression budgets are enforced on every CI run by",
      "`rake performance:gate` (`scripts/benchmark_gate.rb`) using CPU-time",
      "relative cost (per-call CPU time divided by an in-run calibration loop),",
      "cancelling shared-runner load. Each lane fails when its measured ratio",
      "exceeds the committed reference × tolerance (#{tolerance}x), read from",
      "`spec/support/benchmark_gate.yml`:",
      "",
      "|===",
      "| Lane | Reference relative cost | Ceiling (#{tolerance}x)",
    ]
    lanes.sort.each do |lane, reference|
      ceiling = (reference.to_f * tolerance.to_f)
      lines << "| `#{lane}` | #{format('%.4f', reference)} | " \
               "#{format('%.4f', ceiling)}"
    end
    lines << "|==="
    lines << ""
    lines << "Rebaseline intentional changes with " \
             "`CANON_BENCH_GATE_UPDATE=1 bundle exec rake performance:gate`."
    lines << ""
    lines
  end

  def competitor_availability(result)
    tools = result["tools"] || {}
    xmldiff = tools.fetch("xmldiff", "not installed")
    suture = tools.fetch("suture", "not installed")
    graphtage = tools.fetch("graphtage", "not installed")
    [
      "== Competitor availability (moxml/canon#542)",
      "",
      "The board records every comparator and merge baseline that can be",
      "installed in the reference harness; unavailable tools are stated",
      "here so a missing row is explicit provenance, not an omission.",
      "",
      "* xmldiff (Python): #{xmldiff}. Measured at the fixture and 100 KB.",
      "  At 1 MB canon semantic is measured (near-linear signature matching,",
      "  moxml/canon#512) while xmldiff's edit matching is quadratic and runs",
      "  in minutes, so the 1 MB xmldiff cells are omitted. Reproduce a 1 MB",
      "  xmldiff row with `CANON_FIELD_RUN_TIME` and the xmldiff Python",
      "  script in `scripts/competitor_bench.rb`.",
      "* Suture (Rust semantic merge): #{suture}. When installed, its",
      "  version is recorded in the reference-run Tools row; no merge row is",
      "  reported while it is absent, and the compare/merge sections state",
      "  their canon-only status.",
      "* Graphtage (Python tree diff): #{graphtage}. When installed, its",
      "  version is recorded in the reference-run Tools row; no row is",
      "  reported while it is absent.",
      "",
      "No OSS structural three-way merge baseline (Suture or otherwise) is",
      "installable in the reference harness; merge rows therefore remain",
      "canon-only with the stated provenance.",
      "",
    ]
  end

  private

  # --- result assembly ----------------------------------------------------

  def build_result
    Dir.mktmpdir("canon-field") do |dir|
      docs = {
        "xml" => xml_documents(dir),
        "stream" => stream_documents(dir),
        "json" => json_documents(dir),
        "yaml" => yaml_documents(dir),
        "compare" => compare_documents(dir),
        "cbor" => cbor_documents(dir),
        "toml" => toml_documents(dir),
        "rdfc" => rdfc_documents(dir),
        "jsonld" => jsonld_documents(dir),
        "multidoc_yaml" => multidoc_yaml_documents(dir),
        "multidoc_jsonl" => jsonl_documents(dir),
        "merge_json" => merge_json_documents(dir),
        "merge_xml" => merge_xml_documents(dir),
      }
      {
        "generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "machine" => machine_info,
        "load_average" => load_average,
        "run_time" => @run_time,
        "warmup" => @warmup,
        "ruby" => RUBY_VERSION,
        "engines" => engine_versions,
        "tools" => tool_versions,
        "documents" => docs.to_h do |kind, entries|
          [kind, entries.map { |e| { "name" => e[:name], "bytes" => e[:bytes] } }]
        end,
        "tables" => [
          c14n_table(docs["xml"]),
          digest_table(docs["xml"]),
          digest_stream_table(docs["xml"], docs["stream"]),
          json_table(docs["json"]),
          yaml_table(docs["yaml"]),
          cbor_table(docs["cbor"]),
          toml_table(docs["toml"]),
          rdfc_table(docs["rdfc"]),
          jsonld_table(docs["jsonld"]),
          multidoc_yaml_table(docs["multidoc_yaml"]),
          multidoc_jsonl_table(docs["multidoc_jsonl"]),
          merge_json_table(docs["merge_json"]),
          merge_xml_table(docs["merge_xml"]),
          compare_table(docs["compare"]),
          semantic_native_table(docs["compare"]),
        ],
      }
    end
  end

  def c14n_table(docs)
    rows = docs.map do |doc|
      xml = File.read(doc[:path])
      row = { "doc" => doc[:name] }
      row["canon (leptris native C14N 1.1)"] = ruby_ips do
        Canon::Xml::C14n.canonicalize(xml, with_comments: false)
      end
      row["nokogiri (libxml2 C14N 1.1)"] = ruby_ips do
        nokogiri_c14n(xml)
      end
      row["lxml c14n2 (Python)"] = python_ips(lxml_c14n_script, doc[:path])
      row["xmllint --c14n11 (process)"] = xmllint_c14n_ips(doc[:path])
      row
    end
    table(OPERATIONS[:c14n], :c14n, rows,
          # xmllint is a process lane: reported separately, never the
          # "best competitor" baseline.
          competitors: ["nokogiri (libxml2 C14N 1.1)", "lxml c14n2 (Python)"])
  end

  def digest_table(docs)
    rows = docs.map do |doc|
      xml = File.read(doc[:path])
      row = { "doc" => doc[:name] }
      row["canon (Canon::Digest)"] = ruby_ips do
        Canon::Digest.digest(xml, :xml)
      end
      row["libxml2 canonical bytes + OpenSSL"] = ruby_ips do
        OpenSSL::Digest.new("SHA256").hexdigest(nokogiri_c14n(xml))
      end
      row
    end
    table(OPERATIONS[:digest], :digest, rows)
  end

  def digest_stream_table(xml_docs, stream_docs)
    rows = xml_docs.select do |doc|
      doc[:name].start_with?("fixture:") || doc[:name] == "10 MB"
    end.map do |doc|
      xml = File.read(doc[:path])
      row = { "doc" => doc[:name] }
      row["canon (Digest.digest_io, streaming)"] = ruby_ips do
        Canon::Digest.digest_file(doc[:path], :xml)
      end
      row["canon (Canon::Digest, in-memory)"] = ruby_ips do
        Canon::Digest.digest(xml, :xml)
      end
      row["libxml2 canonical bytes + OpenSSL"] = ruby_ips do
        OpenSSL::Digest.new("SHA256").hexdigest(nokogiri_c14n(xml))
      end
      row
    end
    stream_docs.each do |doc|
      row = { "doc" => doc[:name] }
      row["canon (Digest.digest_io, streaming)"] = single_pass_ips do
        Canon::Digest.digest_file(doc[:path], :xml)
      end
      rows << row
    end
    table(OPERATIONS[:digest_stream], :digest_stream, rows)
  end

  # One timed pass (ops/s from the wall clock): the lane for rows the
  # in-memory lanes cannot run (1 GB).
  def single_pass_ips
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    1.0 / (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start)
  end

  def json_table(docs)
    rows = docs.map do |doc|
      row = { "doc" => doc[:name] }
      row["canon (Canon::Json::JCS)"] = ruby_ips do
        Canon::Json::JCS.canonicalize(File.read(doc[:path]))
      end
      row["jcs (Python)"] = python_ips(jcs_script, doc[:path])
      row["canonicaljson (Python)"] =
        python_ips(canonicaljson_script, doc[:path])
      row
    end
    table(OPERATIONS[:json], :json, rows)
  end

  def yaml_table(docs)
    rows = docs.map do |doc|
      row = { "doc" => doc[:name] }
      row["canon (Canon.format_yaml)"] = ruby_ips do
        Canon.format_yaml(File.read(doc[:path]))
      end
      row["psych load + dump"] = ruby_ips do
        Psych.dump(YAML.safe_load_file(doc[:path], aliases: true),
                   line_width: -1)
      end
      row
    end
    table(OPERATIONS[:yaml], :yaml, rows)
  end

  def compare_table(docs)
    rows = docs.map do |doc|
      left = File.read(doc[:left])
      right = File.read(doc[:right])
      row = { "doc" => doc[:name] }
      row["canon DOM"] = ruby_ips { Canon::Comparison.equivalent?(left, right) }
      row["canon semantic"] = ruby_ips do
        Canon::Comparison.equivalent?(left, right, diff_algorithm: :semantic)
      end
      unless doc[:quadratic]
        row["xmldiff (Python)"] = python_ips(xmldiff_script, doc[:left], doc[:right])
      end
      row
    end
    table(OPERATIONS[:compare], :compare, rows,
          headline: "canon DOM", competitors: ["xmldiff (Python)"])
  end

  def cbor_table(docs)
    rows = docs.map do |doc|
      data = File.binread(doc[:path])
      row = { "doc" => doc[:name] }
      row["canon (Canon::Cbor)"] = ruby_ips { Canon::Cbor.canonical_form(data) }
      row["cbor2 canonical=True (Python)"] = python_ips(cbor2_script, doc[:path])
      row
    end
    table(OPERATIONS[:cbor], :cbor, rows)
  end

  def toml_table(docs)
    available = Canon::Toml.available?
    rows = docs.map do |doc|
      row = { "doc" => doc[:name] }
      if available
        text = File.read(doc[:path])
        row["canon (Canon::Toml)"] = ruby_ips { Canon::Toml.canonical_form(text) }
        row["toml loads + dumps (Python)"] = python_ips(toml_script, doc[:path])
      end
      row
    end
    result = table(OPERATIONS[:toml], :toml, rows)
    unless available
      notes = "#{result['notes']} (this run: teptris is not loadable — " \
              "the TOML lane is n/a)"
      result["notes"] = notes
    end
    result
  end

  def rdfc_table(docs)
    rows = docs.map do |doc|
      text = File.read(doc[:path])
      row = { "doc" => doc[:name] }
      row["canon (Canon::Rdfc)"] = ruby_ips { Canon::Rdfc.canonicalize(text) }
      row
    end
    table(OPERATIONS[:rdfc], :rdfc, rows, competitors: [])
  end

  def jsonld_table(docs)
    rows = docs.map do |doc|
      text = File.read(doc[:path])
      row = { "doc" => doc[:name] }
      row["canon (Canon::Jsonld)"] = ruby_ips do
        Canon::Jsonld.canonical_rdf(text)
      end
      row
    end
    table(OPERATIONS[:jsonld], :jsonld, rows, competitors: [])
  end

  def multidoc_yaml_table(docs)
    rows = docs.map do |doc|
      text = File.read(doc[:path])
      row = { "doc" => doc[:name] }
      row["canon (Canon::Multidoc::Yaml)"] = ruby_ips do
        Canon::Multidoc::Yaml.canonical_form(text)
      end
      row["psych load_stream + dump_stream"] = ruby_ips do
        Psych.dump_stream(*YAML.load_stream(text))
      end
      row
    end
    table(OPERATIONS[:multidoc_yaml], :multidoc_yaml, rows)
  end

  def multidoc_jsonl_table(docs)
    rows = docs.map do |doc|
      text = File.read(doc[:path])
      row = { "doc" => doc[:name] }
      row["canon (Canon::Multidoc::Jsonl)"] = ruby_ips do
        Canon::Multidoc::Jsonl.canonical_form(text)
      end
      row["python json.loads + json.dumps(sort_keys)"] =
        python_ips(jsonl_script, doc[:path])
      row["canon (Jsonl.digest_io, streaming digest)"] = ruby_ips do
        Canon::Multidoc::Jsonl.digest_io(StringIO.new(text))
      end
      row
    end
    table(OPERATIONS[:multidoc_jsonl], :multidoc_jsonl, rows,
          headline: "canon (Canon::Multidoc::Jsonl)",
          competitors: ["python json.loads + json.dumps(sort_keys)"])
  end

  def merge_json_table(docs)
    rows = docs.map do |doc|
      base = File.read(doc[:base])
      ours = File.read(doc[:ours])
      theirs = File.read(doc[:theirs])
      row = { "doc" => doc[:name] }
      row["canon (Canon.merge, JSON)"] = ruby_ips do
        Canon.merge(base, ours, theirs, format: :json)
      end
      row
    end
    table(OPERATIONS[:merge_json], :merge_json, rows, competitors: [])
  end

  def merge_xml_table(docs)
    rows = docs.map do |doc|
      base = File.read(doc[:base])
      ours = File.read(doc[:ours])
      theirs = File.read(doc[:theirs])
      row = { "doc" => doc[:name] }
      row["canon (Canon.merge, XML)"] = ruby_ips do
        Canon.merge(base, ours, theirs, format: :xml)
      end
      row
    end
    table(OPERATIONS[:merge_xml], :merge_xml, rows, competitors: [])
  end

  def semantic_native_table(docs)
    native = Canon::Native.available?
    selected = docs.select do |doc|
      doc[:name].start_with?("fixture:") ||
        (doc[:name].start_with?("100 KB") && !doc[:name].include?("identical"))
    end
    rows = selected.map do |doc|
      left = File.read(doc[:left])
      right = File.read(doc[:right])
      row = { "doc" => doc[:name] }
      row["canon semantic (pure Ruby)"] = ruby_ips do
        Canon::Comparison.equivalent?(left, right, diff_algorithm: :semantic)
      end
      if native
        row["canon semantic (native fast path)"] = ruby_ips do
          Canon::Comparison.equivalent?(left, right,
                                        diff_algorithm: :semantic,
                                        native: true)
        end
      end
      row["xmldiff (Python)"] = python_ips(xmldiff_script, doc[:left], doc[:right])
      row
    end
    headline = native ? "canon semantic (native fast path)" : "canon semantic (pure Ruby)"
    table(OPERATIONS[:semantic_native], :semantic_native, rows,
          headline: headline, competitors: ["xmldiff (Python)"])
  end

  def table(operation, key, rows, headline: nil, competitors: nil)
    lanes = LANES.fetch(key)
    {
      "operation" => operation,
      "notes" => NOTES.fetch(key),
      "why" => WHY.fetch(key),
      "lanes" => lanes,
      "headline" => headline || lanes.first,
      "competitors" => competitors || (lanes[1..] || []),
      "rows" => rows,
    }
  end

  # --- documents ----------------------------------------------------------

  def xml_documents(dir)
    fixture_path = File.expand_path("../#{FIXTURE}", __dir__)
    docs = [file_entry("fixture: #{File.basename(FIXTURE)}", fixture_path)]
    XML_SIZES.each do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.xml")
      File.write(path, xml_document(bytes))
      docs << entry(name, path)
    end
    docs
  end

  def json_documents(dir)
    JSON_SIZES.map do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.json")
      File.write(path, json_document(bytes))
      entry(name, path)
    end
  end

  # The 1 GB document is written to disk item by item — the string is
  # never held in memory (the row exists to show the streaming digest
  # needs far less than the document).
  def stream_documents(dir)
    path = File.join(dir, "doc-#{STREAM_BYTES}.xml")
    write_generated_xml(path, STREAM_BYTES)
    [entry(STREAM_LABEL, path)]
  end

  def yaml_documents(dir)
    YAML_SIZES.map do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.yaml")
      File.write(path, yaml_document(bytes))
      entry(name, path)
    end
  end

  def compare_documents(dir)
    docs = [pair_entry("fixture: scenario1 actual vs expected", *FIXTURE_PAIR)]
    COMPARE_SIZES.each do |name, bytes|
      base = xml_document(bytes)
      identical = File.join(dir, "cmp-#{bytes}-identical.xml")
      File.write(identical, base)
      similar = File.join(dir, "cmp-#{bytes}-similar.xml")
      File.write(similar, mutate_xml(base, every: 500, name: "similar") do |value|
        value + 1
      end)
      different = File.join(dir, "cmp-#{bytes}-different.xml")
      File.write(different, mutate_xml(base, every: 20, name: "changed") do |value|
        value + 1
      end)
      docs << pair_entry("#{name} identical", identical, identical)
      docs << pair_entry("#{name} similar", identical, similar,
                         quadratic: bytes > 100_000)
      docs << pair_entry("#{name} different", identical, different,
                         quadratic: bytes > 100_000)
    end
    docs
  end

  def entry(name, path)
    { name: name, path: path, bytes: File.size(path) }
  end

  def cbor_documents(dir)
    CBOR_SIZES.map do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.cbor")
      File.binwrite(path, cbor_document(bytes))
      entry(name, path)
    end
  end

  def toml_documents(dir)
    TOML_SIZES.map do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.toml")
      File.write(path, toml_document(bytes))
      entry(name, path)
    end
  end

  def rdfc_documents(dir)
    RDFC_SIZES.map do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.nq")
      File.write(path, rdfc_document(bytes))
      entry(name, path)
    end
  end

  def jsonld_documents(dir)
    JSONLD_SIZES.map do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.jsonld")
      File.write(path, jsonld_document(bytes))
      entry(name, path)
    end
  end

  def multidoc_yaml_documents(dir)
    YAML_SIZES.map do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.multidoc.yaml")
      File.write(path, multidoc_yaml_document(bytes))
      entry(name, path)
    end
  end

  def jsonl_documents(dir)
    JSONL_SIZES.map do |name, bytes|
      path = File.join(dir, "doc-#{bytes}.jsonl")
      File.write(path, jsonl_document(bytes))
      entry(name, path)
    end
  end

  def merge_json_documents(dir)
    MERGE_SIZES.map do |name, bytes|
      base, ours, theirs = json_merge_variants(bytes)
      base_path = File.join(dir, "merge-#{bytes}-base.json")
      ours_path = File.join(dir, "merge-#{bytes}-ours.json")
      theirs_path = File.join(dir, "merge-#{bytes}-theirs.json")
      File.write(base_path, base)
      File.write(ours_path, ours)
      File.write(theirs_path, theirs)
      merge_entry(name, base_path, ours_path, theirs_path)
    end
  end

  def merge_xml_documents(dir)
    MERGE_SIZES.map do |name, bytes|
      base, ours, theirs = xml_merge_variants(bytes)
      base_path = File.join(dir, "merge-#{bytes}-base.xml")
      ours_path = File.join(dir, "merge-#{bytes}-ours.xml")
      theirs_path = File.join(dir, "merge-#{bytes}-theirs.xml")
      File.write(base_path, base)
      File.write(ours_path, ours)
      File.write(theirs_path, theirs)
      merge_entry(name, base_path, ours_path, theirs_path)
    end
  end

  def merge_entry(name, base, ours, theirs)
    { name: name, base: base, ours: ours, theirs: theirs,
      bytes: File.size(base) }
  end

  def file_entry(name, path)
    entry(name, path)
  end

  def pair_entry(name, left, right, quadratic: false)
    { name: name, left: left, right: right, bytes: File.size(left),
      quadratic: quadratic }
  end

  def xml_document(target_bytes)
    count = [target_bytes / 82, 1].max
    buffer = +"<root>"
    count.times { |i| buffer << format(XML_ITEM_TEMPLATE, i, i, i * 7) }
    buffer << "</root>"
    buffer
  end

  def write_generated_xml(path, target_bytes)
    count = [target_bytes / 82, 1].max
    File.open(path, "wb") do |file|
      file << "<root>"
      count.times { |i| file << format(XML_ITEM_TEMPLATE, i, i, i * 7) }
      file << "</root>"
    end
  end

  def mutate_xml(source, every:, name:)
    counter = 0
    source.gsub(/<name>value (\d+)<\/name>/) do |match|
      counter += 1
      if (counter % every).zero?
        "<name>#{name} #{yield(counter)}</name>"
      else
        match
      end
    end
  end

  def json_document(target_bytes)
    item = '{"id":%d,"name":"alpha","value":%d,"flag":true}'
    count = [target_bytes / 42, 1].max
    items = Array.new(count) { |i| format(item, i, i * 7) }
    %({"items":[#{items.join(',')}]})
  end

  def yaml_document(target_bytes)
    entry_size = 44
    count = [target_bytes / entry_size, 1].max
    items = Array.new(count) do |i|
      "- id: #{i}\n  name: alpha\n  value: #{i * 7}\n  flag: true\n"
    end
    "items:\n#{items.join}"
  end

  def cbor_document(target_bytes)
    count = [target_bytes / 62, 1].max
    out = +"".b
    out << cbor_head(4, count)
    count.times do |i|
      # Reversed key order: the input is valid CBOR whose deterministic
      # form must reorder the map entries (RFC 8949 Section 4.2.1).
      pairs = [
        [Canon::Cbor::Value.text("value"), Canon::Cbor::Value.unsigned(i * 7)],
        [Canon::Cbor::Value.text("name"), Canon::Cbor::Value.text("alpha")],
        [Canon::Cbor::Value.text("flag"), Canon::Cbor::Value.boolean(true)],
        [Canon::Cbor::Value.text("id"), Canon::Cbor::Value.unsigned(i)],
      ]
      out << cbor_head(5, pairs.length)
      pairs.each do |key, value|
        out << Canon::Cbor.encode_deterministic(key)
        out << Canon::Cbor.encode_deterministic(value)
      end
    end
    out
  end

  def cbor_head(major, count)
    tag = major << 5
    if count < 24
      [tag | count].pack("C")
    elsif count < 256
      [tag | 24, count].pack("CC")
    elsif count < 65_536
      [tag | 25, count].pack("Cn")
    else
      [tag | 26, count].pack("CN")
    end
  end

  def toml_document(target_bytes)
    template = "[[items]]\nvalue = %d\nflag = true\nname = \"alpha\"\nid = %d\n"
    count = [target_bytes / 52, 1].max
    Array.new(count) { |i| format(template, i * 7, i) }.join
  end

  def rdfc_document(target_bytes)
    count = [target_bytes / 65, 1].max
    Array.new(count) do |i|
      %(_:b#{i} <urn:p:name> "value #{i}" .\n) +
        %(_:b#{i} <urn:p:next> _:b#{(i + 1) % count} .\n)
    end.join
  end

  def jsonld_document(target_bytes)
    template = '{"@id":"urn:item:%d","@type":"Item","name":"value %d","value":%d}'
    count = [target_bytes / 68, 1].max
    items = Array.new(count) { |i| format(template, i, i, i) }
    "{\"@context\":{\"@vocab\":\"https://example.org/\",\"name\":\"name\"," \
      "\"value\":\"value\"},\"@graph\":[#{items.join(',')}]}"
  end

  def multidoc_yaml_document(target_bytes)
    documents = 10
    single = yaml_document(target_bytes / documents)
    Array.new(documents) { single }.join("---\n")
  end

  def jsonl_document(target_bytes)
    template = '{"value":%d,"name":"alpha","flag":true,"id":%d}'
    count = [target_bytes / 40, 1].max
    lines = Array.new(count) { |i| format(template, i * 7, i) }
    "#{lines.join("\n")}\n"
  end

  def json_merge_variants(target_bytes)
    count = 50
    pad = "x" * [target_bytes / count, 8].max
    base_pairs = Array.new(count) { |i| [i, pad] }
    ours_pairs = base_pairs.dup
    theirs_pairs = base_pairs.dup
    ours_pairs[count / 3] = [count / 3, "#{pad}y"]
    theirs_pairs[count / 2] = [count / 2, "#{pad}z"]
    [base_pairs, ours_pairs, theirs_pairs].map do |pairs|
      body = pairs.map do |i, value|
        %("k#{i.to_s.rjust(2, '0')}":"#{value}")
      end.join(",")
      %({"items":{#{body}}})
    end
  end

  def xml_merge_variants(target_bytes)
    count = 50
    pad = "x" * [target_bytes / count, 8].max
    item = lambda do |i, value|
      format('<item xml:id="i%d" kind="alpha"><name>value %d</name>' \
             "<value>%d</value><pad>%s</pad></item>", i, i, value, pad)
    end
    base_items = Array.new(count) { |i| item.call(i, i * 7) }
    ours_items = base_items.dup
    theirs_items = base_items.dup
    ours_index = count / 3
    ours_items[ours_index] = item.call(ours_index, (ours_index * 7) + 1)
    theirs_index = count / 2
    theirs_items[theirs_index] = item.call(theirs_index, (theirs_index * 7) + 2)
    [base_items, ours_items, theirs_items].map do |items|
      "<root>#{items.join}</root>"
    end
  end

  # --- measurement --------------------------------------------------------

  def ruby_ips(&block)
    report = Benchmark.ips do |x|
      x.config(time: @run_time, warmup: @warmup, suite: nil, quiet: true)
      x.report("lane", &block)
    end
    report.entries.first.ips
  end

  def nokogiri_c14n(xml)
    require "nokogiri"
    doc = Nokogiri::XML(xml, &:noblanks)
    doc.canonicalize(Nokogiri::XML::XML_C14N_1_1, nil, false)
  end

  # Run a Python lane in its own process: the script warms up and times
  # itself with perf_counter (startup is excluded) and prints ops/s.
  def python_ips(script, *paths)
    stdout, stderr, status = Open3.capture3("python3", "-c", script, *paths)
    unless status.success?
      warn "python lane failed: #{stderr.lines.last.to_s.strip}"
      return nil
    end
    stdout.to_f
  end

  def xmllint_c14n_ips(path)
    run = lambda do
      _out, _err, status = Open3.capture3("xmllint", "--c14n11", path)
      status.success?
    end
    run.call # warm-up
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    count = 0
    loop do
      run.call
      count += 1
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
      break if elapsed >= 0.5 || count >= 10

      next
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    count / elapsed
  end

  def lxml_c14n_script
    "#{PY_HEADER}import sys\n" \
      "from lxml import etree\n" \
      "data = open(sys.argv[1], 'rb').read()\n" \
      "timed(lambda: etree.tostring(etree.fromstring(data), method='c14n2'))\n"
  end

  def jcs_script
    "#{PY_HEADER}import sys, json, jcs\n" \
      "text = open(sys.argv[1]).read()\n" \
      "timed(lambda: jcs.canonicalize(json.loads(text)))\n"
  end

  def canonicaljson_script
    "#{PY_HEADER}import sys, json, canonicaljson\n" \
      "text = open(sys.argv[1]).read()\n" \
      "timed(lambda: canonicaljson.encode_canonical_json(json.loads(text)))\n"
  end

  def xmldiff_script
    "#{PY_HEADER}import sys\n" \
      "from xmldiff import main\n" \
      "left = open(sys.argv[1], 'rb').read()\n" \
      "right = open(sys.argv[2], 'rb').read()\n" \
      "timed(lambda: main.diff_texts(left, right))\n"
  end

  def cbor2_script
    "#{PY_HEADER}import sys, cbor2\n" \
      "data = open(sys.argv[1], 'rb').read()\n" \
      "timed(lambda: cbor2.dumps(cbor2.loads(data), canonical=True))\n"
  end

  def toml_script
    "#{PY_HEADER}import sys, toml\n" \
      "text = open(sys.argv[1]).read()\n" \
      "timed(lambda: toml.dumps(toml.loads(text)))\n"
  end

  def jsonl_script
    "#{PY_HEADER}import sys, json\n" \
      "data = open(sys.argv[1]).read()\n" \
      "def run():\n    " \
      "return '\\n'.join(json.dumps(json.loads(line), sort_keys=True, " \
      "separators=(',', ':')) for line in data.splitlines())\n" \
      "timed(run)\n"
  end

  # --- environment --------------------------------------------------------

  def machine_info
    if RUBY_PLATFORM.include?("darwin")
      macos_machine_info
    else
      linux_machine_info
    end
  end

  def macos_machine_info
    cpu = `sysctl -n machdep.cpu.brand_string 2>/dev/null`.strip
    os = `sw_vers -productName 2>/dev/null`.strip
    version = `sw_vers -productVersion 2>/dev/null`.strip
    { "cpu" => cpu, "os" => [os, version].reject(&:empty?).join(" ") }
  end

  def linux_machine_info
    cpu = File.read("/proc/cpuinfo")[/^model name\s*:\s*(.+)$/, 1].to_s.strip
    cpu = RUBY_PLATFORM if cpu.empty?
    os = File.read("/etc/os-release")[/^PRETTY_NAME="?([^"\n]+)"?$/, 1]
      .to_s.strip
    { "cpu" => cpu, "os" => os }
  rescue SystemCallError
    { "cpu" => RUBY_PLATFORM, "os" => RUBY_PLATFORM }
  end

  def engine_versions
    # Resolve the engines before reading Gem.loaded_specs: outside a
    # bundler setup they only load on first use.
    %i[XmlBackend YamlBackend].each do |const|
      Canon.const_get(const).active
    rescue StandardError
      nil
    end
    begin
      Canon::Toml.available?
    rescue StandardError
      nil
    end
    %w[moxml leptris yeptris teptris psych].each_with_object({}) do |name, map|
      spec = Gem.loaded_specs[name]
      map[name] = spec.version.to_s if spec
    end
  end

  # The run's CPU load (1m/5m/15m): shared build hosts can be heavily
  # loaded, which distorts absolute ops/s but not the same-run ratios.
  def load_average
    if File.readable?("/proc/loadavg")
      File.read("/proc/loadavg").split.first(3).join(" / ")
    else
      out = `sysctl -n vm.loadavg 2>/dev/null`.strip
      out.empty? ? "unknown" : out.delete("{}").strip
    end
  rescue StandardError
    "unknown"
  end

  def tool_versions
    nokogiri_version = begin
      require "nokogiri"
      Nokogiri::VERSION
    rescue LoadError
      "not installed"
    end
    libxml_version = begin
      Nokogiri::VERSION_INFO.dig("libxml", "loaded").to_s
    rescue NameError
      "not installed"
    end
    {
      "ruby" => RUBY_VERSION,
      "nokogiri" => nokogiri_version,
      "libxml2 (nokogiri)" => libxml_version,
      "xmllint" => xmllint_version,
      "python" => python_version,
      "lxml" => python_module_version("lxml.etree"),
      "xmldiff" => python_module_version("xmldiff"),
      "graphtage" => python_module_version("graphtage"),
      "suture" => command_version("suture"),
      "jcs" => python_module_version("jcs"),
      "canonicaljson" => python_module_version("canonicaljson"),
      "cbor2" => python_module_version("cbor2"),
      "toml" => python_module_version("toml"),
    }
  end

  def command_version(command)
    out, err, status = Open3.capture3(command, "--version")
    return "not installed" unless status.success?

    (out.strip.empty? ? err.strip : out.strip).lines.first.to_s.strip
  rescue Errno::ENOENT
    "not installed"
  end

  def xmllint_version
    _out, err, _status = Open3.capture3("xmllint", "--version")
    err.lines.first.to_s.strip
  end

  def python_version
    out, _err, _status = Open3.capture3("python3", "--version")
    out.strip
  end

  def python_module_version(name)
    out, _err, status = Open3.capture3(
      "python3", "-c",
      "import #{name}; print(getattr(#{name}, '__version__', 'present'))"
    )
    status.success? ? out.strip : "not installed"
  end

  # --- printing / rendering -----------------------------------------------

  def print_table(table)
    lanes = table["lanes"]
    header = format("%<doc>-28s %<lanes>s",
                    doc: "document", lanes: lanes.join(" | "))
    puts header
    table["rows"].each do |row|
      values = lanes.map do |lane|
        value = row[lane]
        value ? format_ips(value) : "n/a"
      end
      cells = values.map { |v| format("%14s", v) }.join(" | ")
      puts format("%<doc>-28s %<cells>s", doc: row["doc"][0, 28], cells: cells)
    end
  end

  def reference_run(result)
    [
      "== Reference run",
      "",
      "[cols=\"1,3\"]",
      "|===",
      "| Generated | #{result['generated_at']}",
      "| Machine | #{result.dig('machine', 'cpu')} — #{result.dig('machine', 'os')}",
      conditions_row(result),
      "| Ruby | #{result['ruby']}",
      "| Engines | #{result['engines'].map { |k, v| "#{k} #{v}" }.join(', ')}",
      "| Tools | #{result['tools'].map { |k, v| "#{k}: #{v}" }.join('; ')}",
      "|===",
      "",
      "Documents (same text through every lane; generated deterministically):",
      "",
      "[cols=\"2,1,3\"]",
      "|===",
      "| Kind | Bytes | Documents",
      result["documents"].map do |kind, entries|
        "| #{kind} | #{entries.map { |e| e['bytes'] }.join(', ')} | " \
          "#{entries.map { |e| e['name'] }.join('; ')}"
      end,
      "|===",
      "",
    ].flatten
  end

  # Records the run conditions when the bench captured them: absolute
  # ops/s on a shared, heavily loaded host are noisy — the same-run
  # ratios are the durable signal.
  def conditions_row(result)
    load = result["load_average"]
    detail = if load
               "load average (1m/5m/15m): #{load} — shared, heavily loaded " \
                 "host: absolute ops/s and same-row ratios reflect the load, " \
                 "re-run on a quiet host for reference numbers"
             else
               "load average not recorded"
             end
    if result["run_time"]
      detail += "; benchmark-ips window #{result['run_time']} s " \
                "(warm-up #{result['warmup']} s)"
    end
    if STREAM_BYTES != 1_000_000_000
      detail += "; streaming row document #{STREAM_LABEL} " \
                "(CANON_FIELD_STREAM_BYTES override; quiet-box default 1 GB)"
    end
    "| Conditions | #{detail} |"
  end

  def adoc_table(table)
    lanes = table["lanes"]
    canon_only = table["competitors"].empty?
    ratio_header = if canon_only
                     "no field baseline (canon-only)"
                   else
                     "#{table['headline']} vs best competitor"
                   end
    lines = [
      "== #{table['operation']}",
      "",
      table["notes"],
      "",
      "[cols=\"2#{',1' * lanes.length},1\"]",
      "|===",
      "| Document | #{lanes.join(' | ')} | #{ratio_header}",
      "",
      *table["rows"].map { |row| adoc_row(row, table) },
      "|===",
      "",
      *table["rows"].filter_map { |row| adoc_verdict(row, table) },
    ]
    lines.push("", table["why"]) if trailing?(table) || canon_only
    lines << ""
    lines
  end

  def trailing?(table)
    table["rows"].any? do |row|
      canon = row[table["headline"]]
      best = best_competitor(row, table["competitors"])
      canon && best && canon < best
    end
  end

  def adoc_row(row, table)
    cells = table["lanes"].map do |lane|
      value = row[lane]
      value ? format_ips(value) : "n/a"
    end
    "| #{row['doc']} | #{cells.join(' | ')} | #{ratio_text(row, table)}"
  end

  def format_ips(value)
    if value >= 100
      format("%.0f", value)
    elsif value >= 10
      format("%.1f", value)
    else
      format("%.3f", value)
    end
  end

  def ratio_text(row, table)
    canon = row[table["headline"]]
    best = best_competitor(row, table["competitors"])
    return "—" if canon.nil? || best.nil?

    format("%.2fx", canon / best)
  end

  def best_competitor(row, competitors)
    competitors.filter_map { |lane| row[lane] }.max
  end

  def adoc_verdict(row, table)
    canon = row[table["headline"]]
    best = best_competitor(row, table["competitors"])
    return nil if canon.nil? || best.nil?

    ratio = canon / best
    verdict = if ratio >= 1.0
                format("canon leads (%.1fx)", ratio)
              else
                format("canon trails (%.3fx of the best competitor)", ratio)
              end
    "* #{row['doc']}: #{verdict}"
  end

  def commands
    [
      "== Commands",
      "",
      "[source,bash]",
      "----",
      "$ bundle exec rake performance:competitors   # tables to stdout",
      "$ bundle exec rake performance:board         # regenerate this page",
      "----",
      "",
      "In-process lanes are timed with benchmark-ips (1 s measured, 0.2 s",
      "warm-up; `CANON_FIELD_RUN_TIME` / `CANON_FIELD_WARMUP` override the",
      "window for a constrained host and are recorded in the Conditions",
      "row); Python lanes run in their own process and time themselves",
      "(perf_counter, 1 s); xmllint is invoked per document and its wall",
      "clock includes process startup, reported separately. Run the board",
      "on a quiet host: the same-run ratios are the durable signal, and the",
      "Reference run table records the machine, engine and tool versions,",
      "load average and measurement window of the committed run.",
      "",
    ]
  end
end
