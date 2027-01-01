# frozen_string_literal: true

require "spec_helper"

# W6.3 review gate for the schema layer document: the tokens asserted
# here read the implementation's own surface, so a contract change
# without a doc update fails.
RSpec.describe "schema IR document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/schema-ir.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/schema-ir[")
  end

  it "documents the L0-L4 layers and the wire invariance" do
    expect(doc).to include("L0 — wire canonical form")
    expect(doc).to include("L1 — format-native parsed model")
    expect(doc).to include("L2 — schema-typed model")
    expect(doc).to include("L3 — schema-aware diff and merge")
    expect(doc).to include("L4 — application policy/profile")
    expect(doc).to include("schema-aware comparison never changes")
    expect(doc).to include("canonical wire bytes or digests")
    expect(Canon::Schema::LAYERS.keys).to eq(%i[l0 l1 l2 l3 l4])
  end

  it "cites the entry points, classes and errors" do
    %w[
      Canon::Schema.load_json_schema
      Canon::Schema.typed_document
      Canon::Schema::JSONSchema.load
      Canon::Schema::JSON_SCHEMA_2020_12
      Canon::Schema::Node
      Canon::Schema::IR
      Canon::Schema::Cardinality
      Canon::Schema::ContentModel
      Canon::Schema::Identity
      Canon::Schema::Datatype
      Canon::Schema::ValueSpace
      Canon::Schema::TypedDocument
      Canon::Schema::TypedNode
      Canon::Schema::TypedViolation
      resolve_ref resolve_node deref definition node_at
      resolved_value raw_value
    ].each do |token|
      expect(doc).to include(token)
    end

    %w[
      Error InvalidSchemaError UnsupportedDialectError RemoteRefError
    ].each do |name|
      expect(doc).to include(name)
      expect(Canon::Schema.const_defined?(name)).to be(true)
    end
  end

  it "cites the JSON Schema vocabulary and typed-model keywords" do
    %w[
      $defs $ref $dynamicRef $anchor $comment
      type enum const default fixed required properties patternProperties
      additionalProperties unevaluatedProperties propertyNames
      items prefixItems contains uniqueItems minItems maxItems
      minContains maxContains minProperties maxProperties
      anyOf oneOf allOf not dependentRequired dependentSchemas
      minimum maximum exclusiveMinimum exclusiveMaximum multipleOf
      minLength maxLength pattern format contentEncoding contentMediaType
      x-key x-primary-key x-identity x-identities x-unique x-key-name
      date-time xs:dateTime xs:date xs:time xs:duration xs:anyURI
      element attribute text namespace mapping sequence scalar table
      array_of_tables inline_table dotted_key
      :type :required :enum :const :fixed :minimum :maximum
      :exclusiveMinimum :exclusiveMaximum :multipleOf
      :minLength :maxLength :pattern
      :minItems :maxItems :uniqueItems :contains
      :minProperties :maxProperties :dependentRequired
      :anyOf :oneOf :allOf :not
      :additionalProperties :unevaluatedProperties :never
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "names the related schema-wave issues" do
    %w[#543 #544 #545 #546 #547 #548 #549 #550 #552 #553 #554]
      .each do |issue|
      expect(doc).to include(issue)
    end
  end
end
