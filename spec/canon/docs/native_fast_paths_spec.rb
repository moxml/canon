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
      spec/canon/native_differential_spec.rb
      spec/canon/native_fast_path_spec.rb
      spec/canon/native_spec.rb performance:fast_paths
      scripts/fast_paths_bench.rb
    ].each do |token|
      expect(doc).to include(token)
    end
    %w[jcs cbor rdfc xml_streaming semantic_diff].each do |token|
      expect(doc).to include(token)
    end
  end

  it "describes the deliberate lane boundaries" do
    expect(doc).to include("HTML semantic diff")
    expect(doc).to include("streaming JSON")
    expect(doc).to include("streaming YAML")
    expect(doc).to include("yaml-test-suite")
    expect(doc).to include("native: true")
  end

  it "exercises the documented capability detection API" do
    caps = Canon::Native.capabilities
    expect(caps[:available]).to eq(Canon::Native.available?)
    expect(caps.keys).to eq(%i[available version operations automatic])
    expect(caps[:operations].keys).to eq(
      %i[canonicalization streaming jcs cbor rdfc semantic_diff merge patch],
    )
    expect(doc).to include("caps[:available]")
    expect(doc).to include("caps[:operations]")
    expect(doc).to include("caps[:automatic]")
  end
end
