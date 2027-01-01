# frozen_string_literal: true

require "spec_helper"

RSpec.describe "YAML schema-aware diff document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/yaml-schema-aware-diff.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/yaml-schema-aware-diff[")
  end

  it "cites the native YAML model, tags, anchors, merge keys and streams" do
    %w[
      Canon::Schema::YAMLNative
      Canon::Schema::YAMLNative.parse_stream
      Canon::Schema::YAMLNative.build_typed
      Canon::Schema::YAMLNative::Stream
      Canon::Schema::YAMLNative::YAMLValue
      Canon::Schema::YAMLNative::TypedStream
      Canon::Schema::TypedDocument
      Canon::Schema::InvalidInstanceError
      Canon::Schema::AwareDiff.diff
      Canon::Comparison.equivalent?
      Psych::SyntaxError
      Canon.digest_yaml
      Canon.format_yaml
      Canon::Multidoc::Yaml.canonical_form
      Canon::Multidoc::MAX_DOCUMENTS
      Canon::Limits.check_file_size!
      CANON_MAX_NODE_COUNT
      :core :json :failsafe yaml_schema match_by x-key x-primary-key
      x-identity x-identities x-unique
      !!str !!int !!float !!bool !!null !!timestamp !!binary
      !Foo !Bar $anchor @anchor
      :yaml_tag :schema_validation :document_count :missing_document
      :unexpected_document schema_change_kind schema_annotations
      --schema --yaml-schema
      /documents/<index>
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites the fixtures and related issues" do
    %w[
      spec/fixtures/schema_aware/
      yaml_scalars_a.yaml yaml_scalars_b.yaml yaml_scalars.schema.json
      yaml_facets_a.yaml yaml_facets_b.yaml yaml_facets.schema.json
      yaml_anchors_a.yaml yaml_anchors_b.yaml
      yaml_cyclic.yaml yaml_unknown_alias.yaml
      yaml_stream_a.yaml yaml_stream_b.yaml yaml_stream.schema.json
      #543 #545 #546 #547 #548 #550
    ].each do |token|
      expect(doc).to include(token)
    end
  end
end
