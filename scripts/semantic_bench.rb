#!/usr/bin/env ruby
# frozen_string_literal: true

# Semantic tree diff scalability benchmark (moxml/canon#450).
#
# Times the semantic comparison lane (`diff_algorithm: :semantic`) on
# generated XML document pairs at 100 KB and 1 MB — the same documents
# and mutations the SOTA/field board's compare table uses — for both
# the pure-Ruby matcher (`native: false`) and the native canon-rs fast
# path (`native: :auto`), boolean and verbose:
#
#   $ bundle exec ruby scripts/semantic_bench.rb
#   $ bundle exec ruby scripts/semantic_bench.rb 10000 100000 1000000
#   $ bundle exec ruby scripts/semantic_bench.rb --repeats 3
#
# The default node-count guard is 10,000 tree nodes (moxml/canon#449);
# a 1 MB document of the generated shape has ~85,000 nodes, so the
# script raises CANON_MAX_NODE_COUNT unless the caller already set it.
# Raise or lower it the same way in application code when comparing
# megabyte-scale documents.
#
# The machine this runs on may be shared: the script reports the load
# average alongside the timings, and every measurement is the best of
# `--repeats` timed calls (the fastest run is the least contended one).
require "etc"

ENV["CANON_MAX_NODE_COUNT"] ||= "2000000"

require "canon"

# Generated documents and mutations mirror scripts/competitor_bench.rb
# so the numbers line up with the compare table on the field board.
class SemanticBench
  XML_ITEM_TEMPLATE = '<item id="%d" kind="alpha"><name>value %d</name>' \
                      "<value>%d</value><flag>true</flag></item>"

  SIZES = {
    "10 KB" => 10_000,
    "100 KB" => 100_000,
    "1 MB" => 1_000_000,
  }.freeze

  DEFAULT_SIZES = ["100 KB", "1 MB"].freeze
  DEFAULT_REPEATS = 2
  MUTATIONS = {
    "similar" => 500,
    "different" => 20,
  }.freeze

  def initialize(sizes:, repeats:)
    @sizes = sizes
    @repeats = repeats
  end

  def run
    $stdout.sync = true
    puts "semantic diff scalability benchmark (moxml/canon#450)"
    puts "ruby #{RUBY_VERSION} on #{RUBY_PLATFORM}; native canon-rs: " \
         "#{native_status}"
    puts "cpu_count=#{Etc.nprocessors} #{load_average} " \
         "repeats=#{@repeats}"
    puts "cell: wall/cpu seconds per comparison (best of #{@repeats}); " \
         "identical boolean pairs short-circuit before the algorithm"
    puts

    @sizes.each { |name, bytes| row_for(name, bytes) }
  end

  private

  def native_status
    require "canon/native"
    return "unavailable (pure-Ruby lane only)" unless Canon::Native.available?

    "available (engine #{Canon::Native.version})"
  rescue StandardError, LoadError => e
    "unavailable (#{e.class})"
  end

  def load_average
    case RUBY_PLATFORM
    when /darwin/
      `sysctl -n vm.loadavg 2>/dev/null`.strip
    when /linux/
      "loadavg #{File.read('/proc/loadavg').split.first(3).join(' ')}"
    else
      ""
    end
  end

  def row_for(name, bytes)
    base = xml_document(bytes)
    pairs = { "identical" => [base, base] }
    MUTATIONS.each do |kind, every|
      changed = mutate_xml(base, every: every, name: kind) do |value|
        value + 1
      end
      pairs[kind] = [base, changed]
    end

    puts "#{name}: #{bytes} bytes (#{base.bytesize} generated), " \
         "#{base.scan('<item').size} items"
    pairs.each do |kind, (left, right)|
      pure_boolean = timed do
        Canon::Comparison.equivalent?(left, right,
                                      diff_algorithm: :semantic,
                                      native: false)
      end
      native_boolean = timed do
        Canon::Comparison.equivalent?(left, right,
                                      diff_algorithm: :semantic)
      end
      pure_verbose = timed do
        Canon::Comparison.equivalent?(left, right, verbose: true,
                                                   diff_algorithm: :semantic,
                                                   native: false)
      end
      native_verbose = timed do
        Canon::Comparison.equivalent?(left, right, verbose: true,
                                                   diff_algorithm: :semantic)
      end
      puts "  #{kind.ljust(9)} " \
           "pure bool #{format_cell(pure_boolean)}  " \
           "native bool #{format_cell(native_boolean)}  " \
           "pure verbose #{format_cell(pure_verbose)}  " \
           "native verbose #{format_cell(native_verbose)}"
    end
    puts
  end

  # Best of `@repeats` timed calls: the wall clock and process CPU time
  # (seconds) of the least contended run.
  def timed
    times = Array.new(@repeats) do
      wall0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      cpu0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
      yield
      {
        wall: Process.clock_gettime(Process::CLOCK_MONOTONIC) - wall0,
        cpu: Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu0,
      }
    end
    times.min_by { |time| time[:wall] }
  end

  def format_cell(time)
    format("%<wall>.2fs/%<cpu>.2fs", wall: time[:wall], cpu: time[:cpu])
  end

  def xml_document(target_bytes)
    count = [target_bytes / 82, 1].max
    buffer = +"<root>"
    count.times { |i| buffer << format(XML_ITEM_TEMPLATE, i, i, i * 7) }
    buffer << "</root>"
    buffer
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
end

if $PROGRAM_NAME == __FILE__
  repeats = SemanticBench::DEFAULT_REPEATS
  size_names = []
  args = ARGV.dup
  until args.empty?
    arg = args.shift
    case arg
    when "--repeats"
      repeats = Integer(args.shift)
    when "--help", "-h"
      puts "usage: ruby scripts/semantic_bench.rb [--repeats N] [SIZE ...]"
      puts "sizes: #{SemanticBench::SIZES.keys.join(', ')}"
      exit 0
    else
      size_names << arg
    end
  end

  sizes = if size_names.empty?
            SemanticBench::SIZES.slice(*SemanticBench::DEFAULT_SIZES)
          else
            size_names.to_h do |name|
              bytes = SemanticBench::SIZES.fetch(name) do
                abort "unknown size: #{name} " \
                      "(known: #{SemanticBench::SIZES.keys.join(', ')})"
              end
              [name, bytes]
            end
          end

  SemanticBench.new(sizes: sizes, repeats: repeats).run
end
