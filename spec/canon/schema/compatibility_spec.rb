# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema::Compatibility do
  def compat(old_schema, new_schema, **options)
    described_class.diff(old_schema, new_schema, **options)
  end

  def change_kinds(result)
    result.changes.map(&:kind)
  end

  describe "module surface" do
    it "compares identical schemas as equivalent and compatible" do
      schema = {
        "type" => "object",
        "properties" => { "id" => { "type" => "string" } },
        "required" => ["id"],
      }
      result = compat(schema, schema)
      expect(result.backward_verdict).to eq(:compatible)
      expect(result.forward_verdict).to eq(:compatible)
      expect(result.verdict).to eq(:compatible)
      expect(result.compatible?).to be(true)
      expect(result.incompatible?).to be(false)
      expect(result.unknown?).to be(false)
      expect(result.equivalent?).to be(true)
      expect(result.changes).to be_empty
      expect(result.dialect).to eq("json_schema")
      expect(result.verdict(:forward)).to eq(:compatible)
    end

    it "exposes compare as an alias and accepts JSON text and IR inputs" do
      old_ir = Canon::Schema.load_json_schema('{"type":"string"}')
      result = described_class.compare('{"type":"string"}', old_ir)
      expect(result).to be_a(described_class::Result)
      expect(result.equivalent?).to be(true)
    end

    it "rejects unsupported dialects and directions" do
      expect { described_class.load_schema({}, dialect: :parquet) }
        .to raise_error(Canon::Schema::InvalidSchemaError, /parquet/)
      result = compat({ "type" => "string" }, { "type" => "string" })
      expect { result.verdict(:sideways) }
        .to raise_error(Canon::Schema::InvalidSchemaError, /sideways/)
    end

    it "validates Change and Result invariants" do
      change = described_class::Change.new(
        kind: :required_added, impact: :narrowing, path: "/",
        schema_path: "", after: "id", keyword: :required,
        message: "required property 'id' added"
      )
      expect(change).to be_narrowing
      expect(change).to be_breaking_for_old
      expect(change).not_to be_breaking_for_new
      expect(change).not_to be_unknown
      expect(change.to_h).to include(kind: :required_added,
                                     impact: :narrowing)

      widening = described_class::Change.new(kind: :x, impact: :widening)
      unknown = described_class::Change.new(kind: :y, impact: :unknown)
      result = described_class::Result.new(
        changes: [change, widening], old_schema: nil, new_schema: nil,
        dialect: "json_schema"
      )
      expect(result.backward_verdict).to eq(:incompatible)
      expect(result.forward_verdict).to eq(:incompatible)
      expect(result.unknown?).to be(false)

      unknown_result = described_class::Result.new(
        changes: [unknown], old_schema: nil, new_schema: nil,
        dialect: "json_schema"
      )
      expect(unknown_result.backward_verdict).to eq(:unknown)
      expect(unknown_result.forward_verdict).to eq(:unknown)

      expect { described_class::Change.new(kind: :x, impact: :sideways) }
        .to raise_error(Canon::Schema::InvalidSchemaError, /sideways/)
    end
  end

  describe "JSON Schema type sets and values" do
    it "classifies type widening, narrowing and disjoint changes" do
      widen = compat({ "type" => "integer" }, { "type" => "number" })
      expect(change_kinds(widen)).to eq([:type_widened])
      expect(widen.backward_verdict).to eq(:compatible)
      expect(widen.forward_verdict).to eq(:incompatible)

      narrow = compat({ "type" => "number" }, { "type" => "integer" })
      expect(change_kinds(narrow)).to eq([:type_narrowed])
      expect(narrow.backward_verdict).to eq(:incompatible)
      expect(narrow.forward_verdict).to eq(:compatible)

      disjoint = compat({ "type" => "string" }, { "type" => "integer" })
      expect(change_kinds(disjoint)).to eq([:type_changed])
      expect(disjoint.backward_verdict).to eq(:incompatible)
      expect(disjoint.forward_verdict).to eq(:incompatible)
    end

    it "handles nullable union types and unconstrained schemas" do
      added_null = compat({ "type" => "string" },
                          { "type" => %w[string null] })
      expect(change_kinds(added_null)).to eq([:type_widened])
      expect(added_null.backward_verdict).to eq(:compatible)

      removed_null = compat({ "type" => %w[string null] },
                            { "type" => "string" })
      expect(change_kinds(removed_null)).to eq([:type_narrowed])

      constrained = compat({}, { "type" => "string" })
      expect(change_kinds(constrained)).to eq([:type_narrowed])
      expect(constrained.backward_verdict).to eq(:incompatible)

      released = compat({ "type" => "string" }, {})
      expect(change_kinds(released)).to eq([:type_widened])
      expect(released.forward_verdict).to eq(:incompatible)
    end

    it "compares enum and const value sets" do
      widened = compat(
        { "enum" => %w[a b] }, { "enum" => %w[a b c] }
      )
      expect(change_kinds(widened)).to eq([:enum_widened])
      expect(widened.backward_verdict).to eq(:compatible)
      expect(widened.forward_verdict).to eq(:incompatible)

      narrowed = compat(
        { "enum" => %w[a b c] }, { "enum" => %w[a b] }
      )
      expect(change_kinds(narrowed)).to eq([:enum_narrowed])
      expect(narrowed.backward_verdict).to eq(:incompatible)

      changed_const = compat({ "const" => "a" }, { "const" => "b" })
      expect(change_kinds(changed_const)).to eq([:const_changed])
      expect(changed_const).not_to be_compatible

      removed_enum = compat({ "enum" => %w[a b] }, {})
      expect(change_kinds(removed_enum)).to eq([:enum_removed])
      expect(removed_enum.backward_verdict).to eq(:compatible)

      added_enum = compat({}, { "enum" => %w[a b] })
      expect(change_kinds(added_enum)).to eq([:enum_added])
      expect(added_enum.forward_verdict).to eq(:compatible)
    end
  end

  describe "JSON Schema facets" do
    it "compares numeric bounds including exclusivity" do
      tightened = compat(
        { "type" => "number", "minimum" => 0 },
        { "type" => "number", "minimum" => 5 },
      )
      expect(change_kinds(tightened)).to eq([:minimum_tightened])
      expect(tightened.backward_verdict).to eq(:incompatible)
      expect(tightened.forward_verdict).to eq(:compatible)

      relaxed = compat(
        { "type" => "number", "maximum" => 10 },
        { "type" => "number", "maximum" => 20 },
      )
      expect(change_kinds(relaxed)).to eq([:maximum_relaxed])

      exclusive = compat(
        { "type" => "number", "minimum" => 0 },
        { "type" => "number", "minimum" => 0,
          "exclusiveMinimum" => 0 },
      )
      expect(change_kinds(exclusive)).to eq([:minimum_tightened])

      removed = compat(
        { "type" => "number", "exclusiveMaximum" => 10 },
        { "type" => "number" },
      )
      expect(change_kinds(removed)).to eq([:maximum_relaxed])
    end

    it "compares multipleOf relations and surfaces unknown multiples" do
      tightened = compat(
        { "type" => "integer", "multipleOf" => 2 },
        { "type" => "integer", "multipleOf" => 4 },
      )
      expect(change_kinds(tightened)).to eq([:multiple_of_tightened])

      relaxed = compat(
        { "type" => "integer", "multipleOf" => 4 },
        { "type" => "integer", "multipleOf" => 2 },
      )
      expect(change_kinds(relaxed)).to eq([:multiple_of_relaxed])

      unknown = compat(
        { "type" => "integer", "multipleOf" => 3 },
        { "type" => "integer", "multipleOf" => 5 },
      )
      expect(change_kinds(unknown)).to eq([:multiple_of_changed])
      expect(unknown.backward_verdict).to eq(:unknown)
    end

    it "compares string length, pattern and annotation facets" do
      min = compat(
        { "type" => "string", "minLength" => 1 },
        { "type" => "string", "minLength" => 3 },
      )
      expect(change_kinds(min)).to eq([:min_length_tightened])

      max = compat(
        { "type" => "string", "maxLength" => 5 },
        { "type" => "string" },
      )
      expect(change_kinds(max)).to eq([:max_length_relaxed])

      pattern_added = compat(
        { "type" => "string" }, { "type" => "string", "pattern" => "^A" }
      )
      expect(change_kinds(pattern_added)).to eq([:pattern_tightened])

      pattern_removed = compat(
        { "type" => "string", "pattern" => "^A" },
        { "type" => "string" },
      )
      expect(change_kinds(pattern_removed)).to eq([:pattern_relaxed])

      pattern_changed = compat(
        { "type" => "string", "pattern" => "^A" },
        { "type" => "string", "pattern" => "^B" },
      )
      expect(change_kinds(pattern_changed)).to eq([:pattern_changed])
      expect(pattern_changed.backward_verdict).to eq(:unknown)

      format_changed = compat(
        { "type" => "string", "format" => "date" },
        { "type" => "string", "format" => "date-time" },
      )
      expect(change_kinds(format_changed)).to eq([:format_changed])
      expect(format_changed.unknown?).to be(true)
    end
  end

  describe "JSON Schema objects" do
    let(:base) do
      {
        "type" => "object",
        "properties" => {
          "id" => { "type" => "string" },
          "note" => { "type" => "string" },
        },
        "required" => ["id"],
        "additionalProperties" => false,
      }
    end

    it "classifies required additions and removals" do
      added = Marshal.load(Marshal.dump(base))
      added["required"] << "note"
      result = compat(base, added)
      expect(change_kinds(result)).to include(:required_added)
      expect(result.backward_verdict).to eq(:incompatible)
      expect(result.forward_verdict).to eq(:compatible)

      removed = Marshal.load(Marshal.dump(base))
      removed["required"] = []
      released = compat(base, removed)
      expect(change_kinds(released)).to include(:required_removed)
      expect(released.backward_verdict).to eq(:compatible)
      expect(released.forward_verdict).to eq(:incompatible)
    end

    it "classifies property changes against additionalProperties" do
      added_optional = Marshal.load(Marshal.dump(base))
      added_optional["properties"]["extra"] = { "type" => "string" }
      result = compat(base, added_optional)
      expect(change_kinds(result)).to include(:property_added)
      expect(result.backward_verdict).to eq(:compatible)
      expect(result.forward_verdict).to eq(:incompatible)

      removed_optional = Marshal.load(Marshal.dump(base))
      removed_optional["properties"].delete("note")
      removed = compat(base, removed_optional)
      expect(change_kinds(removed)).to include(:property_removed)
      expect(removed.backward_verdict).to eq(:incompatible)
      expect(removed.forward_verdict).to eq(:compatible)
    end

    it "classifies property additions when additionalProperties allows them" do
      open_base = {
        "type" => "object",
        "properties" => { "id" => { "type" => "string" } },
      }
      new_schema = {
        "type" => "object",
        "properties" => {
          "id" => { "type" => "string" },
          "note" => { "type" => "string" },
        },
      }
      result = compat(open_base, new_schema)
      expect(change_kinds(result)).to include(:property_added,
                                              :type_narrowed)
      expect(result.backward_verdict).to eq(:incompatible)
      expect(result.forward_verdict).to eq(:compatible)
    end

    it "compares additionalProperties, unevaluatedProperties and propertyNames" do
      Marshal.load(Marshal.dump(base))
      opened = Marshal.load(Marshal.dump(base))
      opened.delete("additionalProperties")
      result = compat(base, opened)
      expect(change_kinds(result)).to include(:schema_widened)
      expect(result.backward_verdict).to eq(:compatible)
      expect(result.forward_verdict).to eq(:incompatible)

      with_names = Marshal.load(Marshal.dump(base))
      with_names["propertyNames"] = { "pattern" => "^[a-z]+$" }
      names_result = compat(base, with_names)
      expect(change_kinds(names_result)).to include(:property_names_added)
      expect(names_result.backward_verdict).to eq(:incompatible)
    end

    it "compares patternProperties and dependentRequired" do
      with_pattern = Marshal.load(Marshal.dump(base))
      with_pattern["additionalProperties"] = true
      with_pattern["patternProperties"] = { "^x-" => { "type" => "string" } }
      result = compat(base.merge("additionalProperties" => true), with_pattern)
      expect(change_kinds(result)).to include(:pattern_property_added,
                                              :type_narrowed)

      dependent = Marshal.load(Marshal.dump(base))
      dependent["dependentRequired"] = { "id" => ["note"] }
      dep_result = compat(base, dependent)
      expect(change_kinds(dep_result)).to include(:dependent_required_added)
      expect(dep_result.backward_verdict).to eq(:incompatible)
    end

    it "compares dependentSchemas and property facets" do
      dependent = Marshal.load(Marshal.dump(base))
      dependent["dependentSchemas"] = {
        "id" => { "properties" => { "note" => { "minLength" => 2 } } },
      }
      result = compat(base, dependent)
      expect(change_kinds(result)).to include(:dependent_schema_added)
      expect(result.backward_verdict).to eq(:incompatible)

      nested_old = Marshal.load(Marshal.dump(base))
      nested_new = Marshal.load(Marshal.dump(base))
      nested_new["properties"]["id"]["maxLength"] = 8
      nested = compat(nested_old, nested_new)
      expect(change_kinds(nested)).to include(:max_length_tightened)
      expect(nested.changes.find { |c| c.kind == :max_length_tightened }.path)
        .to eq("/id")
    end
  end

  describe "JSON Schema arrays" do
    it "compares items, min/max items and uniqueItems" do
      old_schema = {
        "type" => "array",
        "items" => { "type" => "string" },
        "minItems" => 1,
        "uniqueItems" => true,
      }
      new_schema = {
        "type" => "array",
        "items" => { "type" => "integer" },
        "minItems" => 2,
      }
      result = compat(old_schema, new_schema)
      expect(change_kinds(result)).to include(
        :type_changed, :min_items_tightened, :unique_items_relaxed
      )
      expect(result.backward_verdict).to eq(:incompatible)
      expect(result.forward_verdict).to eq(:incompatible)
    end

    it "compares prefixItems and contains constraints" do
      old_schema = {
        "type" => "array",
      }
      new_schema = {
        "type" => "array",
        "prefixItems" => [{ "type" => "string" }],
        "items" => { "type" => "string" },
        "contains" => { "minLength" => 2 },
      }
      result = compat(old_schema, new_schema)
      expect(change_kinds(result)).to include(:type_narrowed,
                                              :contains_added)
      expect(result.backward_verdict).to eq(:incompatible)

      no_contains = Marshal.load(Marshal.dump(new_schema))
      no_contains.delete("contains")
      removed = compat(new_schema, no_contains)
      expect(change_kinds(removed)).to include(:contains_removed)
      expect(removed.backward_verdict).to eq(:compatible)
    end
  end

  describe "JSON Schema combinators" do
    it "compares anyOf branch sets" do
      old_schema = {
        "anyOf" => [{ "type" => "string" }, { "type" => "integer" }],
      }
      widened = {
        "anyOf" => [{ "type" => "string" }, { "type" => "number" }],
      }
      result = compat(old_schema, widened)
      expect(change_kinds(result)).to eq([:any_of_widened])
      expect(result.backward_verdict).to eq(:compatible)
      expect(result.forward_verdict).to eq(:incompatible)

      narrowed = {
        "anyOf" => [{ "type" => "string" }, { "type" => "boolean" }],
      }
      narrowed_result = compat(old_schema, narrowed)
      expect(narrowed_result.backward_verdict).to eq(:incompatible)

      unknown_old = {
        "anyOf" => [{ "type" => "string", "pattern" => "^A" },
                    { "type" => "integer" }],
      }
      unknown = {
        "anyOf" => [{ "type" => "string", "pattern" => "^B" },
                    { "type" => "integer" }],
      }
      unknown_result = compat(unknown_old, unknown)
      expect(change_kinds(unknown_result)).to eq([:any_of_changed])
      expect(unknown_result.backward_verdict).to eq(:unknown)
    end

    it "handles anyOf added, removed and unconstrained branches" do
      added = compat({ "type" => "string" },
                     { "type" => "string",
                       "anyOf" => [{ "minLength" => 2 }] })
      expect(change_kinds(added)).to include(:any_of_added)

      noop = compat({ "type" => "string" },
                    { "type" => "string", "anyOf" => [{}] })
      expect(noop.equivalent?).to be(true)

      removed = compat({ "anyOf" => [{ "type" => "string" }] },
                       {})
      expect(change_kinds(removed)).to eq([:any_of_removed])
    end

    it "compares oneOf, allOf and not" do
      one_of_same = compat(
        { "oneOf" => [{ "type" => "string" }, { "type" => "integer" }] },
        { "oneOf" => [{ "type" => "string" }, { "type" => "integer" }] },
      )
      expect(one_of_same.equivalent?).to be(true)

      one_of_changed = compat(
        { "oneOf" => [{ "type" => "string" }, { "type" => "integer" }] },
        { "oneOf" => [{ "type" => "string" }, { "type" => "number" }] },
      )
      expect(change_kinds(one_of_changed)).to eq([:one_of_changed])
      expect(one_of_changed.backward_verdict).to eq(:unknown)

      all_of_added = compat(
        { "type" => "integer" },
        { "type" => "integer", "allOf" => [{ "minimum" => 0 }] },
      )
      expect(change_kinds(all_of_added)).to include(:all_of_added)

      all_of_narrowed = compat(
        { "allOf" => [{ "minimum" => 0 }, { "maximum" => 10 }] },
        { "allOf" => [{ "minimum" => 5 }, { "maximum" => 10 }] },
      )
      expect(change_kinds(all_of_narrowed)).to eq([:all_of_narrowed])
      expect(all_of_narrowed.backward_verdict).to eq(:incompatible)

      not_added = compat(
        { "type" => "integer" },
        { "type" => "integer", "not" => { "const" => 0 } },
      )
      expect(change_kinds(not_added)).to eq([:not_added])
      expect(not_added.backward_verdict).to eq(:incompatible)

      not_changed = compat(
        { "not" => { "type" => "string" } },
        { "not" => { "type" => "number" } },
      )
      expect(change_kinds(not_changed)).to eq([:not_changed])
      expect(not_changed.backward_verdict).to eq(:unknown)
    end
  end

  describe "JSON Schema references, identities and metadata" do
    it "resolves local $defs references and recursive schemas" do
      old_schema = {
        "$defs" => { "id" => { "type" => "string" } },
        "type" => "object",
        "properties" => { "id" => { "$ref" => "#/$defs/id" } },
      }
      new_schema = {
        "$defs" => { "id" => { "type" => "integer" } },
        "type" => "object",
        "properties" => { "id" => { "$ref" => "#/$defs/id" } },
      }
      result = compat(old_schema, new_schema)
      expect(change_kinds(result)).to eq([:type_changed])
      expect(result.backward_verdict).to eq(:incompatible)

      recursive = {
        "$defs" => {
          "node" => {
            "type" => "object",
            "properties" => {
              "name" => { "type" => "string" },
              "child" => { "$ref" => "#/$defs/node" },
            },
            "required" => ["name"],
          },
        },
        "$ref" => "#/$defs/node",
      }
      recursive_new = Marshal.load(Marshal.dump(recursive))
      recursive_new["$defs"]["node"]["required"] << "kind"
      recursive_new["$defs"]["node"]["properties"]["kind"] = {
        "type" => "string",
      }
      rec_result = compat(recursive, recursive_new)
      expect(change_kinds(rec_result)).to include(:required_added)
      expect(rec_result.backward_verdict).to eq(:incompatible)
    end

    it "refuses remote references as unknown changes" do
      old_schema = {
        "type" => "object",
        "properties" => {
          "x" => { "$ref" => "https://example.test/x.json" },
        },
      }
      result = compat(old_schema, old_schema)
      expect(change_kinds(result)).to eq([:unresolved_reference])
      expect(result.backward_verdict).to eq(:unknown)
      expect(result.unknown?).to be(true)
    end

    it "treats identity hint changes as neutral annotations" do
      old_schema = {
        "type" => "object",
        "properties" => {
          "id" => { "type" => "string" },
        },
      }
      new_schema = Marshal.load(Marshal.dump(old_schema))
      new_schema["properties"]["id"]["x-primary-key"] = true
      result = compat(old_schema, new_schema)
      expect(change_kinds(result)).to eq([:identity_added])
      expect(result.changes.first).to be_neutral
      expect(result.equivalent?).to be(true)
      expect(result.backward_verdict).to eq(:compatible)
    end
  end

  describe "XSD compatibility" do
    def xsd(body, **attributes)
      attrs = attributes.map { |key, value| "#{key}=\"#{value}\"" }
      attrs.unshift('xmlns:xs="http://www.w3.org/2001/XMLSchema"',
                    'xmlns:tns="urn:x"')
      attrs << 'targetNamespace="urn:x"'
      "<xs:schema #{attrs.join(' ')}>#{body}</xs:schema>"
    end

    let(:base) do
      xsd(<<~XML)
        <xs:element name="invoice" type="tns:InvoiceType"
                    xmlns:tns="urn:x"/>
        <xs:complexType name="InvoiceType">
          <xs:sequence>
            <xs:element name="id" type="xs:string"/>
            <xs:element name="note" type="xs:string" minOccurs="0"/>
          </xs:sequence>
          <xs:attribute name="version" type="xs:string" use="required"/>
        </xs:complexType>
      XML
    end

    it "detects XSD from source and compares identical schemas" do
      result = compat(base, base)
      expect(result.dialect).to eq("xsd")
      expect(result.equivalent?).to be(true)
      expect(result.backward_verdict).to eq(:compatible)
      expect(result.forward_verdict).to eq(:compatible)
    end

    it "classifies required and optional element changes" do
      optional_added = xsd(<<~XML)
        <xs:element name="invoice" type="tns:InvoiceType"
                    xmlns:tns="urn:x"/>
        <xs:complexType name="InvoiceType">
          <xs:sequence>
            <xs:element name="id" type="xs:string"/>
            <xs:element name="note" type="xs:string" minOccurs="0"/>
            <xs:element name="extra" type="xs:integer" minOccurs="0"/>
          </xs:sequence>
          <xs:attribute name="version" type="xs:string" use="required"/>
        </xs:complexType>
      XML
      result = compat(base, optional_added)
      expect(change_kinds(result)).to include(:element_added)
      expect(result.backward_verdict).to eq(:compatible)
      expect(result.forward_verdict).to eq(:incompatible)

      required_added = xsd(<<~XML)
        <xs:element name="invoice" type="tns:InvoiceType"
                    xmlns:tns="urn:x"/>
        <xs:complexType name="InvoiceType">
          <xs:sequence>
            <xs:element name="id" type="xs:string"/>
            <xs:element name="note" type="xs:string" minOccurs="0"/>
            <xs:element name="extra" type="xs:integer"/>
          </xs:sequence>
          <xs:attribute name="version" type="xs:string" use="required"/>
        </xs:complexType>
      XML
      required_result = compat(base, required_added)
      expect(change_kinds(required_result)).to include(:element_added)
      expect(required_result.backward_verdict).to eq(:incompatible)
      expect(required_result.forward_verdict).to eq(:incompatible)
    end

    # rubocop:disable-next RSpec/ExampleLength
    it "classifies occurrence, sequence/all and choice changes" do
      relaxed = xsd(<<~XML)
        <xs:element name="invoice" type="tns:InvoiceType"
                    xmlns:tns="urn:x"/>
        <xs:complexType name="InvoiceType">
          <xs:sequence>
            <xs:element name="id" type="xs:string" minOccurs="0"/>
            <xs:element name="note" type="xs:string" minOccurs="0"/>
          </xs:sequence>
          <xs:attribute name="version" type="xs:string" use="required"/>
        </xs:complexType>
      XML
      occurrence = compat(base, relaxed)
      expect(change_kinds(occurrence)).to include(:occurrence_widened)
      expect(occurrence.backward_verdict).to eq(:compatible)

      all = xsd(<<~XML)
        <xs:element name="invoice" type="tns:InvoiceType"
                    xmlns:tns="urn:x"/>
        <xs:complexType name="InvoiceType">
          <xs:all>
            <xs:element name="id" type="xs:string"/>
            <xs:element name="note" type="xs:string" minOccurs="0"/>
          </xs:all>
          <xs:attribute name="version" type="xs:string" use="required"/>
        </xs:complexType>
      XML
      to_all = compat(base, all)
      expect(change_kinds(to_all)).to include(:content_model_widened)
      expect(to_all.backward_verdict).to eq(:compatible)

      swapped = xsd(<<~XML)
        <xs:element name="invoice" type="tns:InvoiceType"
                    xmlns:tns="urn:x"/>
        <xs:complexType name="InvoiceType">
          <xs:sequence>
            <xs:element name="note" type="xs:string"/>
            <xs:element name="id" type="xs:string" minOccurs="0"/>
          </xs:sequence>
          <xs:attribute name="version" type="xs:string" use="required"/>
        </xs:complexType>
      XML
      order = compat(base, swapped)
      expect(change_kinds(order)).to include(:element_order_changed)
      expect(order.backward_verdict).to eq(:incompatible)

      choice_old = xsd('<xs:complexType name="T"><xs:choice>' \
                       '<xs:element name="a" type="xs:string"/>' \
                       "</xs:choice></xs:complexType>")
      choice_new = xsd('<xs:complexType name="T"><xs:choice>' \
                       '<xs:element name="a" type="xs:string"/>' \
                       '<xs:element name="b" type="xs:string"/>' \
                       "</xs:choice></xs:complexType>")
      branch = compat(choice_old, choice_new)
      expect(change_kinds(branch)).to include(:element_added)
      expect(branch.backward_verdict).to eq(:compatible)
      expect(branch.forward_verdict).to eq(:incompatible)
    end

    # rubocop:disable-next RSpec/ExampleLength
    it "classifies attribute cardinality, datatype and facets" do
      optional = xsd(<<~XML)
        <xs:element name="invoice" type="tns:InvoiceType"
                    xmlns:tns="urn:x"/>
        <xs:complexType name="InvoiceType">
          <xs:sequence>
            <xs:element name="id" type="xs:string"/>
            <xs:element name="note" type="xs:string" minOccurs="0"/>
          </xs:sequence>
          <xs:attribute name="version" type="xs:string" use="optional"/>
        </xs:complexType>
      XML
      attr = compat(base, optional)
      expect(change_kinds(attr)).to include(:occurrence_widened)
      expect(attr.backward_verdict).to eq(:compatible)

      facet_old = xsd('<xs:simpleType name="Code"><xs:restriction ' \
                      'base="xs:token"><xs:maxLength value="5"/>' \
                      "</xs:restriction></xs:simpleType>")
      facet_new = xsd('<xs:simpleType name="Code"><xs:restriction ' \
                      'base="xs:token"><xs:maxLength value="3"/>' \
                      '<xs:pattern value="[A-Z]+"/>' \
                      "</xs:restriction></xs:simpleType>")
      facets = compat(facet_old, facet_new)
      expect(change_kinds(facets)).to include(:max_length_tightened,
                                              :pattern_tightened)
      expect(facets.backward_verdict).to eq(:incompatible)

      widened_type = xsd('<xs:simpleType name="Num"><xs:restriction ' \
                         'base="xs:integer"/></xs:simpleType>')
      decimal_type = xsd('<xs:simpleType name="Num"><xs:restriction ' \
                         'base="xs:decimal"/></xs:simpleType>')
      widened = compat(widened_type, decimal_type)
      expect(change_kinds(widened)).to include(:datatype_widened)
      expect(widened.backward_verdict).to eq(:compatible)

      narrowed_type = xsd('<xs:simpleType name="Txt"><xs:restriction ' \
                          'base="xs:integer"/></xs:simpleType>')
      string_type = xsd('<xs:simpleType name="Txt"><xs:restriction ' \
                        'base="xs:string"/></xs:simpleType>')
      narrowed = compat(narrowed_type, string_type)
      expect(change_kinds(narrowed)).to include(:datatype_widened)
    end

    it "classifies wildcards, substitution groups, keys and namespaces" do
      wildcard_added = xsd(
        '<xs:complexType name="T"><xs:sequence>' \
        '<xs:any namespace="##other" processContents="strict" ' \
        'minOccurs="0"/></xs:sequence></xs:complexType>',
      )
      plain = xsd('<xs:complexType name="T"><xs:sequence/></xs:complexType>')
      result = compat(plain, wildcard_added)
      expect(change_kinds(result)).to include(:wildcard_added)
      expect(result.backward_verdict).to eq(:compatible)

      strict = xsd('<xs:complexType name="T"><xs:sequence>' \
                   '<xs:any namespace="##other" processContents="strict"/>' \
                   "</xs:sequence></xs:complexType>")
      lax = xsd('<xs:complexType name="T"><xs:sequence>' \
                '<xs:any namespace="##other" processContents="lax"/>' \
                "</xs:sequence></xs:complexType>")
      relaxed = compat(strict, lax)
      expect(change_kinds(relaxed)).to include(:wildcard_widened)

      keyed = xsd('<xs:complexType name="T"><xs:sequence>' \
                  '<xs:element name="id" type="xs:string"/></xs:sequence>' \
                  '<xs:key name="pk"><xs:selector xpath="tns:id"/>' \
                  '<xs:field xpath="."/></xs:key></xs:complexType>')
      unkeyed = xsd('<xs:complexType name="T"><xs:sequence>' \
                    '<xs:element name="id" type="xs:string"/></xs:sequence>' \
                    "</xs:complexType>")
      keys = compat(unkeyed, keyed)
      expect(change_kinds(keys)).to include(:identity_added)
      expect(keys.backward_verdict).to eq(:incompatible)

      other_ns = '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" ' \
                 'targetNamespace="urn:other"><xs:element name="a" ' \
                 'type="xs:string"/></xs:schema>'
      this_ns = '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
                '<xs:element name="a" type="xs:string"/></xs:schema>'
      ns_result = compat(this_ns, other_ns)
      expect(change_kinds(ns_result)).to include(:namespace_changed)
      expect(ns_result.backward_verdict).to eq(:incompatible)

      group_old = xsd('<xs:element name="a" type="xs:string"/>' \
                      '<xs:element name="b" type="xs:string" ' \
                      'substitutionGroup="tns:a"/>')
      group_new = xsd('<xs:element name="a" type="xs:string"/>' \
                      '<xs:element name="b" type="xs:string"/>')
      substitution = compat(group_old, group_new)
      expect(change_kinds(substitution))
        .to include(:substitution_group_removed)
      expect(substitution.backward_verdict).to eq(:incompatible)
    end
  end

  describe "DTD and RELAX NG compatibility" do
    it "compares DTD content models and attributes" do
      old_dtd = "<!ELEMENT invoice (id, note?)>" \
                "<!ELEMENT id (#PCDATA)>" \
                "<!ELEMENT note (#PCDATA)>" \
                "<!ATTLIST invoice version CDATA #REQUIRED>"
      new_dtd = "<!ELEMENT invoice (id, note?, extra?)>" \
                "<!ELEMENT id (#PCDATA)>" \
                "<!ELEMENT note (#PCDATA)>" \
                "<!ELEMENT extra (#PCDATA)>" \
                "<!ATTLIST invoice version CDATA #IMPLIED>"
      result = compat(old_dtd, new_dtd)
      expect(result.dialect).to eq("dtd")
      expect(change_kinds(result)).to include(:element_added,
                                              :occurrence_widened)
      expect(result.backward_verdict).to eq(:compatible)
      expect(result.forward_verdict).to eq(:incompatible)
    end

    it "compares RELAX NG patterns" do
      old_rng = <<~RNG
        <grammar xmlns="http://relaxng.org/ns/structure/1.0">
          <start><element name="doc"><interleave>
            <element name="a"><text/></element>
            <element name="b"><text/></element>
          </interleave></element></start>
        </grammar>
      RNG
      new_rng = <<~RNG
        <grammar xmlns="http://relaxng.org/ns/structure/1.0">
          <start><element name="doc"><group>
            <element name="a"><text/></element>
            <element name="b"><text/></element>
          </group></element></start>
        </grammar>
      RNG
      result = compat(old_rng, new_rng)
      expect(result.dialect).to eq("relax_ng")
      expect(result.backward_verdict).to eq(:incompatible)
      expect(result.forward_verdict).to eq(:compatible)
    end
  end

  describe ".render" do
    let(:result) do
      compat(
        { "type" => "object", "required" => ["id"] },
        {
          "type" => "object",
          "properties" => { "id" => { "type" => "string" } },
          "required" => ["id"],
        },
      )
    end

    it "renders unified text" do
      text = described_class.render(result, format: :unified)
      expect(text).to include("Compatibility:")
      expect(text).to include("Backward")
      expect(text).to include("Forward")
      expect(text).to include("Changes:")
      expect(text).to be_a(String)
    end

    it "renders JSON-ready data" do
      data = described_class.render(result, format: :json)
      expect(data).to be_a(Hash)
      expect(data[:dialect]).to eq("json_schema")
      expect(data[:changes]).to be_a(Array)
      expect(data).to have_key(:backward)
    end

    it "renders SARIF 2.1.0 results" do
      data = described_class.render(result, format: :sarif,
                                            source_uri: "schema.json")
      expect(data["$schema"])
        .to eq("https://json.schemastore.org/sarif-2.1.0.json")
      expect(data["version"]).to eq("2.1.0")
      run = data["runs"].first
      expect(run["tool"]["driver"]["version"]).to eq(Canon::VERSION)
      expect(run["results"]).not_to be_empty
      expect(run["results"].first["ruleId"])
        .to start_with("canon/schema-compatibility/")
      expect(run["properties"]["schemaDialect"]).to eq("json_schema")
    end

    it "rejects unknown output formats" do
      expect { described_class.render(result, format: :yaml) }
        .to raise_error(Canon::Schema::InvalidSchemaError, /yaml/)
    end
  end
end
