# frozen_string_literal: true

require "stringio"
require "yaml"
require "canon"
require "canon/comparison"
require "canon/digest"
require "canon/json/jcs"

# The CI performance regression gate (moxml/canon#484): a tolerant,
# noise-robust threshold check over representative canon lanes.
#
# Each lane's per-call CPU time is divided by an in-run pure-Ruby
# calibration loop's CPU time, giving a RELATIVE COST that cancels
# host speed and background load (CLOCK_PROCESS_CPUTIME_ID is
# unaffected by other tenants on a shared host). The median ratio over
# SAMPLES samples is compared with the committed reference in
# spec/support/benchmark_gate.yml times the gate tolerance. A lane
# whose ratio exceeds reference x tolerance fails the gate; a lane
# whose optional engine is absent (teptris for TOML) is skipped, not
# failed.
#
# This complements the allocation budgets (spec/canon/
# allocation_budgets_spec.rb), which gate exact object counts on the
# reference lane; this gate catches time regressions (lost native
# fast path, algorithmic complexity, extra copies).
#
# `rake performance:gate` runs the gate; re-baseline after an
# intentional change with
# `CANON_BENCH_GATE_UPDATE=1 bundle exec rake performance:gate`.
class BenchmarkGate
  THRESHOLDS = "spec/support/benchmark_gate.yml"
  DEFAULT_TOLERANCE = 4.0
  SAMPLES = 7
  CALIBRATION_ITERATIONS = 10_000
  PASSING_STATUSES = %w[ok skipped].freeze
  TABLE_HEADER = "lane                 measured  reference    ceiling  status"

  # Process CPU time is absent on Windows Ruby; the monotonic clock
  # keeps the ratio against the calibration loop meaningful there too.
  # Process CPU time is absent or returns non-advancing/NaN readings on
  # Windows Ruby; the monotonic clock keeps the ratio against the
  # calibration loop meaningful there too.
  PROCESS_CLOCK = if RUBY_PLATFORM.match?(/mswin|mingw/) ||
      !Process.const_defined?(:CLOCK_PROCESS_CPUTIME_ID)
                    Process::CLOCK_MONOTONIC
                  else
                    Process::CLOCK_PROCESS_CPUTIME_ID
                  end

  XML_DOC = '<root a="1" b="2"><child x="10">text</child><child/>' \
            "<tail>z</tail></root>"
  XML_VARIANT = XML_DOC.gsub("><", ">\n<")
  JSON_DOC = '{"b":[1,2,{"c":"d"}],"a":{"x":1,"y":[true,null]},"z":"str"}'
  JSON_VARIANT = '{"z":"str","a":{"y":[true,null],"x":1},"b":[1,2,{"c":"d"}]}'
  YAML_DOC = "b:\n- 1\n- 2\n- c: d\na:\n  x: 1\n  y:\n  - true\n  - ~\nz: str\n"
  HTML_DOC = "<html><head><title>t</title></head><body><p>para</p><br>" \
             "<div id='x'>text</div></body></html>"
  # Non-canonical CBOR: map {b: 2, a: 1} with the entries reversed.
  CBOR_DOC = "\xa2\x61b\x02\x61a\x01".b
  NQUADS = "_:b0 <urn:p:name> \"value 0\" .\n" \
           "_:b0 <urn:p:next> _:b1 .\n" \
           "_:b1 <urn:p:name> \"value 1\" .\n" \
           "_:b1 <urn:p:next> _:b0 .\n"
  JSONLD_DOC = '{"@context":{"@vocab":"https://example.org/","name":"name"},' \
               '"@graph":[{"@id":"urn:a","name":"x"},' \
               '{"@id":"urn:b","name":"y"}]}'
  JSONL_DOC = "{\"b\":1,\"a\":2}\n[3, 2]\n\"x\"\n"
  YAML_STREAM = "a: 1\n---\nb: 2\n---\nc: 3\n"
  TOML_DOC = "b = 2\na = 1\n"
  MERGE_BASE = '{"a":1,"b":2}'
  MERGE_OURS = '{"a":9,"b":2}'
  MERGE_THEIRS = '{"a":1,"b":8}'
  MERGE_XML_BASE = '<r><i xml:id="a">1</i><i xml:id="b">2</i></r>'
  MERGE_XML_OURS = '<r><i xml:id="a">9</i><i xml:id="b">2</i></r>'
  MERGE_XML_THEIRS = '<r><i xml:id="a">1</i><i xml:id="b">8</i></r>'

  def initialize(path = THRESHOLDS)
    @path = path
  end

  # rubocop:disable Naming/PredicateMethod -- the gate command entry
  # point returns its pass/fail verdict for the CLI exit code
  def run
    config = load_config
    tolerance = config.fetch("tolerance", DEFAULT_TOLERANCE).to_f
    references = config.fetch("lanes", {}) || {}
    results = lanes.map do |name, lane|
      measure_lane(name, lane, references[name], tolerance)
    end
    print_report(results, tolerance)
    if update?
      write_config(references, results, tolerance)
      return true
    end

    failed = results.reject { |result| PASSING_STATUSES.include?(result[:status]) }
    puts
    if failed.empty?
      puts "benchmark gate: PASS (#{results.length} lanes, tolerance #{tolerance}x)"
      true
    else
      puts "benchmark gate: FAIL (#{failed.length} of #{results.length} lanes)"
      failed.each do |result|
        puts "  #{result[:name]}: #{result[:note]}"
      end
      false
    end
  end
  # rubocop:enable Naming/PredicateMethod

  def lanes
    {
      "format_xml" => { reps: 20, call: -> { Canon.format_xml(XML_DOC) } },
      "format_json" => { reps: 100, call: -> { Canon.format_json(JSON_DOC) } },
      "format_yaml" => { reps: 20, call: -> { Canon.format_yaml(YAML_DOC) } },
      "format_html" => { reps: 10, call: -> { Canon.format_html(HTML_DOC) } },
      "c14n_small" => {
        reps: 100,
        call: -> { Canon::Xml::C14n.canonicalize(XML_DOC) },
      },
      "semantic_xml" => {
        reps: 10,
        call: lambda do
          Canon::Comparison.equivalent?(XML_DOC, XML_VARIANT, format: :xml,
                                                              diff_algorithm: :semantic)
        end,
      },
      "equiv_xml" => {
        reps: 10,
        call: lambda do
          Canon::Comparison.equivalent?(XML_DOC, XML_VARIANT, format: :xml)
        end,
      },
      "equiv_json" => {
        reps: 30,
        call: lambda do
          Canon::Comparison.equivalent?(JSON_DOC, JSON_VARIANT, format: :json)
        end,
      },
      "jcs" => {
        reps: 200,
        call: -> { Canon::Json::JCS.canonicalize(JSON_DOC) },
      },
      "cbor" => {
        reps: 200,
        call: -> { Canon::Cbor.canonical_form(CBOR_DOC) },
      },
      "rdfc" => {
        reps: 8,
        call: -> { Canon::Rdfc.canonicalize(NQUADS) },
      },
      "jsonld" => {
        reps: 10,
        call: -> { Canon::Jsonld.canonical_rdf(JSONLD_DOC) },
      },
      "merge_json" => {
        reps: 20,
        call: -> { Canon.merge(MERGE_BASE, MERGE_OURS, MERGE_THEIRS, format: :json) },
      },
      "merge_xml" => {
        reps: 1,
        call: lambda do
          Canon.merge(MERGE_XML_BASE, MERGE_XML_OURS, MERGE_XML_THEIRS,
                      format: :xml)
        end,
      },
      "multidoc_yaml" => {
        reps: 20,
        call: -> { Canon::Multidoc::Yaml.canonical_form(YAML_STREAM) },
      },
      "jsonl" => {
        reps: 200,
        call: -> { Canon::Multidoc::Jsonl.canonical_form(JSONL_DOC) },
      },
      "digest_stream_xml" => {
        reps: 100,
        call: -> { Canon::Digest.digest_io(StringIO.new(XML_DOC), :xml) },
      },
      "toml" => {
        reps: 60,
        optional: -> { Canon::Toml.available? },
        call: -> { Canon::Toml.canonical_form(TOML_DOC) },
      },
    }
  end

  private

  def update?
    !ENV["CANON_BENCH_GATE_UPDATE"].to_s.empty?
  end

  def load_config
    return { "lanes" => {} } unless File.exist?(@path)

    YAML.safe_load_file(@path) || {}
  end

  def measure_lane(name, lane, reference, tolerance)
    if lane[:optional] && !lane[:optional].call
      return { name: name, status: "skipped", reference: reference,
               note: "optional engine not available in this bundle" }
    end

    measured = measure(lane)
    if reference.nil?
      return { name: name, measured: measured, status: "missing",
               note: "no committed reference — run " \
                     "CANON_BENCH_GATE_UPDATE=1 bundle exec rake performance:gate" }
    end

    ceiling = reference.to_f * tolerance
    status = measured <= ceiling ? "ok" : "REGRESSED"
    note = if status == "ok"
             nil
           else
             "#{format('%.4f', measured)} > ceiling " \
               "#{format('%.4f', ceiling)} (reference " \
               "#{format('%.4f', reference)} × #{tolerance})"
           end
    { name: name, measured: measured, reference: reference.to_f,
      ceiling: ceiling, status: status, note: note }
  end

  # Median relative cost over SAMPLES samples: the lane's per-call CPU
  # time divided by the calibration loop's CPU time measured in the
  # same sample, so host speed and clock scaling cancel and other
  # tenants on a shared host do not count against the lane.
  def measure(lane)
    lane[:call].call # warmup: lazy loads and per-process caches are not
    ratios = Array.new(SAMPLES) do
      calibration_time = elapsed { calibration }
      lane_time = elapsed { lane[:reps].times { lane[:call].call } } / lane[:reps]
      lane_time / calibration_time
    end
    ratios.sort[SAMPLES / 2]
  end

  def elapsed
    start = Process.clock_gettime(PROCESS_CLOCK)
    yield
    Process.clock_gettime(PROCESS_CLOCK) - start
  end

  def calibration
    acc = 0
    CALIBRATION_ITERATIONS.times do |i|
      acc += ((i * 7) % 13) + (i & 3)
    end
    acc
  end

  def print_report(results, tolerance)
    puts "benchmark gate — Ruby #{RUBY_VERSION} (#{RUBY_PLATFORM}), " \
         "load #{load_average}"
    engines = %w[moxml leptris yeptris teptris].filter_map do |name|
      spec = Gem.loaded_specs[name]
      "#{name} #{spec.version}" if spec
    end
    puts "engines: #{engines.join(', ')}"
    puts "tolerance: #{tolerance}x, samples: #{SAMPLES}, " \
         "calibration iterations: #{CALIBRATION_ITERATIONS}"
    puts
    puts TABLE_HEADER
    results.each do |result|
      values = if result[:status] == "skipped"
                 { measured: "n/a", reference: fmt(result[:reference]),
                   ceiling: "—", status: "skipped" }
               else
                 { measured: fmt(result[:measured]),
                   reference: fmt(result[:reference]),
                   ceiling: fmt(result[:ceiling]), status: result[:status] }
               end
      puts format("%<lane>-18s %<measured>10s %<reference>10s " \
                  "%<ceiling>10s  %<status>s", lane: result[:name], **values)
    end
  end

  def fmt(value)
    value ? format("%.4f", value) : "—"
  end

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

  def write_config(references, results, tolerance)
    measured = results.filter_map do |result|
      next unless result[:measured]

      [result[:name], result[:measured]]
    end.to_h
    merged = references.merge(measured).sort.to_h
    lines = [
      "# Benchmark regression gate thresholds (scripts/benchmark_gate.rb).",
      "#",
      "# Each value is the lane's reference RELATIVE COST: per-call time",
      "# divided by the in-run calibration loop's time. The gate compares",
      "# the median of #{SAMPLES} samples against reference x tolerance. Both",
      "# times are CPU time (CLOCK_PROCESS_CPUTIME_ID), so a loaded shared",
      "# runner does not trip it while a real regression (lost native fast",
      "# path, extra copies, algorithmic complexity) does.",
      "#",
      "# Re-baseline after an intentional change with:",
      "#   CANON_BENCH_GATE_UPDATE=1 bundle exec rake performance:gate",
      "tolerance: #{tolerance}",
      "lanes:",
      *merged.map { |name, value| "  #{name}: #{format('%.4f', value)}" },
      "",
    ]
    File.write(@path, lines.join("\n"))
    puts
    puts "updated #{@path} (#{merged.length} lanes, tolerance #{tolerance}x)"
  end
end

if $PROGRAM_NAME == __FILE__
  require "fileutils"
  # When invoked as a standalone script from the repo root the default
  # thresholds path is repo-relative; running from another directory
  # resolves against the repo root.
  gate = BenchmarkGate.new(File.expand_path(
                             "../#{BenchmarkGate::THRESHOLDS}", __dir__
                           ))
  exit(gate.run ? 0 : 1)
end
