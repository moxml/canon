# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

RSpec.describe "canon pre-commit hooks" do
  let(:repo_root) { File.expand_path("../../..", __dir__) }
  let(:hooks_path) { File.join(repo_root, ".pre-commit-hooks.yaml") }
  let(:cli_bin) { File.join(repo_root, "exe/canon") }
  let(:workspace) { Dir.mktmpdir("canon-pre-commit") }

  after { FileUtils.rm_rf(workspace) }

  def write(name, content)
    path = File.join(workspace, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    name
  end

  def run_hook(entry, *args, env: {})
    script = File.join(repo_root, entry)
    full_env = { "CANON_BIN" => cli_bin }.merge(env)
    stdout, stderr, status = Open3.capture3(
      full_env, script, *args, chdir: workspace, stdin_data: ""
    )
    [status.exitstatus, stdout, stderr]
  end

  before do
    skip "POSIX shell hook scripts" if Gem.win_platform?
  end

  describe ".pre-commit-hooks.yaml" do
    let(:hooks) { YAML.safe_load_file(hooks_path) }

    it "declares the three canon hooks with runnable script entries" do
      expect(hooks.map { |hook| hook["id"] }).to eq(
        %w[canon-format-check canon-digest-check canon-diff],
      )
      hooks.each do |hook|
        expect(hook["name"]).to be_a(String)
        expect(hook["description"]).to be_a(String)
        expect(hook["language"]).to eq("script")
        entry = File.join(repo_root, hook["entry"])
        expect(File.exist?(entry)).to be(true), "missing #{hook['entry']}"
        expect(File.executable?(entry)).to be(true), "not executable #{hook['entry']}"
      end

      by_id = hooks.to_h { |hook| [hook["id"], hook] }
      expect(by_id["canon-format-check"]["files"])
        .to eq('\\.(xml|json|ya?ml)$')
      expect(by_id["canon-digest-check"]["files"]).to include(".canon-digests")
      expect(by_id["canon-diff"]["pass_filenames"]).to be(false)
      expect(by_id["canon-diff"]["require_serial"]).to be(true)
    end
  end

  describe "canon-format-check" do
    let(:entry) { "scripts/pre_commit/canon-format-check" }

    it "passes for a file already in canonical form" do
      canonical = Canon.format("<root><a>1</a></root>", :xml)
      write("canonical.xml", canonical)
      status, _out, err = run_hook(entry, "canonical.xml")
      expect(status).to eq(0), err
    end

    it "fails for a non-canonical file and names the fix" do
      write("not_canonical.xml", "<root>\n  <a>1</a>\n</root>\n")
      status, _out, err = run_hook(entry, "not_canonical.xml")
      expect(status).to eq(1)
      expect(err).to include("not_canonical.xml is not in canonical form")
      expect(err).to include("canon format --mode c14n --output")
    end

    it "exits 0 with no files" do
      status, _out, _err = run_hook(entry)
      expect(status).to eq(0)
    end
  end

  describe "canon-digest-check" do
    let(:entry) { "scripts/pre_commit/canon-digest-check" }
    let(:xml) { "<root><a>1</a></root>" }
    let(:digest) { Canon.digest(xml, :xml) }

    it "fails when the manifest is absent or malformed" do
      write("doc.xml", xml)
      status, _out, err = run_hook(entry, "doc.xml")
      expect(status).to eq(1)
      expect(err).to include("manifest '.canon-digests' not found")

      write(".canon-digests", "not a manifest line\n")
      status, _out, err = run_hook(entry, "doc.xml")
      expect(status).to eq(1)
      expect(err).to include("malformed manifest line 1")

      write(".canon-digests", "abc123  doc.xml\n")
      status, _out, err = run_hook(entry, "doc.xml")
      expect(status).to eq(1)
      expect(err).to include("malformed sha256 digest on line 1")
    end

    it "passes when the recorded digest matches" do
      write("doc.xml", xml)
      write(".canon-digests", "# fixtures\n\n#{digest}  doc.xml\n")
      status, _out, err = run_hook(entry, "doc.xml")
      expect(status).to eq(0), err

      # Staging the manifest itself checks every entry.
      status, _out, err = run_hook(entry, ".canon-digests")
      expect(status).to eq(0), err
    end

    it "fails when the document changed or is missing" do
      write("doc.xml", "<root><a>2</a></root>")
      write(".canon-digests", "#{digest}  doc.xml\n")
      status, _out, err = run_hook(entry, "doc.xml")
      expect(status).to eq(1)
      expect(err).to include("digest changed for doc.xml")
      expect(err).to include("expected #{digest}")

      write(".canon-digests", "#{digest}  doc.xml\n#{digest}  missing.xml\n")
      status, _out, err = run_hook(entry, ".canon-digests")
      expect(status).to eq(1)
      expect(err).to include("missing.xml is listed in .canon-digests but missing on disk")
    end
  end

  describe "canon-diff" do
    let(:entry) { "scripts/pre_commit/canon-diff" }

    it "passes for semantically equivalent documents" do
      write("expected.xml", "<root>\n  <a>1</a>\n</root>\n")
      write("actual.xml", "<root><a>1</a></root>")
      status, _out, err = run_hook(
        entry, "--match-profile", "spec_friendly", "expected.xml", "actual.xml"
      )
      expect(status).to eq(0), err
    end

    it "fails for semantically different documents" do
      write("expected.xml", "<root><a>1</a></root>")
      write("actual.xml", "<root><a>2</a></root>")
      status, out, _err = run_hook(entry, "expected.xml", "actual.xml")
      expect(status).to eq(1)
      expect(out).to include("Visual Diff:")
    end

    it "exits 2 with usage when the pair is missing" do
      status, _out, err = run_hook(entry, "expected.xml")
      expect(status).to eq(2)
      expect(err).to include("usage: canon-diff")
    end
  end
end
