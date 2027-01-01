# frozen_string_literal: true

require "spec_helper"
require "date"

RSpec.describe Canon::Schema::AwareDiff do
  def fixture(name)
    File.read(File.join(__dir__, "../../fixtures/schema_aware", name))
  end

  def diff_fixture(left, right, _schema, schema_name, **options)
    described_class.diff(fixture(left), fixture(right),
                         schema: fixture(schema_name), **options)
  end

  def diff_node(result, dimension)
    result.differences.find { |diff| diff.dimension == dimension }
  end

  def validation_nodes(result)
    result.differences.select { |d| d.dimension == :schema_validation }
  end

  describe "fixture JSON schema-aware diff" do
    it "applies typed equality, schema defaults and keyed matching" do
      result = diff_fixture("order_a.json", "order_b.json",
                            "order.schema.json", "order.schema.json",
                            format: :json)
      expect(result.format).to eq(:json)
      expect(result.equivalent?).to be(false)
      value = result.differences.find { |d| d.path == "/lines/no=1/qty" }
      expect(value.identity_key).to eq("no=1")
      expect(value.schema_type).to eq("xs:integer")
      expect(value.schema_change_kind).to eq(:typed_value)
      order = diff_node(result, :element_order)
      expect(order.schema_change_kind).to eq(:order)
      expect(result.differences.map(&:path)).not_to include("/amount")
      expect(result.differences.map(&:path)).not_to include("/status")
    end

    it "reports unicode differences unless normalization is overridden" do
      default = diff_fixture("order_a.json", "order_b.json",
                             "order.schema.json", "order.schema.json",
                             format: :json)
      normalized = diff_fixture("order_a.json", "order_b.json",
                                "order.schema.json", "order.schema.json",
                                format: :json,
                                unicode_normalization: :nfc)
      expect(default.differences.map(&:path)).to include("/name")
      expect(normalized.differences.map(&:path)).not_to include("/name")
    end

    it "reports keyed reordering as moved differences in the semantic pipeline" do
      result = diff_fixture("order_a.json", "order_b.json",
                            "order.schema.json", "order.schema.json",
                            format: :json, algorithm: :semantic)
      moved = result.differences.select { |diff| diff.dimension == :moved }
      expect(moved.map(&:identity_key)).to contain_exactly("no=1", "no=2")
      expect(moved.map(&:schema_change_kind)).to all(eq(:moved))
      expect(moved.map(&:schema_required)).to all(be(false))
    end

    it "applies numeric tolerance overrides on typed numbers" do
      schema = {
        "type" => "object",
        "properties" => { "amount" => { "type" => "number" } },
      }
      exact = described_class.diff({ "amount" => 1.0 }, { "amount" => 1.005 },
                                   schema: schema, format: :json)
      tolerant = described_class.diff({ "amount" => 1.0 },
                                      { "amount" => 1.005 },
                                      schema: schema, format: :json,
                                      numeric_tolerance: 0.01)
      expect(exact.equivalent?).to be(false)
      expect(tolerant.equivalent?).to be(true)
    end

    it "uses match_by as an identity override where the schema has no key" do
      schema = {
        "type" => "array",
        "items" => {
          "type" => "object",
          "properties" => {
            "code" => { "type" => "string" },
            "qty" => { "type" => "integer" },
          },
        },
      }
      left = [{ "code" => "a", "qty" => 1 }, { "code" => "b", "qty" => 2 }]
      right = [{ "code" => "b", "qty" => 2 }, { "code" => "a", "qty" => 9 }]
      result = described_class.diff(left, right, schema: schema,
                                                 format: :json,
                                                 match_by: "code")
      value = diff_node(result, :typed_value)
      expect(value.path).to eq("/code=a/qty")
      expect(value.identity_key).to eq("code=a")
      expect(result.differences.map(&:path)).not_to include("/0", "/1")
    end

    it "flags schema-invalid fixtures and falls back to lexical comparison" do
      result = diff_fixture("order_invalid.json", "order_b.json",
                            "order.schema.json", "order.schema.json",
                            format: :json)
      expect(result.equivalent?).to be(false)
      validation = validation_nodes(result)
      expect(validation.map(&:schema_change_kind))
        .to include(:missing_required, :type_mismatch, :fixed_violation)
      fallback = diff_node(result, :typed_value)
      expect(fallback.schema_change_kind).to eq(:schema_invalid_value)
      expect(fallback.path).to eq("/amount")
    end

    it "keeps defaults, fixed values and absent-versus-empty distinct" do
      schema = {
        "type" => "object",
        "properties" => {
          "status" => { "type" => "string", "default" => "open" },
          "version" => { "type" => "string", "fixed" => "1" },
          "note" => { "type" => "string" },
        },
      }
      defaulted = described_class.diff({ "version" => "1" },
                                       { "version" => "1",
                                         "status" => "open" },
                                       schema: schema, format: :json)
      absent = described_class.diff({ "version" => "1" },
                                    { "version" => "1", "note" => "" },
                                    schema: schema, format: :json)
      fixed = described_class.diff({ "version" => "2" },
                                   { "version" => "1" },
                                   schema: schema, format: :json)
      expect(defaulted.equivalent?).to be(true)
      expect(absent.equivalent?).to be(false)
      expect(absent.differences.map(&:schema_change_kind))
        .to include(:unexpected_property)
      expect(fixed.differences.map(&:schema_change_kind))
        .to include(:fixed_violation)
    end
  end

  describe "fixture XML schema-aware diff" do
    it "treats xs:all content as unordered and xs:sequence as ordered" do
      all_result = diff_fixture("order_a.xml", "order_b.xml",
                                "all_order.xsd", "all_order.xsd")
      seq_result = diff_fixture("order_a.xml", "order_b.xml",
                                "sequence_order.xsd", "sequence_order.xsd")
      expect(all_result.equivalent?).to be(true)
      expect(seq_result.equivalent?).to be(false)
      order = diff_node(seq_result, :element_order)
      expect(order.schema_annotations).to include(
        schema_path: "/elements/order",
        schema_change_kind: :order,
      )
      expect(seq_result.differences.map(&:schema_change_kind))
        .to include(:order)
    end

    it "reports semantic sequence reorder as moved differences" do
      result = diff_fixture("order_a.xml", "order_b.xml",
                            "sequence_order.xsd", "sequence_order.xsd",
                            algorithm: :semantic)
      moved = result.differences.select { |diff| diff.dimension == :moved }
      expect(moved.map(&:schema_change_kind)).to all(eq(:moved))
      expect(moved.map { |diff| diff.node1.name })
        .to contain_exactly("note", "amount")
    end

    it "matches repeated XML elements by xs:key identity" do
      result = diff_fixture("invoice_a.xml", "invoice_b.xml",
                            "invoice.xsd", "invoice.xsd")
      value = diff_node(result, :typed_value)
      expect(value.path).to eq("/invoice/line[@id=a]/@qty")
      expect(value.identity_key).to eq("@id=a")
      expect(value.schema_type).to eq("xs:integer")
      expect(value.schema_required).to be(true)
      order = diff_node(result, :element_order)
      expect(order.schema_annotations).to include(
        schema_path: "/elements/invoice",
        schema_change_kind: :order,
      )
    end

    it "uses match_by as a manual identity override without schema keys" do
      schema = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="list"><xs:complexType><xs:sequence>
            <xs:element name="line" maxOccurs="unbounded"><xs:complexType>
              <xs:attribute name="id" use="required" type="xs:string"/>
              <xs:attribute name="qty" use="required" type="xs:integer"/>
            </xs:complexType></xs:element>
          </xs:sequence></xs:complexType></xs:element>
        </xs:schema>
      XSD
      left = '<list><line id="a" qty="1"/><line id="b" qty="2"/></list>'
      right = '<list><line id="b" qty="2"/><line id="a" qty="9"/></list>'
      result = described_class.diff(left, right, schema: schema,
                                                 match_by: "@id")
      value = diff_node(result, :typed_value)
      expect(value.identity_key).to eq("id=a")
      expect(value.path).to include("line[id=a]")
    end

    it "reports schema-invalid XML input and lexical fallback" do
      result = diff_fixture("invalid.xml", "order_b.xml",
                            "sequence_order.xsd", "sequence_order.xsd")
      expect(result.equivalent?).to be(false)
      messages = validation_nodes(result).map(&:reason)
      expect(messages).to include(a_string_matching(/required|minimum/))
      expect(messages).to include(a_string_matching(/decimal/))
      fallback = result.differences.find do |diff|
        diff.schema_change_kind == :schema_invalid_value
      end
      expect(fallback.reason).to include("lexical fallback")
    end

    it "handles fixed values, nillable and nil versus empty" do
      xsd = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="note" nillable="true" type="xs:string"/>
        </xs:schema>
      XSD
      ns = 'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'
      nil_doc = "<note #{ns} xsi:nil=\"true\"/>"
      same = described_class.diff(nil_doc, nil_doc, schema: xsd)
      empty = described_class.diff(nil_doc, "<note/>", schema: xsd)
      not_nillable = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="note" type="xs:string"/>
        </xs:schema>
      XSD
      invalid = described_class.diff(nil_doc, "<note/>", schema: not_nillable)
      expect(same.equivalent?).to be(true)
      expect(diff_node(empty, :nil_mismatch).schema_change_kind).to eq(:nil_mismatch)
      expect(invalid.differences.map(&:schema_change_kind))
        .to include(:value_semantics)
    end

    it "handles choice, substitution and xsi:type alternatives" do
      choice = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="pay"><xs:complexType><xs:choice>
            <xs:element name="card" type="xs:token"/>
            <xs:element name="cash" type="xs:decimal"/>
          </xs:choice></xs:complexType></xs:element>
        </xs:schema>
      XSD
      choice_result = described_class.diff(
        "<pay><card>VISA</card></pay>", "<pay><cash>10</cash></pay>",
        schema: choice
      )
      substitution = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="item" type="xs:string"/>
          <xs:element name="special" type="xs:string" substitutionGroup="item"/>
          <xs:element name="list"><xs:complexType><xs:sequence>
            <xs:element ref="item" maxOccurs="unbounded"/>
          </xs:sequence></xs:complexType></xs:element>
        </xs:schema>
      XSD
      sub_result = described_class.diff(
        "<list><item>a</item></list>", "<list><special>a</special></list>",
        schema: substitution
      )
      xsi = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="value" type="xs:anyType"/>
          <xs:simpleType name="StrType"><xs:restriction base="xs:string"/></xs:simpleType>
          <xs:simpleType name="IntType"><xs:restriction base="xs:integer"/></xs:simpleType>
        </xs:schema>
      XSD
      ns = 'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:t="urn:test"'
      type_result = described_class.diff(
        "<value #{ns} xsi:type=\"t:StrType\">1</value>",
        "<value #{ns} xsi:type=\"t:IntType\">1</value>",
        schema: xsi,
      )
      expect(diff_node(choice_result, :choice_mismatch).schema_change_kind)
        .to eq(:choice_mismatch)
      expect(diff_node(sub_result, :schema_alternative).schema_change_kind)
        .to eq(:substitution)
      expect(diff_node(type_result, :schema_type_change).schema_change_kind)
        .to eq(:type_change)
    end

    it "builds typed instances from DTD and RELAX NG schemas" do
      rng = <<~RNG
        <element name="order" xmlns="http://relaxng.org/ns/structure/1.0"
                 datatypeLibrary="http://www.w3.org/2001/XMLSchema-datatypes">
          <attribute name="id"><data type="integer"/></attribute>
          <element name="amount"><data type="decimal"/></element>
        </element>
      RNG
      equal = described_class.diff(
        '<order id="1"><amount>1.0</amount></order>',
        '<order id="01"><amount>1.00</amount></order>',
        schema: rng,
      )
      changed = described_class.diff(
        '<order id="1"><amount>1.0</amount></order>',
        '<order id="1"><amount>2.0</amount></order>',
        schema: rng,
      )
      dtd = <<~DTD
        <!ELEMENT order (amount)>
        <!ELEMENT amount (#PCDATA)>
        <!ATTLIST order version CDATA #FIXED "1">
      DTD
      dtd_result = described_class.diff(
        '<order version="1"><amount>1</amount></order>',
        '<order version="2"><amount>1</amount></order>',
        schema: dtd,
      )
      expect(equal.equivalent?).to be(true)
      expect(diff_node(changed, :typed_value).schema_type).to eq("xs:decimal")
      expect(dtd_result.differences.map(&:schema_change_kind))
        .to include(:fixed_violation)
    end
  end

  describe "YAML and TOML typed instances" do
    it "compares YAML fixtures under the JSON Schema binding" do
      result = diff_fixture("order_a.yaml", "order_b.yaml",
                            "order.schema.json", "order.schema.json",
                            format: :yaml)
      expect(result.format).to eq(:yaml)
      expect(diff_node(result, :typed_value).identity_key).to eq("no=1")
      expect(result.differences.map(&:schema_change_kind))
        .to include(:order, :typed_value)
    end

    it "parses TOML fixtures when the TOML engine is available" do
      skip "teptris gem not available in this bundle" unless Canon::Toml.available?

      result = diff_fixture("order_a.toml", "order_b.toml",
                            "order.schema.json", "order.schema.json",
                            format: :toml)
      expect(result.format).to eq(:toml)
      expect(diff_node(result, :typed_value).identity_key).to eq("no=1")
    end

    it "compares TOML native temporal types via typed instances" do
      schema = {
        "type" => "object",
        "properties" => {
          "when" => { "type" => "string", "format" => "date-time" },
        },
      }
      utc = Canon::Toml::Datetime.new(kind: :offset, year: 1979, month: 5,
                                      day: 27, hour: 7, minute: 32,
                                      second: 0, offset_seconds: 0)
      plus = Canon::Toml::Datetime.new(kind: :offset, year: 1979, month: 5,
                                       day: 27, hour: 8, minute: 32,
                                       second: 0, offset_seconds: 3600)
      local = Canon::Toml::Datetime.new(kind: :local, year: 1979, month: 5,
                                        day: 27, hour: 7, minute: 32,
                                        second: 0)
      same = described_class.diff({ "when" => utc }, { "when" => plus },
                                  schema: schema, format: :toml)
      mixed = described_class.diff({ "when" => utc }, { "when" => local },
                                   schema: schema, format: :toml)
      expect(same.equivalent?).to be(true)
      expect(mixed.equivalent?).to be(false)
    end
  end

  describe "Comparison pipeline integration" do
    it "routes both DOM and semantic algorithms through the typed model" do
      xsd = fixture("all_order.xsd")
      left = fixture("order_a.xml")
      right = fixture("order_b.xml")
      dom = Canon::Comparison.equivalent?(left, right, schema: xsd, verbose: true)
      semantic = Canon::Comparison.equivalent?(
        left, right, schema: xsd, diff_algorithm: :semantic, verbose: true
      )
      expect(dom).to be_a(Canon::Comparison::ComparisonResult)
      expect(dom.algorithm).to eq(:dom)
      expect(semantic.algorithm).to eq(:semantic)
      expect(dom.equivalent?).to be(true)
      expect(semantic.equivalent?).to be(true)
    end

    it "leaves schema-less comparison output unchanged" do
      left = fixture("order_a.xml")
      right = fixture("order_b.xml")
      plain = Canon::Comparison.equivalent?(left, right, verbose: true)
      expect(plain.equivalent?).to be(false)
      expect(plain.differences).to all(satisfy { |diff| !diff.schema_annotated? })
      expect(plain.differences.map(&:to_h).flat_map(&:keys))
        .not_to include(:schema_path, :schema_type, :schema_required,
                        :identity_key, :schema_change_kind)
    end

    it "honors manual override sources from match and profile hashes" do
      schema = {
        "type" => "object",
        "properties" => { "amount" => { "type" => "number" } },
      }
      left = { "amount" => 1.0 }
      right = { "amount" => 1.005 }
      matched = Canon::Comparison.equivalent?(
        left, right, schema: schema, format: :json,
                     match: { numeric_tolerance: 0.01 }
      )
      profiled = Canon::Comparison.equivalent?(
        left, right, schema: schema, format: :json,
                     profile: { numeric_tolerance: 0.01 }
      )
      expect(matched).to be(true)
      expect(profiled).to be(true)
    end

    it "passes schema annotations through DiffNode to_h and equality" do
      schema = {
        "type" => "object",
        "properties" => { "amount" => { "type" => "number" } },
      }
      result = described_class.diff({ "amount" => 1 },
                                    { "amount" => 2 },
                                    schema: schema, format: :json)
      node = result.differences.first
      hash = node.to_h
      expect(node.schema_annotated?).to be(true)
      expect(node.schema_required?).to be(false)
      expect(node.schema_optional?).to be(true)
      expect(hash[:schema_path]).to eq("/properties/amount")
      expect(hash[:schema_type]).to eq("xs:decimal")
      expect(hash[:schema_change_kind]).to eq(:typed_value)
    end
  end
end
