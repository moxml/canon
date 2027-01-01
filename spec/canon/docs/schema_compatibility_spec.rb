# frozen_string_literal: true

require "spec_helper"

RSpec.describe "schema compatibility document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/schema-compatibility.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/schema-compatibility[")
  end

  it "cites the entry points, classes and change/result surface" do
    %w[
      Canon::Schema::Compatibility.diff
      Canon::Schema::Compatibility.compare
      Canon::Schema::Compatibility.load_schema
      Canon::Schema::Compatibility.render
      Canon::Schema::Compatibility::Change
      Canon::Schema::Compatibility::Result
      Canon::Schema::Compatibility::TextView
      Canon::Schema::Compatibility::SarifView
      Canon::Schema::Compatibility::JSONSchemaComparer
      Canon::Schema::Compatibility::XMLSchemaComparer
      Canon::Cli::SarifReport
      Canon::Schema::IR
      Canon::Schema::InvalidSchemaError
      Canon::Schema::XMLSchema
      Canon::Policy
      :widening :narrowing :incompatible :neutral :unknown
      :compatible :json_schema :xsd :dtd :relax_ng
      backward_verdict forward_verdict verdict compatible? incompatible?
      unknown? equivalent? breaking_changes unknowns
      kind impact path schema_path before after message keyword
      breaking_for_old? breaking_for_new?
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites the JSON Schema change kinds and containment rules" do
    %w[
      type_widened type_narrowed type_changed
      enum_widened enum_narrowed enum_added enum_removed const_changed
      minimum_tightened minimum_relaxed maximum_tightened maximum_relaxed
      multiple_of_tightened multiple_of_relaxed multiple_of_changed
      min_length_tightened min_length_relaxed
      max_length_tightened max_length_relaxed
      pattern_tightened pattern_relaxed pattern_changed format_changed
      required_added required_removed
      property_added property_removed
      pattern_property_added pattern_property_removed
      pattern_properties_changed
      property_names_added property_names_removed
      dependent_required_added dependent_required_removed
      dependent_schema_added dependent_schema_removed
      any_of_widened any_of_narrowed any_of_changed
      one_of_changed all_of_changed not_changed
      unresolved_reference
      identity_added identity_removed identity_changed
      $ref $defs additionalProperties unevaluatedProperties
      propertyNames dependentRequired dependentSchemas
      prefixItems contains minContains maxContains uniqueItems
      anyOf oneOf allOf not
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites the XML change kinds and CLI contract" do
    %w[
      namespace_changed element_namespace_changed
      attribute_namespace_changed
      occurrence_widened occurrence_narrowed occurrence_changed
      element_added element_removed
      element_order_changed
      wildcard_added wildcard_removed wildcard_widened
      wildcard_narrowed wildcard_changed
      datatype_widened datatype_narrowed datatype_changed
      attribute_added attribute_removed
      identity_added identity_removed
      minInclusive maxInclusive minExclusive maxExclusive
      whiteSpace totalDigits fractionDigits
      canon schema-diff --format --dialect --output
      unified json sarif
      canon/schema-compatibility/
      Exit status
      `0` compatible `1` incompatible
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "names the related issues" do
    %w[#544 #545 #546 #549 #550].each do |issue|
      expect(doc).to include(issue)
    end
  end
end
