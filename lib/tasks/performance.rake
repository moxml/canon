# frozen_string_literal: true

require_relative "benchmark_runner"
require_relative "performance_comparator"

desc "Run performance benchmarks"
namespace :performance do
  desc "Compare performance of current branch against base branch (default: main)"
  task :compare do
    PerformanceComparator.new.run
  end

  desc "Run benchmarks on current branch only (for development)"
  task :run do
    runner = BenchmarkRunner.new(run_time: 5)
    runner.run_benchmarks
  end

  desc "Quick benchmark run (faster, less accurate)"
  task :quick do
    runner = BenchmarkRunner.new(run_time: 2, warmup: 1, items: 20)
    runner.run_benchmarks
  end

  desc "Benchmark canon against the field on the same documents (field board)"
  task :competitors do
    require_relative "../../scripts/competitor_bench"
    bench = CompetitorBench.new
    bench.print_report(bench.run)
  end

  desc "Benchmark the canon-rs native fast paths against the pure-Ruby lanes (moxml/canon#482)"
  task :fast_paths do
    require_relative "../../scripts/fast_paths_bench"
    FastPathsBench.new.run
  end

  desc "Run the benchmark regression gate (relative-cost thresholds, moxml/canon#484)"
  task :gate do
    require_relative "../../scripts/benchmark_gate"
    gate = BenchmarkGate.new(File.expand_path(
                               "../../#{BenchmarkGate::THRESHOLDS}", __dir__
                             ))
    abort "benchmark gate failed" unless gate.run
  end

  desc "Regenerate the field board page (docs/_references/field-board.adoc)"
  task :board do
    require "fileutils"
    require_relative "../../scripts/competitor_bench"
    bench = CompetitorBench.new
    result = bench.run
    bench.print_report(result)
    FileUtils.mkdir_p(File.dirname(CompetitorBench::REPORT_PATH))
    File.write(CompetitorBench::REPORT_PATH,
               Canon::YamlParsing.dump(result))
    File.write(CompetitorBench::OUTPUT, CompetitorBench.render_adoc(result))
    puts "wrote #{CompetitorBench::OUTPUT}"
  end
end
