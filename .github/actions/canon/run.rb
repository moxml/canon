#!/usr/bin/env ruby
# frozen_string_literal: true

# Runner for the canon composite GitHub Action (moxml/canon#483).
#
# The composite action maps its inputs to CANON_ACTION_* environment
# variables (never interpolating them into shell text) and runs this
# script with Ruby. The script invokes the canon CLI, builds the text,
# JSON or SARIF report, writes it to report-path and sets the GitHub
# Actions outputs (result, exit-code, report-path, sarif-path).
#
# Set CANON_BIN to run a canon executable other than the `canon` on PATH.

require "fileutils"
require "json"
require "open3"
require "canon/version"

module CanonAction
  COMMANDS = %w[diff merge digest].freeze
  OUTPUT_FORMATS = %w[text json sarif].freeze

  SARIF_SCHEMA = "https://json.schemastore.org/sarif-2.1.0.json"
  SARIF_VERSION = "2.1.0"
  TOOL_URI = "https://github.com/moxml/canon"

  # Raised for invalid action inputs or a missing canon executable.
  class InputError < StandardError; end

  # The outcome of one canon invocation, independent of the report format.
  Outcome = Struct.new(
    :command, :result, :exit_status, :text, :data, :message, :error,
    keyword_init: true
  ) do
    def error?
      result == "error"
    end
  end

  class << self
    def main
      exit Runner.new(ENV).run
    rescue InputError => e
      warn "canon-action: #{e.message}"
      exit 2
    end
  end

  # Runs one canon operation, then writes the report, outputs, summary
  # and annotations.
  class Runner
    def initialize(env)
      @env = env
      @command = presence(env["CANON_ACTION_COMMAND"]) || "diff"
      @output_format = presence(env["CANON_ACTION_OUTPUT_FORMAT"]) || "text"
      @exit_code = parse_boolean(presence(env["CANON_ACTION_EXIT_CODE"]) || "true",
                                 "exit-code")
      @format = presence(env["CANON_ACTION_FORMAT"])
      @profile = presence(env["CANON_ACTION_PROFILE"])
      @algorithm = presence(env["CANON_ACTION_ALGORITHM"])
      @base = presence(env["CANON_ACTION_BASE"])
      @ours = presence(env["CANON_ACTION_OURS"])
      @theirs = presence(env["CANON_ACTION_THEIRS"])
      @paths = presence(env["CANON_ACTION_PATHS"])
      @report_path = presence(env["CANON_ACTION_REPORT_PATH"])
      @cli_bin = presence(env["CANON_BIN"]) || "canon"
    end

    def run
      validate_options!
      outcome = execute
      write_report(outcome)
      write_outputs(outcome)
      write_summary(outcome)
      puts outcome.text if @output_format == "text" && !outcome.text.empty?
      annotate(outcome)
      @exit_code ? outcome.exit_status : 0
    end

    private

    def validate_options!
      unless COMMANDS.include?(@command)
        raise InputError,
              "command must be one of: #{COMMANDS.join(', ')} (got #{@command.inspect})"
      end
      unless OUTPUT_FORMATS.include?(@output_format)
        raise InputError,
              "output-format must be one of: #{OUTPUT_FORMATS.join(', ')} " \
              "(got #{@output_format.inspect})"
      end

      validate_inputs!
    end

    def validate_inputs!
      case @command
      when "diff"
        return if @base && @ours

        raise InputError, "diff requires the 'base' (expected) and 'ours' (actual) inputs"
      when "merge"
        return if @base && @ours && @theirs

        raise InputError,
              "merge requires the 'base', 'ours' and 'theirs' inputs"
      when "digest"
        return if @paths

        raise InputError, "digest requires the 'paths' input"
      end
    end

    def execute
      case @command
      when "diff" then execute_diff
      when "merge" then execute_merge
      when "digest" then execute_digest
      end
    end

    # -- diff ---------------------------------------------------------------

    def execute_diff
      run = run_cli(diff_args)
      data = diff_data(run)
      if run[:status].zero?
        data["equivalent"] = true
        Outcome.new(
          command: "diff", result: "equivalent", exit_status: 0,
          text: run[:stdout], data: data,
          message: "Documents are semantically equivalent (#{@base} vs #{@ours})",
          error: nil
        )
      elsif run[:status] == 1 && run[:stderr].strip.empty?
        data["equivalent"] = false
        Outcome.new(
          command: "diff", result: "different", exit_status: 1,
          text: run[:stdout], data: data,
          message: "Documents are not semantically equivalent (#{@base} vs #{@ours})",
          error: nil
        )
      else
        error_outcome("diff", run, data)
      end
    end

    def diff_args
      args = ["diff", "--no-color"]
      args += ["--format", @format] if @format
      args += ["--match-profile", @profile] if @profile
      args += ["--diff-algorithm", @algorithm] if @algorithm
      args + [@base, @ours]
    end

    def diff_data(run)
      {
        "base" => @base,
        "ours" => @ours,
        "format" => @format,
        "profile" => @profile,
        "algorithm" => @algorithm,
        "equivalent" => nil,
        "output" => run[:stdout],
      }
    end

    # -- merge --------------------------------------------------------------

    def execute_merge
      machine = @output_format != "text"
      run = run_cli(merge_args(machine))
      if machine
        machine_merge_outcome(run)
      else
        text_merge_outcome(run)
      end
    end

    def merge_args(machine)
      args = ["merge", "--base", @base, "--ours", @ours, "--theirs", @theirs]
      args += ["--conflict-style", "json"] if machine
      args += ["--format", @format] if @format
      args
    end

    def text_merge_outcome(run)
      if run[:status].zero?
        Outcome.new(
          command: "merge", result: "clean", exit_status: 0,
          text: run[:stdout],
          data: text_merge_data(true, run[:stdout], 0),
          message: "Merge is clean", error: nil
        )
      elsif run[:status] == 1 && run[:stderr].include?("Conflict at")
        Outcome.new(
          command: "merge", result: "conflicted", exit_status: 1,
          text: run[:stdout] + run[:stderr],
          data: text_merge_data(false, run[:stdout],
                                run[:stderr].scan("Conflict at").length),
          message: "Merge has conflicts", error: nil
        )
      else
        error_outcome("merge", run, blank_merge_data)
      end
    end

    def text_merge_data(clean, stdout, conflict_count)
      {
        "clean" => clean,
        "merged" => stdout.chomp,
        "conflicts" => nil,
        "conflict_count" => conflict_count,
      }
    end

    def machine_merge_outcome(run)
      report = parse_json_output(run[:stdout])
      unless report.is_a?(Hash) && report.key?("clean")
        return error_outcome("merge", run, blank_merge_data)
      end

      clean = report["clean"] == true
      conflicts = report["conflicts"] || []
      Outcome.new(
        command: "merge",
        result: clean ? "clean" : "conflicted",
        exit_status: run[:status],
        text: "",
        data: { "clean" => clean, "merged" => report["merged"],
                "conflicts" => conflicts },
        message: merge_message(clean, conflicts),
        error: nil,
      )
    end

    def merge_message(clean, conflicts)
      return "Merge is clean" if clean

      "Merge has #{conflicts.length} conflict(s) (#{@ours})"
    end

    def blank_merge_data
      { "clean" => nil, "merged" => nil, "conflicts" => nil }
    end

    # -- digest -------------------------------------------------------------

    def execute_digest
      machine = @output_format != "text"
      texts = []
      results = []
      error = nil

      @paths.split.each do |path|
        run = run_cli(digest_args(path, machine))
        if run[:status].nonzero?
          error = error_message(run)
          break
        end
        if machine
          parsed = parse_json_output(run[:stdout])
          if parsed.nil?
            error = "canon digest returned invalid JSON for #{path}"
            break
          end
          results << parsed
        else
          texts << run[:stdout]
        end
      end

      digest_outcome(machine, texts, results, error)
    end

    def digest_args(path, machine)
      args = ["digest"]
      args << "--json" if machine
      args += ["--format", @format] if @format
      args += ["--algorithm", @algorithm] if @algorithm
      args << path
      args
    end

    def digest_outcome(machine, texts, results, error)
      paths = @paths.split
      if error
        Outcome.new(
          command: "digest", result: "error", exit_status: 1,
          text: texts.join, data: { "results" => results, "error" => error },
          message: error, error: error
        )
      else
        Outcome.new(
          command: "digest", result: "ok", exit_status: 0,
          text: machine ? "" : texts.join, data: { "results" => results },
          message: "Computed canonical digests for #{paths.length} path(s)",
          error: nil
        )
      end
    end

    # -- CLI ----------------------------------------------------------------

    def run_cli(args)
      stdout, stderr, status = Open3.capture3(@cli_bin, *args)
      { stdout: stdout, stderr: stderr, status: status.exitstatus || 1 }
    rescue Errno::ENOENT
      raise InputError,
            "canon CLI not found (#{@cli_bin}); install the canon gem or set CANON_BIN"
    end

    def error_outcome(command, run, data)
      message = error_message(run)
      Outcome.new(
        command: command, result: "error",
        exit_status: run[:status].zero? ? 1 : run[:status],
        text: [run[:stdout], run[:stderr]].reject(&:empty?).join,
        data: data.merge("error" => message),
        message: message, error: message
      )
    end

    def error_message(run)
      message = run[:stderr].strip
      message = run[:stdout].strip if message.empty?
      message.empty? ? "canon exited with status #{run[:status]}" : message
    end

    def parse_json_output(text)
      return nil if text.to_s.strip.empty?

      JSON.parse(text)
    rescue JSON::ParserError
      nil
    end

    # -- report -------------------------------------------------------------

    def report_path
      @report_path || "canon-report/report.#{extension}"
    end

    def extension
      { "text" => "txt", "json" => "json", "sarif" => "sarif" }.fetch(@output_format)
    end

    def report_text(outcome)
      case @output_format
      when "text" then outcome.text
      when "json" then "#{JSON.pretty_generate(json_report(outcome))}\n"
      when "sarif" then "#{JSON.pretty_generate(sarif_report(outcome))}\n"
      end
    end

    def write_report(outcome)
      FileUtils.mkdir_p(File.dirname(report_path))
      File.write(report_path, report_text(outcome))
    end

    def json_report(outcome)
      case outcome.command
      when "diff" then diff_json(outcome)
      when "merge" then merge_json(outcome)
      when "digest" then digest_json(outcome)
      end
    end

    def diff_json(outcome)
      {
        "command" => "diff",
        "base" => @base,
        "ours" => @ours,
        "format" => @format,
        "profile" => @profile,
        "algorithm" => @algorithm,
        "equivalent" => outcome.data["equivalent"],
        "exit_code" => outcome.exit_status,
        "output" => outcome.data["output"],
        "error" => outcome.error,
      }
    end

    def merge_json(outcome)
      {
        "command" => "merge",
        "base" => @base,
        "ours" => @ours,
        "theirs" => @theirs,
        "format" => @format,
        "clean" => outcome.data["clean"],
        "merged" => outcome.data["merged"],
        "conflicts" => outcome.data["conflicts"],
        "exit_code" => outcome.exit_status,
        "error" => outcome.error,
      }
    end

    def digest_json(outcome)
      {
        "command" => "digest",
        "paths" => @paths.split,
        "format" => @format,
        "algorithm" => @algorithm,
        "results" => outcome.data["results"] || [],
        "exit_code" => outcome.exit_status,
        "error" => outcome.error,
      }
    end

    def sarif_report(outcome)
      {
        "$schema" => SARIF_SCHEMA,
        "version" => SARIF_VERSION,
        "runs" => [
          {
            "tool" => {
              "driver" => {
                "name" => "canon",
                "informationUri" => TOOL_URI,
                "version" => Canon::VERSION,
                "rules" => sarif_rules,
              },
            },
            "results" => sarif_results(outcome),
            "invocations" => [
              {
                "executionSuccessful" => !outcome.error?,
                "exitCode" => outcome.exit_status,
              },
            ],
          },
        ],
      }
    end

    def sarif_rules
      [
        sarif_rule("canon-diff", "SemanticDifference",
                   "Documents are not semantically equivalent"),
        sarif_rule("canon-merge-conflict", "MergeConflict",
                   "Structural three-way merge conflict"),
        sarif_rule("canon-error", "CanonError", "canon failed to run"),
      ]
    end

    def sarif_rule(id, name, description)
      {
        "id" => id,
        "name" => name,
        "shortDescription" => { "text" => description },
        "helpUri" => TOOL_URI,
      }
    end

    def sarif_results(outcome)
      return [sarif_error_result(outcome)] if outcome.error?

      case outcome.command
      when "diff" then sarif_diff_results(outcome)
      when "merge" then sarif_merge_results(outcome)
      else []
      end
    end

    def sarif_diff_results(outcome)
      return [] unless outcome.result == "different"

      [{
        "ruleId" => "canon-diff",
        "level" => "error",
        "message" => {
          "text" => "Documents are not semantically equivalent: #{@base} vs #{@ours}",
        },
        "locations" => [sarif_location(@ours)],
      }]
    end

    def sarif_merge_results(outcome)
      conflicts = outcome.data["conflicts"] || []
      conflicts.map do |conflict|
        path = conflict["path"].to_s
        path = "(root)" if path.empty?
        {
          "ruleId" => "canon-merge-conflict",
          "level" => "error",
          "message" => {
            "text" => "Conflict at #{path} (#{conflict['reason']})",
          },
          "locations" => [sarif_location(@ours)],
        }
      end
    end

    def sarif_error_result(outcome)
      {
        "ruleId" => "canon-error",
        "level" => "error",
        "message" => { "text" => outcome.error.to_s },
      }
    end

    def sarif_location(path)
      {
        "physicalLocation" => {
          "artifactLocation" => { "uri" => path.to_s.tr("\\", "/") },
        },
      }
    end

    # -- GitHub Actions plumbing -------------------------------------------

    def write_outputs(outcome)
      path = presence(@env["GITHUB_OUTPUT"])
      return unless path

      lines = [
        "result=#{outcome.result}",
        "exit-code=#{outcome.exit_status}",
        "report-path=#{report_path}",
      ]
      lines << "sarif-path=#{report_path}" if @output_format == "sarif"
      File.open(path, "a") { |file| file.puts(lines.join("\n")) }
    end

    def write_summary(outcome)
      path = presence(@env["GITHUB_STEP_SUMMARY"])
      return unless path

      File.open(path, "a") do |file|
        file.puts "### canon #{outcome.command}", ""
        file.puts "- Result: `#{outcome.result}`"
        file.puts "- Exit code: `#{outcome.exit_status}`"
        file.puts "- Report: `#{report_path}`"
        file.puts "- Error: #{outcome.error}" if outcome.error
        file.puts ""
      end
    end

    def annotate(outcome)
      return if %w[ok equivalent clean].include?(outcome.result)

      puts "::error title=canon #{outcome.command}::" \
           "#{escape_workflow_command(outcome.message)}"
    end

    def escape_workflow_command(text)
      text.to_s.gsub("%", "%25").gsub("\r", "%0D").gsub("\n", "%0A")
    end

    # -- input helpers ------------------------------------------------------

    def presence(value)
      return nil if value.nil?

      stripped = value.to_s.strip
      stripped.empty? ? nil : stripped
    end

    def parse_boolean(value, name)
      case value.to_s.strip.downcase
      when "true" then true
      when "false" then false
      else
        raise InputError,
              "#{name} must be true or false (got #{value.inspect})"
      end
    end
  end
end

CanonAction.main
