# frozen_string_literal: true

require "spec_helper"

RSpec.describe "schema-aware diff document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/schema-aware-diff.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/schema-aware-diff[")
  end

  it "cites the entry points, typed models and annotations" do
    %w[
      Canon::Schema::AwareDiff
      Canon::Schema::AwareDiff.diff
      Canon::Schema::AwareDiff.compare
      Canon::Schema::AwareDiff.load_schema
      Canon::Schema::AwareDiff::Result
      Canon::Schema::AwareDiff::JSONDiff
      Canon::Schema::AwareDiff::XMLDiff
      Canon::Schema::ValueComparator
      Canon::Schema::TypedXML
      Canon::Schema::XMLTypedDocument
      Canon::Schema::TypedDocument
      Canon::Diff::DiffNode
      Canon::Comparison.equivalent?
      schema_path schema_type schema_required identity_key
      schema_change_kind schema_annotations schema_annotated?
      schema_required? schema_optional?
      numeric_tolerance unicode_normalization semantic_types match_by
      diff_algorithm x-identities x-primary-key x-key xsi:type
      xs:all xs:sequence xs:key xs:unique xml:id xs:choice
      uniqueItems substitution
      :typed_value :missing_required :missing_property :unexpected_property
      :missing_element :unexpected_element :order :moved
      :choice_mismatch :substitution :type_change :nil_mismatch
      :fixed_violation :facet_violation :identity_violation
      :duplicate_identity :schema_invalid_value :schema_validation
      canon diff --schema --schema-dialect --numeric-tolerance
      --unicode-normalization XML JSON YAML TOML
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites the fixture suite and related issues" do
    %w[
      spec/fixtures/schema_aware/
      order.schema.json all_order.xsd sequence_order.xsd invoice.xsd
      #543 #544 #545 #546 #547 #548 #550
    ].each do |token|
      expect(doc).to include(token)
    end
  end
end
