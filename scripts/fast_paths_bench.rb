# frozen_string_literal: true

require "tmpdir"
require "canon"
require "canon/comparison"
require "canon/digest"
require "canon/json/jcs"

# Micro-benchmark for the canon-rs native fast paths (moxml/canon#482):
# every row times the pure-Ruby lane (`native: false`) against the
# native lane (`native: true`) on the same generated document, checks
# that both lanes return the same result, and prints the speedup.
# Timings are process CPU seconds (`CLOCK_PROCESS_CPUTIME_ID`), so a
# busy shared host slows the wall clock without skewing the ratio.
#
#   bundle exec rake performance:fast_paths
#
# Documents follow scripts/competitor_bench.rb: 82-byte XML items, a
# 42-byte JSON item object, and a 1-in-500 changed XML pair.
class FastPathsBench
  RUN_TIME = 0.5
  XML_ITEM_TEMPLATE = '<item id="%d" kind="alpha"><name>value %d</name>' \
                      "<value>%d</value><flag>true</flag></item>"
  JSON_ITEM_TEMPLATE = '{"id":%d,"name":"alpha","value":%d,"flag":true}'

  attr_reader :rows

  def run
    require_native!
    @rows = []
    Dir.mktmpdir("canon-fastpaths") do |dir|
      json_rows
      stream_rows(dir)
      semantic_rows
    end
    print_report
    @rows
  end

  private

  def require_native!
    return if Canon::Native.available?

    abort "Canon::Native extension is not built " \
          "(run: bundle exec rake native:build)"
  end

  def json_rows
    { "100 KB" => 100_000, "1 MB" => 1_000_000 }.each do |name, bytes|
      json = json_document(bytes)
      measure_row("JCS canonicalize (#{name})") do |native|
        Canon::Json::JCS.canonicalize(json, native: native)
      end
    end
  end

  def stream_rows(dir)
    path = File.join(dir, "doc-10mb.xml")
    File.write(path, xml_document(10_000_000))
    measure_row("streaming digest 10 MB XML (digest_file)") do |native|
      Canon::Digest.digest_file(path, :xml, native: native)
    end
  end

  def semantic_rows
    { "100 KB" => 100_000, "1 MB" => 1_000_000 }.each do |name, bytes|
      left = xml_document(bytes)
      right = mutate_xml(left)
      measure_row("semantic diff (#{name}, 1 in 500 changed)") do |native|
        Canon::Comparison.equivalent?(
          left, right, format: :xml, diff_algorithm: :semantic,
                       native: native
        )
      end
    end
  end

  def measure_row(label)
    pure_result = yield(false)
    native_result = yield(true)
    raise "parity failure: #{label}" unless pure_result == native_result

    pure = iterations_per_second { yield(false) }
    native = iterations_per_second { yield(true) }
    @rows << {
      label: label,
      pure: pure,
      native: native,
      speedup: pure.zero? ? nil : native / pure,
    }
  end

  # Iterations per CPU second over at least RUN_TIME CPU seconds (a
  # single slow call is its own sample).
  def iterations_per_second
    iterations = 0
    started = cpu_time
    loop do
      yield
      iterations += 1
      elapsed = cpu_time - started
      return iterations / elapsed if elapsed >= RUN_TIME
    end
  end

  def cpu_time
    Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  rescue NameError, Errno::ENOSYS
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def print_report
    puts
    puts "canon-rs native fast paths: pure-Ruby lane vs native lane " \
         "(moxml/canon#482)"
    puts "Ruby #{RUBY_VERSION}; XML engine: #{Canon::XmlBackend.active}; " \
         "YAML backend: #{Canon::YamlBackend.active}; " \
         "Canon::Native #{Canon::Native.version}"
    puts "Timings: process CPU seconds (CLOCK_PROCESS_CPUTIME_ID)."
    puts
    puts "| Benchmark | pure-Ruby (ips) | native (ips) | speedup |"
    puts "|---|---|---|---|"
    @rows.each do |row|
      puts format("| %<label>s | %<pure>.1f | %<native>.1f | %<speedup>.2fx |",
                  label: row[:label], pure: row[:pure], native: row[:native],
                  speedup: row[:speedup])
    end
    puts
  end

  def xml_document(target_bytes)
    count = [target_bytes / 82, 1].max
    buffer = +"<root>"
    count.times { |i| buffer << format(XML_ITEM_TEMPLATE, i, i, i * 7) }
    buffer << "</root>"
    buffer
  end

  def mutate_xml(source)
    counter = 0
    source.gsub(/<name>value (\d+)<\/name>/) do |match|
      counter += 1
      (counter % 500).zero? ? "<name>changed #{counter + 1}</name>" : match
    end
  end

  def json_document(target_bytes)
    count = [target_bytes / 42, 1].max
    items = Array.new(count) { |i| format(JSON_ITEM_TEMPLATE, i, i * 7) }
    %({"items":[#{items.join(',')}]})
  end
end
