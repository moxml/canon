# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema::JSONSchema do
  describe ".load" do
    it "loads a Hash document with the default 2020-12 dialect" do
      ir = described_class.load("type" => "object")
      expect(ir).to be_a(Canon::Schema::IR)
      expect(ir.dialect).to eq(Canon::Schema::JSON_SCHEMA_2020_12)
      expect(ir.root.kind).to eq(:object)
    end

    it "loads a JSON String and http dialect spelling" do
      text = '{"$schema":"http://json-schema.org/draft/2020-12/schema#",' \
             '"type":"string"}'
      ir = described_class.load(text)
      expect(ir.dialect).to eq(Canon::Schema::JSON_SCHEMA_2020_12)
      expect(ir.root.kind).to eq(:string)
    end

    it "accepts an explicit dialect override" do
      ir = described_class.load(
        { "type" => "integer" },
        dialect: Canon::Schema::JSON_SCHEMA_2020_12,
      )
      expect(ir.root.kind).to eq(:integer)
    end

    it "refuses unsupported dialects" do
      expect do
        described_class.load(
          "$schema" => "https://json-schema.org/draft-07/schema#",
          "type" => "object",
        )
      end.to raise_error(Canon::Schema::UnsupportedDialectError,
                         /draft-07/)
    end

    it "refuses malformed sources" do
      expect { described_class.load(42) }
        .to raise_error(Canon::Schema::InvalidSchemaError, /Hash or JSON/)
      expect { described_class.load([]) }
        .to raise_error(Canon::Schema::InvalidSchemaError,
                        /Hash or JSON String/)
    end

    it "loads boolean schemas as any/never nodes" do
      any_ir = described_class.load(true)
      never_ir = described_class.load(false)
      expect(any_ir.root).to be_any
      expect(never_ir.root).to be_never
    end
  end

  describe "type sets and nillability" do
    it "parses single, array and aliased types" do
      single = described_class.load("type" => "string")
      expect(single.root.types).to eq([:string])
      expect(single.root.kind).to eq(:string)

      union = described_class.load("type" => %w[string null])
      expect(union.root.types).to eq(%i[string null])
      expect(union.root.kind).to eq(:union)
      expect(union.root).to be_nillable
      expect(union.root.datatype.name).to eq("union")
      expect(union.root.datatype.value_space.kind).to eq(:union)

      implicit = described_class.load("type" => "object", "nullable" => true)
      expect(implicit.root).to be_nillable
    end

    it "refuses unknown and empty type lists" do
      expect { described_class.load("type" => "decimal") }
        .to raise_error(Canon::Schema::InvalidSchemaError, /decimal/)
      expect { described_class.load("type" => []) }
        .to raise_error(Canon::Schema::InvalidSchemaError, /empty type/)
    end
  end

  describe "object declarations" do
    subject(:ir) do
      described_class.load(
        "type" => "object",
        "properties" => {
          "id" => { "type" => "string", "x-primary-key" => true,
                    "minLength" => 1 },
          "name" => { "type" => "string", "default" => "anon" },
          "score" => { "type" => "number", "minimum" => 0,
                       "maximum" => 100, "exclusiveMinimum" => -1,
                       "multipleOf" => 0.5 },
        },
        "required" => %w[id],
        "patternProperties" => { "^x-" => { "type" => "string" } },
        "additionalProperties" => false,
        "unevaluatedProperties" => { "type" => "integer" },
        "propertyNames" => { "pattern" => "^[a-z-]+$" },
        "minProperties" => 1,
        "maxProperties" => 10,
      )
    end

    it "records required properties as exact cardinality" do
      expect(ir.root.properties["id"].cardinality.to_h)
        .to eq(min: 1, max: 1)
      expect(ir.root.properties["name"].cardinality.to_h)
        .to eq(min: 0, max: nil)
      expect(ir.root.required).to eq(["id"])
    end

    it "records declarations, facets and annotations" do
      id_schema = ir.root.properties["id"]
      expect(id_schema.cardinality).to be_required
      expect(id_schema.facets[:minLength]).to eq(1)
      expect(id_schema.metadata[:pointer]).to eq("#/properties/id")
      expect(id_schema.identities.map(&:to_h)).to eq([
                                                       { kind: :key_hint, name: "id", fields: ["id"], refer: nil },
                                                     ])

      score = ir.root.properties["score"]
      expect(score.facets).to include(
        minimum: 0, maximum: 100, exclusiveMinimum: -1, multipleOf: 0.5,
      )
      expect(ir.root.facets).to include(minProperties: 1,
                                        maxProperties: 10)
      expect(ir.root.properties["name"]).to be_default
      expect(ir.root.properties["name"].default_value).to eq("anon")
    end

    it "builds pattern, additional, unevaluated and propertyNames nodes" do
      expect(ir.root.pattern_properties.keys).to eq(["^x-"])
      expect(ir.root.pattern_properties["^x-"].kind).to eq(:string)
      expect(ir.root.additional_properties).to be_never
      expect(ir.root.unevaluated_properties.kind).to eq(:integer)
      expect(ir.root.property_names.facets[:pattern]).to eq("^[a-z-]+$")
    end
  end

  describe "array declarations" do
    it "builds items, prefixItems, contains and facets" do
      ir = described_class.load(
        "type" => "array",
        "prefixItems" => [{ "type" => "string" }, { "type" => "integer" }],
        "items" => { "type" => "boolean" },
        "contains" => { "const" => true },
        "minItems" => 1,
        "maxItems" => 4,
        "uniqueItems" => true,
        "minContains" => 1,
        "maxContains" => 2,
      )
      root = ir.root
      expect(root.ordering).to eq(:ordered)
      expect(root.prefix_items.map(&:kind)).to eq(%i[string integer])
      expect(root.items.kind).to eq(:boolean)
      expect(root.contains.const_value).to be(true)
      expect(root.facets).to include(
        minItems: 1, maxItems: 4, uniqueItems: true,
        minContains: 1, maxContains: 2
      )
    end

    it "supports items as a prefixItems array" do
      ir = described_class.load(
        "type" => "array",
        "items" => [{ "type" => "string" }, { "type" => "integer" }],
      )
      expect(ir.root.prefix_items.map(&:kind)).to eq(%i[string integer])
      expect(ir.root.items).to be_nil
    end
  end

  describe "combinators and dependencies" do
    it "builds anyOf, oneOf, allOf and not nodes" do
      ir = described_class.load(
        "anyOf" => [{ "type" => "string" }, { "type" => "integer" }],
        "oneOf" => [{ "type" => "number" }, { "const" => 1 }],
        "allOf" => [{ "type" => "number" }],
        "not" => { "const" => 0 },
      )
      expect(ir.root.kind).to eq(:any)
      expect(ir.root.any_of.map(&:kind)).to eq(%i[string integer])
      expect(ir.root.one_of.length).to eq(2)
      expect(ir.root.one_of[1].const_value).to eq(1)
      expect(ir.root.all_of.length).to eq(1)
      expect(ir.root.not_schema.const_value).to eq(0)
    end

    it "builds dependentRequired and dependentSchemas" do
      ir = described_class.load(
        "type" => "object",
        "dependentRequired" => { "card" => ["billing"] },
        "dependentSchemas" => {
          "billing" => { "required" => ["address"] },
        },
      )
      expect(ir.root.dependent_required).to eq("card" => ["billing"])
      expect(ir.root.dependent_schemas["billing"].required)
        .to eq(["address"])
    end
  end

  describe "datatypes and metadata" do
    it "maps string formats to XML Schema datatypes and value spaces" do
      formats = {
        "date-time" => ["xs:dateTime", :date_time],
        "date" => ["xs:date", :date],
        "time" => ["xs:time", :time],
        "duration" => ["xs:duration", :duration],
        "uri" => ["xs:anyURI", :any_uri],
        "email" => ["xs:string", :string],
      }
      formats.each do |format, (xs_name, space_kind)|
        ir = described_class.load("type" => "string", "format" => format)
        expect(ir.root.datatype.name).to eq(xs_name)
        expect(ir.root.datatype.value_space.kind).to eq(space_kind)
      end
    end

    it "maps scalar JSON types to datatypes" do
      {
        "integer" => ["xs:integer", :integer],
        "number" => ["xs:decimal", :decimal],
        "boolean" => ["xs:boolean", :boolean],
        "null" => ["null", :null],
        "array" => ["list", :list],
        "object" => ["map", :map],
      }.each do |type, (name, space)|
        ir = described_class.load("type" => type)
        expect(ir.root.datatype.name).to eq(name)
        expect(ir.root.value_space.kind).to eq(space)
      end
    end

    it "carries annotations and unknown extensions in metadata" do
      ir = described_class.load(
        "type" => "string",
        "$id" => "https://example.test/s.json",
        "$anchor" => "root",
        "title" => "Name",
        "description" => "A name",
        "examples" => ["a"],
        "x-custom" => { "flag" => true },
      )
      metadata = ir.root.metadata
      expect(metadata[:$id]).to eq("https://example.test/s.json")
      expect(metadata[:$anchor]).to eq("root")
      expect(metadata[:title]).to eq("Name")
      expect(metadata[:examples]).to eq(["a"])
      expect(metadata[:pointer]).to eq("#")
      expect(metadata[:extra]).to eq("x-custom" => { "flag" => true })
    end
  end

  describe "identities and references" do
    it "builds x-identities entries and key hints" do
      ir = described_class.load(
        "type" => "object",
        "x-identities" => [
          { "kind" => "key", "name" => "invoice", "fields" => %w[id issuer] },
          { "kind" => "keyref", "name" => "ref", "fields" => ["ref"],
            "refer" => "invoice" },
        ],
        "properties" => {
          "code" => { "type" => "string", "x-unique" => true },
          "lines" => {
            "type" => "array",
            "items" => {
              "type" => "object",
              "x-key" => { "name" => "line-key", "fields" => ["no"] },
            },
          },
        },
      )
      root_identities = ir.root.identities.map(&:to_h)
      expect(root_identities.length).to eq(2)
      expect(root_identities[0][:kind]).to eq(:key)
      expect(root_identities[1][:refer]).to eq("invoice")
      expect(ir.root.properties["code"].identities.first.to_h)
        .to include(kind: :unique_hint, fields: ["code"])
      item_identities = ir.root.properties["lines"].items.identities
      expect(item_identities.first.name).to eq("line-key")
      expect(item_identities.first.fields).to eq(["no"])
    end

    it "resolves local $defs references lazily" do
      ir = described_class.load(
        "$defs" => {
          "money" => {
            "type" => "object",
            "properties" => { "amount" => { "type" => "number" } },
            "required" => ["amount"],
          },
        },
        "type" => "object",
        "properties" => { "total" => { "$ref" => "#/$defs/money" } },
      )
      ref_node = ir.root.properties["total"]
      expect(ref_node.kind).to eq(:ref)
      expect(ref_node.ref).to eq("#/$defs/money")
      resolved = ir.resolve_ref(ref_node.ref)
      expect(resolved.kind).to eq(:object)
      expect(resolved.properties["amount"].kind).to eq(:number)
      expect(ir.definition("money")).to equal(resolved)
      expect(ir.resolve_ref("#")).to equal(ir.root)
      expect(ir.root.properties["total"].resolved(ir)).to equal(resolved)
    end

    it "refuses remote references" do
      ir = described_class.load(
        "type" => "object",
        "properties" => { "x" => { "$ref" => "https://example.test/x.json" } },
      )
      expect { ir.resolve_ref("https://example.test/x.json") }
        .to raise_error(Canon::Schema::RemoteRefError, /remote/)
    end

    it "refuses $dynamicRef and malformed subschemas" do
      expect do
        described_class.load("type" => "object",
                             "$dynamicRef" => "#meta")
      end.to raise_error(Canon::Schema::InvalidSchemaError, /\$dynamicRef/)
      expect do
        described_class.load("type" => "object",
                             "properties" => { "a" => 7 })
      end.to raise_error(Canon::Schema::InvalidSchemaError, /object or boolean/)
      expect do
        described_class.load("properties" => { "a" => { "type" => "float" } })
      end.to raise_error(Canon::Schema::InvalidSchemaError, /float/)
    end

    it "raises for unresolved local refs" do
      ir = described_class.load(
        "type" => "object",
        "properties" => { "x" => { "$ref" => "#/$defs/missing" } },
      )
      expect { ir.resolve_ref("#/$defs/missing") }
        .to raise_error(Canon::Schema::InvalidSchemaError, /unresolved/)
    end
  end
end
