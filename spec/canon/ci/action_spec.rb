# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

RSpec.describe "canon CI composite action" do
  let(:repo_root) { File.expand_path("../../..", __dir__) }
  let(:runner) { File.join(repo_root, ".github/actions/canon/run.rb") }
  let(:action_path) { File.join(repo_root, ".github/actions/canon/action.yml") }
  let(:cli_bin) { File.join(repo_root, "exe/canon") }
  let(:workspace) { Dir.mktmpdir("canon-action") }
  let(:output_path) { File.join(workspace, "github_output.txt") }
  let(:summary_path) { File.join(workspace, "github_summary.md") }

  after { FileUtils.rm_rf(workspace) }

  def write(name, content)
    path = File.join(workspace, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    name
  end

  def run_action(overrides = {}, dir = workspace)
    env = {
      "CANON_BIN" => cli_bin,
      "GITHUB_OUTPUT" => output_path,
      "GITHUB_STEP_SUMMARY" => summary_path,
      "CANON_ACTION_COMMAND" => "diff",
    }.merge(overrides)
    env.each_value do |value|
      expect(value).to be_a(String)
    end
    stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, runner,
                                            chdir: dir, stdin_data: "")
    [status.exitstatus, stdout, stderr, parse_outputs]
  end

  def parse_outputs
    return {} unless File.exist?(output_path)

    File.readlines(output_path, chomp: true).each_with_object({}) do |line, acc|
      key, value = line.split("=", 2)
      acc[key] = value
    end
  end

  def report_json(name = "canon-report/report.json")
    Canon::JsonParsing.parse(File.read(File.join(workspace, name)))
  end

  def report_text(name = "canon-report/report.sarif")
    Canon::JsonParsing.parse(File.read(File.join(workspace, name)))
  end

  before do
    skip "POSIX-only action runner harness" if Gem.win_platform?
  end

  describe "action metadata" do
    let(:action) { YAML.safe_load_file(action_path) }
    let(:demo_path) do
      File.join(repo_root, ".github/workflows/canon-action-demo.yml")
    end

    it "declares the documented inputs, outputs and composite steps" do
      expect(action["name"]).to eq("Canon")
      expect(action["inputs"].keys).to match_array(
        %w[command base ours theirs paths format profile algorithm
           output-format exit-code install version report-path],
      )
      expect(action["outputs"].keys).to match_array(
        %w[result exit-code report-path sarif-path],
      )
      expect(action["runs"]["using"]).to eq("composite")
      steps = action["runs"]["steps"]
      expect(steps.length).to eq(2)
      expect(steps.map { |step| step["shell"] }.uniq).to eq(["bash"])

      run_step = steps.find { |step| step["id"] == "canon" }
      expect(run_step["run"]).to include('ruby "$CANON_ACTION_PATH/run.rb"')
      env = run_step["env"]
      expect(env.keys).to include(
        "CANON_ACTION_COMMAND", "CANON_ACTION_BASE", "CANON_ACTION_OURS",
        "CANON_ACTION_THEIRS", "CANON_ACTION_PATHS", "CANON_ACTION_FORMAT",
        "CANON_ACTION_PROFILE", "CANON_ACTION_ALGORITHM",
        "CANON_ACTION_OUTPUT_FORMAT", "CANON_ACTION_EXIT_CODE",
        "CANON_ACTION_REPORT_PATH", "CANON_ACTION_PATH"
      )
      expect(env["CANON_ACTION_COMMAND"]).to eq("${{ inputs.command }}")
    end

    it "never interpolates inputs directly into shell scripts" do
      action["runs"]["steps"].each do |step|
        expect(step["run"]).not_to include("${{")
      end
      install = action["runs"]["steps"].first
      expect(install["env"]["CANON_VERSION"]).to eq("${{ inputs.version }}")
    end

    it "ships a demo workflow over the checked-in example fixtures" do
      workflow = YAML.safe_load_file(demo_path)
      steps = workflow["jobs"]["demo"]["steps"]
      action_steps = steps.select do |step|
        step["uses"] == "./.github/actions/canon"
      end
      expect(action_steps.length).to eq(3)
      expect(action_steps.map { |step| step["with"]["command"] })
        .to eq(%w[diff merge digest])
      action_steps.each do |step|
        expect(step["with"]["install"]).to eq("false")
      end

      expect(File.read(demo_path)).to include("gem install canon-*.gem --no-document")
      expect(
        Canon::Comparison.equivalent?(
          File.read(File.join(repo_root, "examples/ci/expected.xml")),
          File.read(File.join(repo_root, "examples/ci/actual.xml")),
          verbose: true, format: :xml, match_profile: :spec_friendly,
        ).equivalent?,
      ).to be(true)
      merged = Canon.merge(
        File.read(File.join(repo_root, "examples/ci/base.json")),
        File.read(File.join(repo_root, "examples/ci/ours.json")),
        File.read(File.join(repo_root, "examples/ci/theirs.json")),
        format: :json,
      )
      expect(merged.clean?).to be(true)
      expect(merged.merged).to eq('{"a":9,"b":8}')
    end

    it "handles invalid inputs before invoking the CLI" do
      status, _out, err, = run_action("CANON_ACTION_COMMAND" => "bogus")
      expect(status).to eq(2)
      expect(err).to include("command must be one of: diff, merge, digest")
      expect(File.exist?(output_path)).to be(false)

      status, _out, err, = run_action("CANON_ACTION_OURS" => "")
      expect(status).to eq(2)
      expect(err).to include("diff requires the 'base' (expected) and 'ours' (actual) inputs")

      status, _out, err, = run_action(
        "CANON_ACTION_COMMAND" => "digest",
        "CANON_ACTION_OUTPUT_FORMAT" => "xml",
      )
      expect(status).to eq(2)
      expect(err).to include("output-format must be one of: text, json, sarif")

      status, _out, err, = run_action(
        "CANON_ACTION_COMMAND" => "digest",
        "CANON_ACTION_PATHS" => "x.xml",
        "CANON_ACTION_EXIT_CODE" => "maybe",
      )
      expect(status).to eq(2)
      expect(err).to include("exit-code must be true or false")
    end

    it "reports a missing canon executable" do
      status, _out, err, = run_action(
        "CANON_BIN" => File.join(workspace, "no-such-canon"),
        "CANON_ACTION_BASE" => "a.xml",
        "CANON_ACTION_OURS" => "b.xml",
      )
      expect(status).to eq(2)
      expect(err).to include("canon CLI not found")
    end
  end

  describe "diff" do
    let!(:expected) do
      write("expected.xml", "<root>\n  <a>1</a>\n  <b>2</b>\n</root>\n")
    end
    let!(:actual) { write("actual.xml", "<root><b>2</b><a>1</a></root>") }

    it "reports equivalent documents as JSON" do
      status, stdout, stderr, outputs = run_action(
        "CANON_ACTION_BASE" => expected,
        "CANON_ACTION_OURS" => actual,
        "CANON_ACTION_PROFILE" => "spec_friendly",
        "CANON_ACTION_OUTPUT_FORMAT" => "json",
      )
      expect(status).to eq(0), stderr
      expect(stdout).to eq("")
      expect(outputs).to include(
        "result" => "equivalent",
        "exit-code" => "0",
        "report-path" => "canon-report/report.json",
      )
      expect(outputs).not_to have_key("sarif-path")

      report = report_json
      expect(report).to include(
        "command" => "diff",
        "base" => expected,
        "ours" => actual,
        "profile" => "spec_friendly",
        "equivalent" => true,
        "exit_code" => 0,
        "error" => nil,
      )
      expect(report["output"]).to include("semantically equivalent")

      summary = File.read(summary_path)
      expect(summary).to include("### canon diff")
      expect(summary).to include("- Result: `equivalent`")
    end

    it "gates a difference and writes a SARIF report" do
      write("changed.xml", "<root><a>1</a><b>3</b></root>")
      status, stdout, stderr, outputs = run_action(
        "CANON_ACTION_BASE" => expected,
        "CANON_ACTION_OURS" => "changed.xml",
        "CANON_ACTION_OUTPUT_FORMAT" => "sarif",
      )
      expect(status).to eq(1), stderr
      expect(outputs).to include(
        "result" => "different",
        "exit-code" => "1",
        "report-path" => "canon-report/report.sarif",
        "sarif-path" => "canon-report/report.sarif",
      )
      expect(stdout).to include("::error title=canon diff::")

      sarif = report_text
      expect(sarif["version"]).to eq("2.1.0")
      expect(sarif["$schema"]).to include("sarif-2.1.0")
      run = sarif["runs"].first
      expect(run["tool"]["driver"]["name"]).to eq("canon")
      expect(run["tool"]["driver"]["version"]).to eq(Canon::VERSION)
      results = run["results"]
      expect(results.length).to eq(1)
      expect(results.first["ruleId"]).to eq("canon-diff")
      expect(results.first["level"]).to eq("error")
      expect(results.first["message"]["text"]).to include("not semantically equivalent")
      location = results.first["locations"].first
      expect(location["physicalLocation"]["artifactLocation"]["uri"])
        .to eq("changed.xml")
      expect(run["invocations"].first["executionSuccessful"]).to be(true)
    end

    it "does not fail the step with exit-code false and prints text output" do
      write("changed.xml", "<root><a>1</a><b>3</b></root>")
      status, stdout, _stderr, outputs = run_action(
        "CANON_ACTION_BASE" => expected,
        "CANON_ACTION_OURS" => "changed.xml",
        "CANON_ACTION_OUTPUT_FORMAT" => "text",
        "CANON_ACTION_EXIT_CODE" => "false",
      )
      expect(status).to eq(0)
      expect(outputs).to include(
        "result" => "different",
        "exit-code" => "1",
        "report-path" => "canon-report/report.txt",
      )
      expect(stdout).to include("Visual Diff:")
      expect(File.read(File.join(workspace, "canon-report/report.txt")))
        .to include("Visual Diff:")
    end

    it "reports a CLI error" do
      status, stdout, _stderr, outputs = run_action(
        "CANON_ACTION_BASE" => "missing.xml",
        "CANON_ACTION_OURS" => actual,
        "CANON_ACTION_OUTPUT_FORMAT" => "json",
      )
      expect(status).to eq(2)
      expect(outputs["result"]).to eq("error")
      expect(stdout).to include("::error title=canon diff::")
      report = report_json
      expect(report["equivalent"]).to be_nil
      expect(report["error"]).to include("missing.xml")
    end
  end

  describe "merge" do
    let!(:base) { write("base.json", '{"a":1,"b":2}') }
    let!(:ours) { write("ours.json", '{"a":9,"b":2}') }
    let!(:theirs) { write("theirs.json", '{"a":1,"b":8}') }

    it "reports a clean merge as JSON" do
      status, _stdout, stderr, outputs = run_action(
        "CANON_ACTION_COMMAND" => "merge",
        "CANON_ACTION_BASE" => base,
        "CANON_ACTION_OURS" => ours,
        "CANON_ACTION_THEIRS" => theirs,
        "CANON_ACTION_OUTPUT_FORMAT" => "json",
      )
      expect(status).to eq(0), stderr
      expect(outputs["result"]).to eq("clean")
      report = report_json
      expect(report).to include(
        "command" => "merge",
        "base" => base,
        "ours" => ours,
        "theirs" => theirs,
        "clean" => true,
        "merged" => '{"a":9,"b":8}',
        "conflicts" => [],
        "error" => nil,
      )
    end

    it "gates a conflicted merge and emits SARIF conflict results" do
      write("ours2.json", '{"a":2,"b":2}')
      write("theirs2.json", '{"a":3,"b":2}')
      status, _stdout, _stderr, outputs = run_action(
        "CANON_ACTION_COMMAND" => "merge",
        "CANON_ACTION_BASE" => base,
        "CANON_ACTION_OURS" => "ours2.json",
        "CANON_ACTION_THEIRS" => "theirs2.json",
        "CANON_ACTION_OUTPUT_FORMAT" => "sarif",
      )
      expect(status).to eq(1)
      expect(outputs).to include(
        "result" => "conflicted",
        "exit-code" => "1",
        "sarif-path" => "canon-report/report.sarif",
      )
      sarif = report_text
      results = sarif["runs"].first["results"]
      expect(results.length).to eq(1)
      expect(results.first["ruleId"]).to eq("canon-merge-conflict")
      expect(results.first["message"]["text"])
        .to eq("Conflict at /a (value)")
      expect(results.first["locations"].first["physicalLocation"]["artifactLocation"]["uri"])
        .to eq("ours2.json")
    end

    it "reports a conflicted merge in text mode" do
      write("ours2.json", '{"a":2,"b":2}')
      write("theirs2.json", '{"a":3,"b":2}')
      status, stdout, _stderr, outputs = run_action(
        "CANON_ACTION_COMMAND" => "merge",
        "CANON_ACTION_BASE" => base,
        "CANON_ACTION_OURS" => "ours2.json",
        "CANON_ACTION_THEIRS" => "theirs2.json",
      )
      expect(status).to eq(1)
      expect(outputs["result"]).to eq("conflicted")
      expect(stdout).to include('{"a":2,"b":2}')
      expect(stdout).to include("Conflict at /a (value)")
    end
  end

  describe "digest" do
    it "reports canonical digests for every path as JSON" do
      xml = "<root><a>1</a></root>"
      write("doc.xml", xml)
      write("sub/data.json", '{"a":1}')

      status, _stdout, stderr, outputs = run_action(
        "CANON_ACTION_COMMAND" => "digest",
        "CANON_ACTION_PATHS" => "doc.xml sub/data.json",
        "CANON_ACTION_OUTPUT_FORMAT" => "json",
      )
      expect(status).to eq(0), stderr
      expect(outputs).to include(
        "result" => "ok",
        "exit-code" => "0",
        "report-path" => "canon-report/report.json",
      )
      report = report_json
      expect(report["command"]).to eq("digest")
      expect(report["paths"]).to eq(["doc.xml", "sub/data.json"])
      results = report["results"]
      expect(results.length).to eq(2)
      expect(results[0]["path"]).to eq("doc.xml")
      expect(results[0]["digest"]).to eq(Canon.digest(xml, :xml))
      expect(results[1]["digest"]).to eq(Canon.digest('{"a":1}', :json))
    end
  end
end
