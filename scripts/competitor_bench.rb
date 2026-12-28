# frozen_string_literal: true

require "benchmark/ips"
require "open3"
require "openssl"
require "tmpdir"
require "time"
require "yaml"
require "canon"
require "canon/comparison"
require "canon/digest"
require "canon/json/jcs"
require "canon/xml/c14n"

# The SOTA board: canon against the field on the same documents
# (moxml/canon#408, W3.2 — canon leads or the page states why).
#
# In-process lanes (canon, Nokogiri/libxml2, Psych) are timed with
# benchmark-ips; process lanes (Python reference tools, xmllint) run in
# their own process and report their own internal timing (xmllint is a
# true per-invocation wall clock and is reported separately).
#
# `rake performance:competitors` prints the tables;
# `rake performance:board` also renders docs/_references/sota-board.adoc
# (the committed page is the reference run).
class CompetitorBench
  REPORT_PATH = "tmp/sota-board.yml"
  OUTPUT = "docs/_references/sota-board.adoc"

  FIXTURE = "spec/fixtures/xml/isodoc-figures-spec-1-prex.xml"
  FIXTURE_PAIR = [
    "spec/fixtures/xml/scenario1-single-leaf-single-line-parent-actual.xml",
    "spec/fixtures/xml/scenario1-single-leaf-single-line-parent-expected.xml",
  ].freeze

  XML_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000, "10 MB" => 10_000_000 }.freeze
  JSON_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000, "10 MB" => 10_000_000 }.freeze
  YAML_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000 }.freeze
  COMPARE_SIZES = { "100 KB" => 100_000, "1 MB" => 1_000_000 }.freeze
  STREAM_BYTES = 1_000_000_000
  XML_ITEM_TEMPLATE = '<item id="%d" kind="alpha"><name>value %d</name>' \
                      "<value>%d</value><flag>true</flag></item>"

  OPERATIONS = {
    c14n: "XML C14N 1.1",
    digest: "canonical SHA-256 digest",
    digest_stream: "streaming canonical digest",
    json: "JSON canonical form (RFC 8785)",
    yaml: "YAML canonical form",
    compare: "comparison",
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
    compare: ["canon DOM", "canon semantic", "xmldiff (Python)"],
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
                   "its tree. The 1 GB row is a single timed pass of the " \
                   "streaming lane only — the in-memory lanes' trees need " \
                   "gigabytes of memory, which is the row's point.",
    json: "canon and jcs implement RFC 8785 (JCS: keys sorted by UTF-16 " \
          "code units, ECMA-262 numbers). canonicaljson is the nearest " \
          "Python reference (code-point key order), not byte-identical " \
          "to JCS.",
    yaml: "The Ruby field has no canonical YAML: Psych load + dump is " \
          "the raw engine baseline, not a canonicalizer.",
    compare: "Identical, similar (1 in 500 values changed) and different " \
             "(1 in 20 values changed) pairs. canon DOM is the default " \
             "positional comparator, canon semantic the signature-based " \
             "tree diff (experimental). canon semantic and xmldiff are " \
             "quadratic by design: measured at the fixture and 100 KB, " \
             "omitted at 1 MB (the semantic lane's similarity-group scan " \
             "runs in seconds there; xmldiff exceeds minutes); the DOM " \
             "comparator is the large-document lane.",
  }.freeze

  # Stated when canon trails on a row (W3.2: canon leads or the page
  # states why).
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
                   "1 GB only the streaming lane runs.",
    json: "canon's JCS lane parses and refuses duplicate keys in the " \
          "yeptris C engine; the canonical writer is a pure-Ruby walk " \
          "(UTF-16 key sort, ECMA-262 number formatting). The Python " \
          "references parse with CPython's C json module and emit " \
          "through compiled code — the remaining gap is the " \
          "interpreter's emit pass.",
    yaml: "canon adds the sorted-key canonical pass over the same Psych " \
          "engine; on large documents the pass is the cost.",
    compare: "identical pairs short-circuit in every engine (the gap is " \
             "parse overhead); on changed pairs the DOM comparator is O(n) " \
             "and the semantic tree diff and xmldiff are quadratic " \
             "signature/edit matching (experimental lane — the DOM " \
             "comparator is the product lane).",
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

  def initialize(run_time: 1.0, warmup: 0.2)
    @run_time = run_time
    @warmup = warmup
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
    new.render_adoc(result)
  end

  def render_adoc(result)
    lines = []
    lines << "= SOTA board: canon against the field (W3.2)"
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
    lines.concat(commands)
    "#{lines.join("\n").rstrip}\n"
  end

  private

  # --- result assembly ----------------------------------------------------

  def build_result
    Dir.mktmpdir("canon-sota") do |dir|
      docs = {
        "xml" => xml_documents(dir),
        "stream" => stream_documents(dir),
        "json" => json_documents(dir),
        "yaml" => yaml_documents(dir),
        "compare" => compare_documents(dir),
      }
      {
        "generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "machine" => machine_info,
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
          compare_table(docs["compare"]),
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
      unless doc[:quadratic]
        row["canon semantic"] = ruby_ips do
          Canon::Comparison.equivalent?(left, right, diff_algorithm: :semantic)
        end
        row["xmldiff (Python)"] = python_ips(xmldiff_script, doc[:left], doc[:right])
      end
      row
    end
    table(OPERATIONS[:compare], :compare, rows,
          headline: "canon DOM", competitors: ["xmldiff (Python)"])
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
    [entry("1 GB", path)]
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
    %w[moxml leptris yeptris psych].each_with_object({}) do |name, map|
      spec = Gem.loaded_specs[name]
      map[name] = spec.version.to_s if spec
    end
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
      "jcs" => python_module_version("jcs"),
      "canonicaljson" => python_module_version("canonicaljson"),
    }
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

  def adoc_table(table)
    lanes = table["lanes"]
    lines = [
      "== #{table['operation']}",
      "",
      table["notes"],
      "",
      "[cols=\"2#{',1' * lanes.length},1\"]",
      "|===",
      "| Document | #{lanes.join(' | ')} | #{table['headline']} vs best competitor",
      "",
      *table["rows"].map { |row| adoc_row(row, table) },
      "|===",
      "",
      *table["rows"].filter_map { |row| adoc_verdict(row, table) },
    ]
    lines.push("", table["why"]) if trailing?(table)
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
      "warm-up); Python lanes run in their own process and time themselves",
      "(perf_counter, 1 s); xmllint is invoked per document and its wall",
      "clock includes process startup, reported separately.",
      "",
    ]
  end
end
