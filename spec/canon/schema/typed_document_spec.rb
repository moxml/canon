# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema::TypedDocument do
  let(:schema_hash) do
    {
      "type" => "object",
      "$defs" => {
        "money" => {
          "type" => "object",
          "properties" => {
            "amount" => {
              "type" => "number", "minimum" => 0, "maximum" => 10_000,
              "multipleOf" => 0.01
            },
            "currency" => {
              "type" => "string", "pattern" => "^[A-Z]{3}$",
              "default" => "USD"
            },
          },
          "required" => ["amount"],
        },
      },
      "properties" => {
        "id" => {
          "type" => "string", "x-primary-key" => true,
          "minLength" => 1, "maxLength" => 16
        },
        "status" => {
          "enum" => %w[open closed], "default" => "open"
        },
        "version" => {
          "type" => "string", "const" => "v1"
        },
        "reference" => {
          "type" => "string", "fixed" => "INV"
        },
        "total" => { "$ref" => "#/$defs/money" },
        "tags" => {
          "type" => "array", "items" => { "type" => "string" },
          "uniqueItems" => true, "minItems" => 0, "maxItems" => 3
        },
        "pair" => {
          "type" => "array",
          "prefixItems" => [{ "type" => "string" }, { "type" => "integer" }],
          "contains" => { "type" => "integer" },
          "minContains" => 1,
        },
        "choice" => {
          "oneOf" => [{ "type" => "string" }, { "type" => "integer" }],
        },
        "either" => {
          "anyOf" => [{ "type" => "string" }, { "type" => "integer" }],
        },
        "both" => {
          "allOf" => [
            { "type" => "integer", "minimum" => 0 },
            { "type" => "integer", "maximum" => 10 },
          ],
        },
        "never" => { "not" => { "type" => "string" } },
        "nullable_note" => { "type" => %w[string null] },
        "note" => { "type" => %w[string null], "default" => nil },
        "amount" => { "type" => "number", "minimum" => 0 },
        "billing" => { "type" => "string" },
        "card" => { "type" => "string" },
      },
      "required" => ["id", "total"],
      "additionalProperties" => false,
      "dependentRequired" => { "card" => ["billing"] },
      "minProperties" => 1,
      "maxProperties" => 12,
    }
  end
  let(:schema) { Canon::Schema.load_json_schema(schema_hash) }
  let(:valid_data) do
    {
      "id" => "INV-1",
      "total" => { "amount" => 12.5 },
      "tags" => %w[a b],
      "pair" => ["x", 1],
      "choice" => 3,
      "either" => "y",
      "both" => 5,
      "never" => 7,
      "nullable_note" => nil,
      "version" => "v1",
      "reference" => "INV",
    }
  end

  def violation_keywords(doc)
    doc.violations.map(&:keyword)
  end

  describe ".build" do
    it "types a Ruby value tree against a schema IR" do
      doc = described_class.build(valid_data, schema)
      expect(doc.format).to eq(:json)
      expect(doc).to be_valid
      expect(doc.violations).to be_empty
      expect(doc.root.schema_node).to be_a(Canon::Schema::Node)
      expect(doc.root.tag).to eq(:mapping)
      expect(doc.root.ordering).to eq(:unordered)
      expect(doc.root.properties.keys).to include("id", "total", "status")
    end

    it "parses JSON text and accepts a schema Hash or Node" do
      doc = described_class.build('{"id":"INV-2","total":{"amount":1}}',
                                  schema_hash)
      expect(doc).to be_valid
      expect(doc.node_at("/id").value).to eq("INV-2")

      node = Canon::Schema::Node.new(
        kind: :object,
        properties: { "id" => Canon::Schema::Node.new(kind: :string) },
      )
      from_node = described_class.build({ "id" => "INV-3" }, node)
      expect(from_node).to be_valid
      expect(from_node.schema.dialect).to eq("inline")
    end

    it "rejects unsupported formats" do
      expect { described_class.build({}, schema, format: :xml) }
        .to raise_error(Canon::Schema::InvalidSchemaError, /xml/)
    end

    it "exposes typed paths, tags, datatypes and value spaces" do
      doc = described_class.build(valid_data, schema)
      id = doc.node_at("/id")
      expect(id.path).to eq("/id")
      expect(id.tag).to eq(:string)
      expect(id.datatype.name).to eq("xs:string")
      expect(id.value_space.kind).to eq(:string)
      expect(id).to be_explicit
      expect(id).not_to be_defaulted
      expect(id).to be_resolved
      expect(id).not_to be_nil
    end

    it "types nested objects and arrays with native tags" do
      doc = described_class.build(valid_data, schema)
      amount = doc.node_at("/total/amount")
      expect(amount.tag).to eq(:float)
      expect(amount.datatype.name).to eq("xs:decimal")
      expect(amount.value_space.kind).to eq(:decimal)
      expect(amount.value).to eq(12.5)

      tags = doc.node_at("/tags")
      expect(tags.tag).to eq(:sequence)
      expect(tags.ordering).to eq(:ordered)
      expect(tags.children.length).to eq(2)
      expect(tags.children[0].value).to eq("a")
      expect(tags.children[1].path).to eq("/tags/1")
    end

    it "materializes defaults and reports presence" do
      doc = described_class.build(valid_data, schema)
      status = doc.node_at("/status")
      expect(status.value).to eq("open")
      expect(status).to be_defaulted
      expect(status).not_to be_explicit
      expect(status).to be_resolved
      expect(status).not_to be_absent
      expect(status.raw_value).to be(Canon::Schema::UNDEFINED)

      currency = doc.node_at("/total/currency")
      expect(currency.value).to eq("USD")
      expect(currency).to be_defaulted
      expect(doc.node_at("/id").raw_value).to eq("INV-1")

      expect(doc.root.value).not_to have_key("status")
      expect(doc.root.resolved_value["status"]).to eq("open")
      expect(doc.root.resolved_value["total"]["currency"]).to eq("USD")
    end

    it "materializes an explicit nil default distinctly from absence" do
      doc = described_class.build(valid_data, schema)
      note = doc.node_at("/note")
      expect(note).to be_defaulted
      expect(note.value).to be_nil
      expect(note).to be_nil
      expect(note.schema_node.default?).to be(true)
      expect(note.schema_node.default_value).to be_nil
      expect(doc.root.resolved_value).to have_key("note")
    end

    it "flags missing required properties" do
      doc = described_class.build({ "total" => { "amount" => 1 } }, schema)
      expect(doc).not_to be_valid
      required = doc.violations.select { |v| v.keyword == :required }
      expect(required.map(&:path)).to eq([""])
      expect(required.first.message).to include("id")
    end

    it "flags required properties even when a default is materialized" do
      strict = Canon::Schema.load_json_schema(
        "type" => "object",
        "properties" => { "a" => { "type" => "string", "default" => "x" } },
        "required" => ["a"],
      )
      doc = described_class.build({}, strict)
      expect(doc.node_at("/a").value).to eq("x")
      expect(doc.node_at("/a")).to be_defaulted
      expect(violation_keywords(doc)).to include(:required)
    end

    it "rejects unexpected properties when additionalProperties is false" do
      doc = described_class.build(valid_data.merge("extra" => 1), schema)
      expect(doc).not_to be_valid
      found = doc.violations.find { |v| v.keyword == :additionalProperties }
      expect(found.path).to eq("")
      expect(found.schema_path).to eq("")
      expect(found.message).to include("extra")
      expect(doc.node_at("/extra").value).to eq(1)
    end
  end

  describe "validity annotations" do
    it "validates property types and accepts integers for number" do
      doc = described_class.build(
        valid_data.merge("amount" => 3, "id" => 9), schema
      )
      type_violations = doc.violations.select { |v| v.keyword == :type }
      expect(type_violations.map(&:path)).to eq(["/id"])
      expect(type_violations.first.message).to include("string")
      expect(type_violations.first.message).to include("integer")
      expect(doc.node_at("/amount").violations).to be_empty
    end

    it "applies enum, const and fixed constraints" do
      doc = described_class.build(
        valid_data.merge("status" => "pending", "version" => "v2",
                         "reference" => "OTHER"), schema
      )
      keywords = violation_keywords(doc)
      expect(keywords).to include(:enum, :const, :fixed)
      expect(doc.node_at("/status").violations.first.keyword).to eq(:enum)
      expect(doc.node_at("/version").violations.first.keyword).to eq(:const)
      expect(doc.node_at("/reference").violations.first.keyword).to eq(:fixed)
    end

    it "applies numeric facets" do
      doc = described_class.build(
        valid_data.merge("total" => { "amount" => 10_001 }),
        schema,
      )
      expect(doc.node_at("/total/amount").violations.map(&:keyword))
        .to include(:maximum)

      tight = Canon::Schema.load_json_schema(
        "type" => "number", "minimum" => 1, "maximum" => 5,
        "exclusiveMinimum" => 1, "exclusiveMaximum" => 5,
        "multipleOf" => 0.5
      )
      expect(described_class.build(1, tight).violations.map(&:keyword))
        .to include(:exclusiveMinimum)
      expect(described_class.build(5, tight).violations.map(&:keyword))
        .to include(:exclusiveMaximum)
      expect(described_class.build(2.3, tight).violations.map(&:keyword))
        .to include(:multipleOf)
      expect(described_class.build(4.5, tight)).to be_valid
    end

    it "applies string facets" do
      tight = Canon::Schema.load_json_schema(
        "type" => "string", "minLength" => 2, "maxLength" => 4,
        "pattern" => "^[A-Z]+$"
      )
      expect(described_class.build('"a"', tight).violations.map(&:keyword))
        .to include(:minLength)
      expect(described_class.build('"ABCDE"', tight).violations.map(&:keyword))
        .to include(:maxLength)
      expect(described_class.build('"ab"', tight).violations.map(&:keyword))
        .to include(:pattern)
      expect(described_class.build('"ABC"', tight)).to be_valid
    end

    it "applies array facets, prefixItems, items and contains" do
      doc = described_class.build(
        valid_data.merge("tags" => %w[a a b], "pair" => ["x", "bad"]),
        schema,
      )
      expect(doc.node_at("/tags").violations.map(&:keyword))
        .to include(:uniqueItems)
      expect(doc.node_at("/pair/1").violations.map(&:keyword))
        .to include(:type)

      limited = Canon::Schema.load_json_schema(
        "type" => "array",
        "items" => { "type" => "integer" },
        "minItems" => 1, "maxItems" => 2,
        "contains" => { "minimum" => 10 },
        "minContains" => 1, "maxContains" => 1
      )
      expect(described_class.build([], limited).violations.map(&:keyword))
        .to include(:minItems, :contains)
      expect(described_class.build([1, 2, 3], limited).violations.map(&:keyword))
        .to include(:maxItems)
      expect(described_class.build([1, 11, 12], limited).violations.map(&:keyword))
        .to include(:contains)
      expect(described_class.build([1, 11], limited)).to be_valid
    end

    it "applies object facets and dependentRequired" do
      doc = described_class.build(
        valid_data.merge("card" => "4111"), schema
      )
      expect(doc.node_at("").violations.map(&:keyword))
        .to include(:dependentRequired)
      expect(doc.violations.first.message).to include("billing")

      tiny = Canon::Schema.load_json_schema(
        "type" => "object", "maxProperties" => 1,
      )
      expect(described_class.build({ "a" => 1, "b" => 2 }, tiny)
        .violations.map(&:keyword)).to include(:maxProperties)
    end

    it "applies anyOf, oneOf, allOf and not combinators" do
      doc = described_class.build(
        valid_data.merge("choice" => 1.5, "either" => true,
                         "both" => 11, "never" => "text"), schema
      )
      expect(doc.node_at("/choice").violations.map(&:keyword))
        .to include(:oneOf)
      expect(doc.node_at("/either").violations.map(&:keyword))
        .to include(:anyOf)
      expect(doc.node_at("/both").violations.map(&:keyword))
        .to include(:allOf)
      expect(doc.node_at("/never").violations.map(&:keyword))
        .to include(:not)

      valid = described_class.build(valid_data, schema)
      expect(valid.node_at("/choice").violations).to be_empty
      expect(valid.node_at("/either").violations).to be_empty
      expect(valid.node_at("/both").violations).to be_empty
      expect(valid.node_at("/never").violations).to be_empty
    end

    it "validates patternProperties and additionalProperties schemas" do
      pattern = Canon::Schema.load_json_schema(
        "type" => "object",
        "patternProperties" => { "^x-" => { "type" => "string" } },
        "additionalProperties" => { "type" => "integer" },
      )
      doc = described_class.build({ "x-a" => "ok", "y" => "bad" }, pattern)
      expect(doc.node_at("/y").violations.first.keyword).to eq(:type)
      expect(doc.violations.map(&:schema_path)).to include("/additionalProperties")
    end

    it "resolves recursive $ref schemas" do
      recursive = Canon::Schema.load_json_schema(
        "$defs" => {
          "node" => {
            "type" => "object",
            "properties" => {
              "name" => { "type" => "string" },
              "children" => {
                "type" => "array",
                "items" => { "$ref" => "#/$defs/node" },
              },
            },
            "required" => ["name"],
          },
        },
        "$ref" => "#/$defs/node",
      )
      doc = described_class.build(
        { "name" => "root", "children" => [{ "name" => "leaf" }] },
        recursive,
      )
      expect(doc).to be_valid
      expect(doc.node_at("/children/0/name").value).to eq("leaf")
      bad = described_class.build(
        { "name" => "root", "children" => [{ "children" => [] }] },
        recursive,
      )
      expect(bad).not_to be_valid
      expect(bad.violations.map(&:keyword)).to include(:required)
    end

    it "refuses remote references while building" do
      remote = Canon::Schema.load_json_schema(
        "type" => "object",
        "properties" => { "x" => { "$ref" => "https://example.test/x.json" } },
      )
      expect { described_class.build({ "x" => 1 }, remote) }
        .to raise_error(Canon::Schema::RemoteRefError)
    end
  end

  describe "format-native typing" do
    it "types YAML documents with dates and timestamps" do
      yaml_schema = Canon::Schema.load_json_schema(
        "type" => "object",
        "properties" => {
          "issued" => { "type" => "string", "format" => "date" },
          "count" => { "type" => "integer" },
          "notes" => { "type" => "array", "items" => { "type" => "string" } },
        },
      )
      doc = described_class.build(
        "issued: 2024-01-02\ncount: 3\nnotes: [a, b]\n",
        yaml_schema, format: :yaml
      )
      expect(doc).to be_valid
      expect(doc.format).to eq(:yaml)
      issued = doc.node_at("/issued")
      expect(issued.value).to be_a(Date)
      expect(issued.tag).to eq(:date)
      expect(issued.datatype.name).to eq("xs:date")
      expect(issued.value_space.kind).to eq(:date)
      expect(issued.value_space.timezone).to eq(:prohibited)
    end

    it "types TOML tables, arrays and datetimes without rewriting values" do
      toml_schema = Canon::Schema.load_json_schema(
        "type" => "object",
        "properties" => {
          "title" => { "type" => "string" },
          "owner" => { "type" => "object" },
          "items" => { "type" => "array" },
        },
      )
      stamp = Canon::Toml::Datetime.new(
        kind: :offset, year: 1979, month: 5, day: 27, hour: 7, minute: 32,
        second: 0, offset_seconds: 0
      )
      local = Canon::Toml::Datetime.new(
        kind: :local, year: 1979, month: 5, day: 27, hour: 7, minute: 32,
        second: 0
      )
      doc = described_class.build(
        {
          "title" => "T",
          "owner" => { "name" => "x", "dob" => stamp, "local" => local },
          "items" => [{ "id" => 1 }],
        },
        toml_schema, format: :toml
      )
      expect(doc).to be_valid
      expect(doc.root.tag).to eq(:table)
      expect(doc.node_at("/owner").tag).to eq(:table)
      expect(doc.node_at("/items").tag).to eq(:array)
      expect(doc.node_at("/items/0").tag).to eq(:table)
      dob = doc.node_at("/owner/dob")
      expect(dob.tag).to eq(:date_time)
      expect(dob.value).to equal(stamp)
      expect(dob.datatype.name).to eq("xs:dateTime")
      expect(dob.value_space.kind).to eq(:date_time)
      expect(doc.node_at("/owner/local").value_space.timezone)
        .to eq(:prohibited)
    end

    it "parses TOML text when the TOML engine is available" do
      skip "teptris engine unavailable" unless Canon::Toml.available?

      toml_schema = Canon::Schema.load_json_schema(
        "type" => "object",
        "properties" => {
          "title" => { "type" => "string" },
          "owner" => { "type" => "object" },
        },
      )
      doc = described_class.build(
        "title = \"T\"\n[owner]\nname = \"x\"\n",
        toml_schema, format: :toml
      )
      expect(doc).to be_valid
      expect(doc.root.tag).to eq(:table)
      expect(doc.node_at("/owner/name").value).to eq("x")
    end
  end

  describe "round-trip and wire invariance" do
    it "round-trips typed documents through to_h/from_h" do
      doc = described_class.build(valid_data, schema)
      rebuilt = described_class.from_h(doc.to_h)
      expect(rebuilt).to eq(doc)
      expect(rebuilt).to be_valid
      expect(rebuilt.root.properties["id"]).to be_a(Canon::Schema::TypedNode)
      expect(rebuilt.violations).to eq(doc.violations)
    end

    it "round-trips invalid documents with violations" do
      doc = described_class.build(
        valid_data.merge("extra" => 1, "id" => 2), schema
      )
      rebuilt = described_class.from_h(doc.to_h)
      expect(rebuilt).to eq(doc)
      expect(rebuilt).not_to be_valid
      expect(rebuilt.violations.map(&:to_h))
        .to eq(doc.violations.map(&:to_h))
    end

    it "leaves canonical wire bytes and digests unchanged" do
      payload = '{"total":{"amount":12.5},"id":"INV-1"}'
      before_form = Canon::Json::JCS.canonicalize(payload)
      before_digest = Canon::Digest.digest(payload, :json)

      doc = described_class.build(payload, schema)
      expect(doc).to be_valid

      expect(Canon::Json::JCS.canonicalize(payload)).to eq(before_form)
      expect(Canon::Digest.digest(payload, :json)).to eq(before_digest)
      expect(doc.root.value).to eq(JSON.parse(payload))
    end

    it "escapes JSON Pointer special characters in instance paths" do
      escaped = Canon::Schema.load_json_schema(
        "type" => "object",
        "properties" => {
          "a/b" => { "type" => "string" },
          "c~d" => { "type" => "string" },
        },
      )
      doc = described_class.build({ "a/b" => "x", "c~d" => "y" }, escaped)
      expect(doc.node_at("/a~1b").value).to eq("x")
      expect(doc.node_at("/c~0d").value).to eq("y")
    end
  end
end
