# frozen_string_literal: true

require "spec_helper"
require "json"

# The Ruby half of the cross-runtime API parity contract gate
# (moxml/canon#455): every operation marked `shipped` for the Ruby
# runtime in docs/_references/parity-matrix.json must be present on the
# Canon module surface, and the option vocabulary the manifest records
# for Ruby must match the comparison layer's constants.
RSpec.describe "cross-runtime API parity (Ruby surface)" do
  def manifest
    @manifest ||= JSON.parse(
      File.read(File.expand_path("../../docs/_references/parity-matrix.json", __dir__)),
    )
  end

  def shipped_operations
    manifest.fetch("operations").select do |operation|
      operation.fetch("runtimes").dig("ruby", "status") == "shipped"
    end
  end

  def operation_entry(id)
    operation = manifest.fetch("operations").find { |entry| entry["id"] == id }
    operation.fetch("runtimes").fetch("ruby")
  end

  def option_entry(id)
    option = manifest.fetch("options").find { |entry| entry["id"] == id }
    option.fetch("runtimes").fetch("ruby")
  end

  def resolve_ruby_symbol(symbol)
    receiver_name, _, method_name = symbol.rpartition(".")
    receiver = receiver_name.split("::").inject(Object) do |mod, name|
      mod.const_get(name)
    end
    [receiver, method_name.to_sym]
  end

  it "covers every operation the Ruby runtime ships" do
    ids = shipped_operations.map { |operation| operation["id"] }
    expect(ids).to include(
      "canonical_form", "canonical_digest", "streaming_digest", "equivalent",
      "diff", "semantic_diff", "patch_generate", "patch_apply", "merge_patch",
      "merge_3way", "merge_3way_markup", "cbor", "rdfc", "multidoc", "toml",
      "jsonld", "agent_payload", "xmldsig", "redline", "package", "explain",
      "einvoice_profiles", "hazard_limits", "native_engine", "cli"
    )
  end

  it "names a public surface for every shipped Ruby operation" do
    shipped_operations.each do |operation|
      entry = operation.dig("runtimes", "ruby")
      surface = (entry["symbols"] || []) + (entry["commands"] || [])
      expect(surface).not_to be_empty, "#{operation['id']} has no symbols or commands"
    end
  end

  it "exposes every documented Ruby symbol" do
    aggregate_failures do
      shipped_operations.each do |operation|
        symbols = operation.dig("runtimes", "ruby", "symbols") || []
        symbols.each do |symbol|
          receiver, method_name = resolve_ruby_symbol(symbol)
          expect(receiver).to respond_to(method_name), "#{symbol} is missing"
        end
      end
    end
  end

  describe "CLI commands" do
    it "matches the manifest" do
      commands = operation_entry("cli")["commands"]
      expect(commands).to include("format", "diff", "patch", "apply", "digest", "merge")
      expect(Canon::Cli.tasks.keys).to include(*commands)
    end
  end

  describe "options" do
    it "matches the named match profiles" do
      entry = option_entry("match_profiles")
      expect(entry["status"]).to eq("shipped")
      expect(Canon::Comparison.available_profiles.map(&:to_s).sort).to eq(entry["values"])
    end

    it "matches the per-dimension match option names" do
      entry = option_entry("match_dimensions")
      expect(entry["status"]).to eq("shipped")
      names = Canon::Comparison::Dimensions::Registry.format_names.flat_map do |format|
        Canon::Comparison::Dimensions::Registry.for(format).names
      end.map(&:to_s).uniq.sort
      expect(names).to eq(entry["values"])
    end

    it "matches the preprocessing modes" do
      entry = option_entry("preprocessing")
      expect(entry["status"]).to eq("shipped")
      modes = Canon::Comparison::MatchOptions::PREPROCESSING_OPTIONS.map(&:to_s).sort
      expect(modes).to eq(entry["values"])
    end

    it "matches the semantic diff options" do
      entry = option_entry("semantic_options")
      expect(entry["status"]).to eq("shipped")
      expect(Canon::Comparison::MATCH_OPTION_KEYS.map(&:to_s))
        .to include(*entry["values"])

      expect do
        Canon::Comparison.semantic_diff(
          "<r><a>1</a></r>", "<r><b>2</b></r>",
          format: :xml, diff_algorithm: :semantic, match_profile: :strict,
          match: {
            similarity_threshold: 0.5, hash_matching: false,
            similarity_matching: true, propagation: true
          }
        )
      end.not_to raise_error
    end
  end
end
