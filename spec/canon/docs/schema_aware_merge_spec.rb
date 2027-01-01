# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Schema-aware merge document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/schema-aware-merge.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/schema-aware-merge[")
  end

  it "cites the engine, match plan and annotations" do
    %w[
      Canon::Schema::AwareMerge
      Canon::Schema::AwareMerge.merge
      Canon.merge
      Canon::Merge.merge
      Canon::Merge::Result
      Canon::Schema::AwareDiff
      Canon::Schema::TypedDocument
      Canon::Schema::TypedXML
      Canon::Schema::ValueComparator
      Canon::Diff::DiffNode
      schema_annotations
      schema_annotated?
      path: base: ours: theirs: reason:
      :value :add_add :modify_delete :sequence_overlap
      :required :fixed_violation :choice_mismatch :substitution
      :type_change :nil_mismatch :order :identity_violation
      :facet_violation :type_mismatch :unexpected_element
      :unexpected_attribute
      schema_path schema_type schema_required schema_change_kind
      identity_key classification message
      conflict_classifier numeric_tolerance unicode_normalization
      match_by yaml_schema schema_dialect
      xs:sequence xs:all xs:choice xs:key xs:unique xml:id xsi:type
      xsi:nil x-key x-primary-key x-identity x-identities x-unique
      Unsupported merge format: toml
      --schema --schema-dialect --numeric-tolerance
      --unicode-normalization --yaml-schema --match-by --conflict-style
      --format toml --base --ours --theirs
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites the fixtures, specs and related issues" do
    %w[
      spec/fixtures/schema_merge/
      order.schema.json order_base.json order_ours.json order_theirs.json
      order_theirs_conflict.json
      order_base.yaml order_ours.yaml order_theirs.yaml
      order_base.toml order_ours.toml order_theirs.toml
      all_order.xsd all_base.xml all_ours.xml all_theirs.xml
      sequence_order.xsd keyed.xsd keyed_base.xml keyed_ours.xml
      keyed_theirs.xml choice.xsd choice_base.xml choice_ours.xml
      choice_theirs.xml
      spec/canon/schema/aware_merge_spec.rb
      spec/canon/commands/merge_command_schema_spec.rb
      #543 #545 #549 #550
    ].each do |token|
      expect(doc).to include(token)
    end
  end
end
