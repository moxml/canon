# frozen_string_literal: true

require "spec_helper"

RSpec.describe "native fast paths document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/native-fast-paths.adoc")
  end
  let(:doc) { File.read(doc_path) }

  it "exists and cites the enabling and routing tokens" do
    expect(File.exist?(doc_path)).to be(true)
    %w[
      Canon::Native Canon::Native::NotBuiltError
      rake\ native:build CANON_NATIVE_LIB lib/canon/native
      native:\ :auto native:\ true native:\ false Canon::Native.enabled?
      Canon::Native.available? Canon::Native.capabilities
      Canon::Json::JCS.canonicalize Canon::Multidoc::Jsonl
      Canon::Cbor Canon::Rdfc Canon::Digest.digest_io
      Canon::Digest.canonicalize_io Canon::Comparison.semantic_diff
      Canon::Merge.merge
      Canon::Jsonld Canon::Toml Canon::Multidoc::Yaml
      Canon::Xml::ExclusiveC14n Canon::Xml::C14n.canonicalize_subset
      Canon::Native.xml_excl_c14n Canon::Native.xml_c14n_subset
      Canon::Native.toml_canonical_form Canon::Native.toml_diff
      Canon::Native.jsonld_canonical_rdf
      Canon::Native.yaml_multidoc_canonical_form
      Canon::Native.jsonl_canonical_form
      canon-rs\ 0.1.13 CARGO_PROFILE_RELEASE_STRIP=none
      rust-lang/rust#157750
      spec/canon/native_differential_spec.rb
      spec/canon/native_fast_path_spec.rb
      spec/canon/native_spec.rb performance:fast_paths
      scripts/fast_paths_bench.rb
    ].each do |token|
      expect(doc).to include(token)
    end
    %w[jcs jsonl cbor rdfc jsonld toml yaml_multidoc xml_streaming
       xml_excl_c14n semantic_diff merge].each do |token|
      expect(doc).to include(token)
    end
  end

  it "describes the deliberate lane boundaries" do
    expect(doc).to include("HTML semantic diff")
    expect(doc).to include("streaming JSON")
    expect(doc).to include("streaming YAML")
    expect(doc).to include("yaml-test-suite")
    expect(doc).to include("native: true")
    expect(doc).to include("TOML structured `diff`")
  end

  it "exercises the documented capability detection API" do
    caps = Canon::Native.capabilities
    expect(caps[:available]).to eq(Canon::Native.available?)
    expect(caps.keys).to eq(%i[available version operations automatic])
    expect(caps[:operations].keys).to eq(
      %i[canonicalization xml_c14n streaming jcs cbor rdfc jsonld toml
         multidoc semantic_diff merge patch],
    )
    expect(doc).to include("caps[:available]")
    expect(doc).to include("caps[:operations]")
    expect(doc).to include("caps[:automatic]")
  end
end
