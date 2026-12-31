# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../scripts/parity_matrix_report"

# Review gate for the cross-runtime API parity matrix (docs/_references/
# parity-matrix.adoc, moxml/canon#455): the page exists, is in sync with
# the machine-readable manifest, every manifest operation and option is
# rendered, the manifest itself is deterministic sorted-key JSON with
# valid statuses and runtimes, and the renderer keeps its contract on a
# synthetic manifest.
RSpec.describe "parity-matrix document review" do
  let(:root) { File.expand_path("../../..", __dir__) }
  let(:manifest_path) { File.join(root, ParityMatrixReport::MANIFEST) }
  let(:doc_path) { File.join(root, ParityMatrixReport::OUTPUT) }
  let(:manifest) { JSON.parse(File.read(manifest_path)) }
  let(:doc) { File.read(doc_path) }

  def deep_sort(value)
    case value
    when Hash
      value.keys.sort.to_h { |key| [key, deep_sort(value[key])] }
    when Array
      value.map { |item| deep_sort(item) }
    else
      value
    end
  end

  it "exists with the header, runtimes and the regenerate command" do
    expect(File.exist?(doc_path)).to be(true)
    expect(doc).to include("= Cross-runtime API parity matrix")
    expect(doc).to include("== Runtimes")
    expect(doc).to include("== Operations")
    expect(doc).to include("== Operation detail")
    expect(doc).to include("== Options")
    expect(doc).to include("rake parity:report")
    ParityMatrixReport::RUNTIME_ORDER.each do |key|
      expect(doc).to include("| #{manifest.dig('runtimes', key, 'name')} |")
    end
  end

  it "is in sync with the manifest" do
    expect(doc).to eq(ParityMatrixReport.new(manifest).render)
  end

  it "lists every manifest operation and option with its status" do
    manifest["operations"].each do |operation|
      expect(doc).to include("=== #{operation['name']} (`#{operation['id']}`)")
      expect(doc).to include("| #{operation['name']} (`#{operation['id']}`) |")
    end
    manifest["options"].each do |option|
      expect(doc).to include("=== #{option['name']} (`#{option['id']}`)")
    end
  end

  it "renders the manifest's shipped symbols and statuses" do
    manifest["operations"].each do |operation|
      operation.fetch("runtimes").each_value do |entry|
        if entry["status"] == "shipped"
          (entry["symbols"] || []).each do |symbol|
            expect(doc).to include("`#{symbol}`")
          end
          (entry["commands"] || []).each do |command|
            expect(doc).to include("`#{command}`")
          end
        elsif entry["ref"]
          # Every non-shipped entry with a reference renders its status
          # label and reference, so the page never hides a tracked gap.
          label = ParityMatrixReport::STATUS_LABELS.fetch(entry["status"])
          expect(doc).to include("#{label} (#{entry['ref']})")
        end
      end
    end
    expect(doc).to include("planned (moxml/canon#478)")
    expect(doc).to include("shipped")
  end

  it "is canonical sorted-key JSON with valid statuses and runtimes" do
    raw = File.read(manifest_path)
    expect("#{JSON.pretty_generate(deep_sort(manifest))}\n").to eq(raw)

    statuses = manifest.dig("meta", "statuses")
    expect(statuses).to eq(%w[shipped in_review planned])
    runtime_keys = manifest.fetch("runtimes").keys.sort
    expect(runtime_keys).to eq(%w[python ruby rust typescript])

    ids = manifest.fetch("operations").map { |operation| operation["id"] }
    expect(ids.uniq).to eq(ids)

    entries = manifest.fetch("operations").flat_map do |operation|
      operation.fetch("runtimes").map do |runtime, entry|
        [operation["id"], runtime, entry]
      end
    end
    entries.each do |id, runtime, entry|
      expect(runtime_keys).to include(runtime), "#{id}: unknown runtime #{runtime}"
      expect(statuses).to include(entry["status"]), "#{id}/#{runtime}: bad status"
      expect(entry["ref"]).to be_nil if entry["status"] == "shipped"
    end
  end

  it "keeps the wasm and C ABI face lists complete" do
    wasm = manifest["operations"].find { |o| o["id"] == "wasm" }
    c_abi = manifest["operations"].find { |o| o["id"] == "c_abi" }
    wasm_symbols = wasm.dig("runtimes", "rust", "symbols")
    c_abi_symbols = c_abi.dig("runtimes", "rust", "symbols")
    expect(wasm_symbols).to all(start_with("wasm:"))
    expect(c_abi_symbols).to all(start_with("c_abi:"))
    # The face lists mirror canon-rs 0.1.12's src/wasmface.rs and
    # canon-c/include/canon.h exports exactly (its parity contract test
    # asserts set equality against the source, so the counts are exact).
    expect(wasm_symbols.length).to eq(43)
    expect(c_abi_symbols.length).to eq(41)
    expect(wasm_symbols).to include(
      "wasm:merge_options", "wasm:diff_options", "wasm:equivalent_options",
      "wasm:jsonld_canonical_rdf", "wasm:yaml_multidoc_canonical_form",
      "wasm:jsonl_equivalent"
    )
    expect(c_abi_symbols).to include(
      "c_abi:canon_merge_options", "c_abi:canon_jsonld_canonical_rdf",
      "c_abi:canon_yaml_multidoc_canonical_form", "c_abi:canon_jsonl_equivalent"
    )
  end

  def synthetic_manifest
    {
      "schema_version" => 1,
      "meta" => {
        "title" => "Synthetic matrix", "issue" => "moxml/canon#1",
        "source" => "manifest.json", "updated" => "2026-01-01",
        "generator" => "scripts/parity_matrix_report.rb",
        "statuses" => %w[shipped in_review planned],
        "symbol_conventions" => { "ruby" => "Constant.method", "rust" => "crate root item" }
      },
      "runtimes" => {
        "ruby" => { "name" => "Ruby canon", "repo" => "moxml/canon", "package" => "canon",
                    "version" => "0.0.1", "check" => "spec/a_spec.rb" },
        "rust" => { "name" => "Rust canon-rs", "repo" => "moxml/canon-rs",
                    "package" => "canon-rs", "version" => "0.0.1", "check" => "tests/a.rs" },
      },
      "operations" => [
        { "id" => "do_thing", "name" => "Do thing", "summary" => "Does the thing",
          "runtimes" => {
            "ruby" => { "status" => "shipped", "symbols" => ["Canon.do_thing"] },
            "rust" => { "status" => "in_review", "ref" => "moxml/canon-rs#2",
                        "symbols" => ["do_thing"] },
          } },
        { "id" => "maybe", "name" => "Maybe", "summary" => "Maybe later",
          "runtimes" => { "ruby" => { "status" => "planned", "ref" => "moxml/canon#3" } } },
      ],
      "options" => [
        { "id" => "profiles", "name" => "Profiles", "summary" => "Named profiles",
          "runtimes" => { "ruby" => { "status" => "shipped", "values" => %w[strict] } } },
      ],
    }
  end

  it "renders a synthetic manifest with statuses, symbols and notes" do
    rendered = ParityMatrixReport.new(synthetic_manifest).render
    expect(rendered).to include("= Synthetic matrix")
    expect(rendered).to include("| Do thing (`do_thing`) | shipped | in review (moxml/canon-rs#2) |")
    expect(rendered).to include("| Ruby canon | shipped | `Canon.do_thing` | —\n")
    expect(rendered).to include("| Ruby canon | planned (moxml/canon#3) | — | —\n")
    expect(rendered).to include("=== Profiles (`profiles`)")
    expect(rendered).to include("`strict`")
  end
end
