# frozen_string_literal: true

require "fileutils"
require "yaml"
require_relative "fuzz/harness"

module CanonFuzz
  # CLI/rake entry point for the canon-level differential fuzz harness
  # (moxml/canon#435). Environment:
  #   CANON_FUZZ_SEED         integer seed (default 20261230)
  #   CANON_FUZZ_ITERATIONS   cases per format/property (default 50)
  #   CANON_FUZZ_CASE         run a single generated case index
  #   CANON_FUZZ_PROPERTIES   comma list of properties to run
  #   CANON_FUZZ_REPORT       YAML report path; failures also written
  #                           under <dir>/fuzz-failures/
  module Runner
    DEFAULT_SEED = 20_261_230
    DEFAULT_ITERATIONS = 50

    module_function

    def run_from_env(env = ENV)
      seed = parse_seed(env["CANON_FUZZ_SEED"])
      case_index = env["CANON_FUZZ_CASE"]
      iterations =
        if case_index.nil? || case_index.empty?
          parse_iterations(env["CANON_FUZZ_ITERATIONS"])
        else
          1
        end
      properties = env["CANON_FUZZ_PROPERTIES"]
      report_path = env["CANON_FUZZ_REPORT"]
      result = Harness.new(
        seed: seed, iterations: iterations, case_index: case_index,
        properties: properties
      ).run
      unless report_path.nil? || report_path.empty?
        write_report(result, report_path)
        write_failure_files(result, report_path)
      end
      print_result(result)
      result
    end

    def parse_seed(value)
      return DEFAULT_SEED if value.nil? || value.empty?

      Integer(value, 10)
    rescue ArgumentError
      raise ArgumentError,
            "CANON_FUZZ_SEED must be an integer, got #{value.inspect}"
    end

    def parse_iterations(value)
      return DEFAULT_ITERATIONS if value.nil? || value.empty?

      iterations = Integer(value, 10)
      unless iterations.positive?
        raise ArgumentError,
              "CANON_FUZZ_ITERATIONS must be a positive integer, got #{value.inspect}"
      end
      iterations
    rescue ArgumentError
      raise ArgumentError,
            "CANON_FUZZ_ITERATIONS must be a positive integer, got #{value.inspect}"
    end

    def write_report(result, report_path)
      FileUtils.mkdir_p(File.dirname(report_path))
      File.write(report_path, YAML.dump(stringify(result)))
    end

    def write_failure_files(result, report_path)
      return if result[:failures].empty?

      dir = File.join(File.dirname(report_path), "fuzz-failures")
      FileUtils.mkdir_p(dir)
      result[:failures].each_with_index do |failure, position|
        name = "#{failure[:property]}-#{failure[:format]}-" \
               "#{failure[:seed]}-#{failure[:index]}-#{position}." \
               "#{failure[:format]}"
        File.write(File.join(dir, name), failure[:input].to_s)
      end
    end

    def stringify(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, entry), out|
          out[key.to_s] = stringify(entry)
        end
      when Array then value.map { |entry| stringify(entry) }
      when Symbol then value.to_s
      else value
      end
    end

    def print_result(result)
      puts "canon differential fuzz: seed=#{result[:seed]} " \
           "iterations=#{result[:iterations]} " \
           "case=#{result[:case_index] || 'all'}"
      result[:properties].each do |key, stats|
        if stats[:skipped]
          puts "  #{key}: SKIPPED (#{stats[:skipped]})"
          next
        end
        ledger = stats[:ledgered]
        ledger_text =
          if ledger.empty?
            ""
          else
            entries = ledger.map { |name, count| "#{name}:#{count}" }
            ", ledgered=#{entries.join(' ')}"
          end
        puts "  #{key}: cases=#{stats[:cases]} passed=#{stats[:passed]} " \
             "rejected=#{stats[:rejected]}#{ledger_text} " \
             "failed=#{stats[:failed]}"
      end
      unless result[:failures].empty?
        puts ""
        puts Harness.describe_failures(result)
      end
      puts(result[:failures].empty? ? "OK" : "FAILED (#{result[:failures].length})")
    end
  end
end

if $PROGRAM_NAME == __FILE__
  exit(CanonFuzz::Runner.run_from_env[:failures].empty? ? 0 : 1)
end
