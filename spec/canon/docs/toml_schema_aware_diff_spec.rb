# frozen_string_literal: true

require "spec_helper"

RSpec.describe "TOML schema-aware diff document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/toml-schema-aware-diff.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/toml-schema-aware-diff[")
  end

  it "cites the native TOML model, mapping and limits" do
    %w[
      Canon::Toml.parse
      Canon::Toml::Datetime
      Canon::Toml.canonical_form
      Canon::Toml.canonical_digest
      Canon::Toml.equivalent?
      Canon::Toml::MAX_DEPTH
      Canon::Toml::MAX_NODES
      Canon::TomlParseError
      Canon::TomlUnavailableError
      Canon::SizeLimitExceededError
      Canon::Schema::TypedDocument
      Canon::Schema::TypedNode
      Canon::Schema::ValueComparator
      Canon::Schema::AwareDiff.diff
      Canon::Schema::AwareDiff::JSONDiff
      Canon::Comparison.equivalent?
      Canon::Diff::DiffNode
      :offset :local :date :time :integer :float :table :array
      :date_time
      :required :prohibited
      :element_order :moved :typed_value :order :schema_validation
      :type_mismatch :missing_property :unexpected_property
      schema_change_kind schema_annotations identity_key
      schema_path schema_type schema_required
      x-key x-primary-key x-identity x-identities x-unique match_by
      --schema --schema-dialect --numeric-tolerance
      --unicode-normalization --match-by --diff-algorithm
    ].each do |token|
      expect(doc).to include(token)
    end
    expect(doc).to include('format: "date-time"', 'format: "date"',
                           'format: "time"', 'type: "null"', "no null")
  end

  it "cites the fixtures and related issues" do
    %w[
      spec/fixtures/schema_aware/
      toml_types_a.toml toml_types_b.toml toml_types_c.toml
      toml_types_local.toml toml_types_invalid.toml toml_types.schema.json
      toml_tables_std.toml toml_tables_inline.toml
      toml_tables_dotted.toml toml_tables.schema.json
      toml_no_null.toml toml_no_null.schema.json
      spec/canon/schema/toml_schema_aware_diff_spec.rb
      #543 #545 #546 #547 #548 #550
    ].each do |token|
      expect(doc).to include(token)
    end
  end
end
