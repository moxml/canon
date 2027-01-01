# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema::XMLSchema::XSD do
  let(:xsd) do
    <<~XML
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="urn:example:invoice"
                 xmlns:tns="urn:example:invoice"
                 elementFormDefault="qualified"
                 attributeFormDefault="unqualified"
                 version="1.0">
        <xs:element name="invoice" type="tns:InvoiceType"/>
        <xs:complexType name="InvoiceType" mixed="false">
          <xs:sequence>
            <xs:element name="id" type="xs:string"/>
            <xs:element name="issueDate" type="xs:date" minOccurs="0"/>
            <xs:element name="line" type="tns:LineType" maxOccurs="unbounded"/>
            <xs:element name="note" minOccurs="0" nillable="true"/>
            <xs:choice minOccurs="0">
              <xs:element name="card" type="xs:token"/>
              <xs:element name="bank" type="xs:token"/>
            </xs:choice>
            <xs:any namespace="##other" processContents="lax" minOccurs="0"/>
          </xs:sequence>
          <xs:attribute name="version" type="xs:string" use="required"
                        fixed="1.0"/>
          <xs:attribute name="currency" type="tns:CurrencyCode"/>
          <xs:key name="lineKey">
            <xs:selector xpath="tns:line"/>
            <xs:field xpath="@no"/>
          </xs:key>
          <xs:keyref name="lineRef" refer="tns:lineKey">
            <xs:selector xpath="tns:line"/>
            <xs:field xpath="@parent"/>
          </xs:keyref>
        </xs:complexType>
        <xs:complexType name="LineType">
          <xs:all>
            <xs:element name="qty" type="xs:integer"/>
            <xs:element name="price" type="xs:decimal"
                        default="0.00"/>
          </xs:all>
          <xs:attribute name="no" type="xs:ID" use="required"/>
          <xs:attribute name="parent" type="xs:IDREF"/>
          <xs:attribute name="legacy" use="prohibited"/>
          <xs:anyAttribute namespace="##other" processContents="lax"/>
        </xs:complexType>
        <xs:simpleType name="CurrencyCode">
          <xs:restriction base="xs:token">
            <xs:pattern value="[A-Z]{3}"/>
            <xs:enumeration value="USD"/>
            <xs:enumeration value="EUR"/>
            <xs:whiteSpace value="collapse"/>
          </xs:restriction>
        </xs:simpleType>
        <xs:simpleType name="CodeList">
          <xs:list itemType="xs:token"/>
        </xs:simpleType>
        <xs:simpleType name="CodeOrNumber">
          <xs:union memberTypes="xs:token xs:integer"/>
        </xs:simpleType>
      </xs:schema>
    XML
  end
  let(:ir) { described_class.load(xsd) }

  it "reads schema metadata and global elements" do
    metadata = ir.root.metadata
    expect(metadata[:target_namespace]).to eq("urn:example:invoice")
    expect(metadata[:element_form_default]).to eq(:qualified)
    expect(metadata[:attribute_form_default]).to eq(:unqualified)
    expect(metadata[:namespaces]).to include(
      "xs" => "http://www.w3.org/2001/XMLSchema",
      "tns" => "urn:example:invoice",
    )
    expect(metadata[:version]).to eq("1.0")

    expect(ir.root.kind).to eq(:schema)
    expect(ir.root.properties.keys).to eq(["invoice"])
    invoice = ir.root.properties["invoice"]
    expect(invoice.kind).to eq(:element)
    expect(invoice.name).to eq("invoice")
    expect(invoice.metadata[:namespace]).to eq("urn:example:invoice")
    expect(invoice.metadata[:type]).to eq("tns:InvoiceType")
    expect(invoice.metadata[:type_local]).to eq("InvoiceType")
    expect(invoice.cardinality.to_h).to eq(min: 1, max: 1)
  end

  it "extracts complexType ordered content models and occurrences" do
    definition = ir.definition("InvoiceType")
    expect(definition.kind).to eq(:complex_type)
    model = definition.content_model
    expect(model.kind).to eq(:sequence)
    expect(model.ordered?).to be(true)
    children = model.children
    expect(children.map(&:name)).to eq(
      ["id", "issueDate", "line", "note", nil, "any"],
    )
    expect(children[0].cardinality.to_h).to eq(min: 1, max: 1)
    expect(children[1].cardinality.to_h).to eq(min: 0, max: 1)
    expect(children[2].cardinality.to_h).to eq(min: 1, max: nil)
    expect(children[3].cardinality.to_h).to eq(min: 0, max: 1)
    choice = children[4]
    expect(choice.kind).to eq(:group)
    expect(choice.content_model.kind).to eq(:choice)
    expect(choice.content_model.children.map(&:name)).to eq(%w[card bank])
    any = children[5]
    expect(any.kind).to eq(:wildcard)
    expect(any.metadata[:namespace]).to eq("##other")
    expect(any.metadata[:process_contents]).to eq(:lax)
  end

  it "extracts xs:all as unordered content and simple-type element data" do
    line = ir.definition("LineType")
    expect(line.content_model.kind).to eq(:all)
    expect(line.content_model.unordered?).to be(true)
    qty = line.content_model.children.find { |child| child.name == "qty" }
    expect(qty.datatype.name).to eq("xs:integer")
    expect(qty.datatype.value_space.kind).to eq(:integer)
    price = line.content_model.children.find { |child| child.name == "price" }
    expect(price.datatype.name).to eq("xs:decimal")
    expect(price).to be_default
    expect(price.default_value).to eq("0.00")
  end

  it "extracts attributes, cardinality, defaults, fixed values and facets" do
    invoice = ir.definition("InvoiceType")
    version = invoice.properties["version"]
    expect(version.kind).to eq(:attribute)
    expect(version.cardinality.to_h).to eq(min: 1, max: 1)
    expect(version.metadata[:use]).to eq(:required)
    expect(version.fixed_value).to eq("1.0")
    expect(version.datatype.name).to eq("xs:string")

    currency = invoice.properties["currency"]
    expect(currency.cardinality.to_h).to eq(min: 0, max: 1)
    expect(currency.datatype.name).to eq("xs:token")
    expect(currency.datatype.facets).to include(
      pattern: "[A-Z]{3}",
      enumeration: %w[USD EUR],
      whiteSpace: :collapse,
    )
    expect(currency.enum).to eq(%w[USD EUR])

    legacy = ir.definition("LineType").properties["legacy"]
    expect(legacy.cardinality.to_h).to eq(min: 0, max: 0)
    expect(legacy.metadata[:use]).to eq(:prohibited)
    expect(ir.definition("LineType").metadata[:any_attribute])
      .to include(namespace: "##other", process_contents: :lax)
  end

  it "extracts ID, IDREF and xml:id identities" do
    line = ir.definition("LineType")
    expect(line.identities.map(&:to_h)).to eq([
                                                { kind: :id, name: "no", fields: ["@no"], refer: nil },
                                                { kind: :idref, name: "parent", fields: ["@parent"], refer: nil },
                                              ])
    expect(line.properties["no"].identities.first.kind).to eq(:id)
    expect(line.properties["parent"].identities.first.kind).to eq(:idref)

    xml_id = described_class.load(
      '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
      '<xs:element name="doc"><xs:complexType><xs:attribute ' \
      'ref="xml:id" use="optional"/></xs:complexType></xs:element>' \
      "</xs:schema>",
    )
    doc = xml_id.root.properties["doc"]
    expect(doc.metadata[:mixed]).to be(false)
  end

  it "extracts xs:key, xs:unique and xs:keyref with selector and fields" do
    identities = ir.definition("InvoiceType").identities
    key = identities.find { |identity| identity.kind == :key }
    expect(key.name).to eq("lineKey")
    expect(key.selector).to eq("tns:line")
    expect(key.fields).to eq(["@no"])
    expect(key.to_h).to include(selector: "tns:line")

    keyref = identities.find { |identity| identity.kind == :keyref }
    expect(keyref.name).to eq("lineRef")
    expect(keyref.refer).to eq("lineKey")
    expect(keyref.selector).to eq("tns:line")
    expect(keyref.fields).to eq(["@parent"])
  end

  it "extracts list and union simple types" do
    list_type = ir.definition("CodeList")
    expect(list_type.kind).to eq(:simple_type)
    expect(list_type.datatype.derived_by).to eq(:list)
    expect(list_type.datatype.value_space.kind).to eq(:list)
    expect(list_type.datatype.value_space.items.first.kind).to eq(:token)

    union_type = ir.definition("CodeOrNumber")
    expect(union_type.datatype.derived_by).to eq(:union)
    expect(union_type.datatype.value_space.kind).to eq(:union)
    expect(union_type.metadata[:member_types]).to eq(%w[xs:token xs:integer])
    expect(union_type.datatype.value_space.items.map(&:kind))
      .to eq(%i[token integer])
  end

  it "extracts simpleContent extension and complexContent derivation" do
    derived = described_class.load(
      <<~XML,
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:x" xmlns:tns="urn:x">
          <xs:complexType name="Base">
            <xs:sequence><xs:element name="id" type="xs:string"/></xs:sequence>
            <xs:attribute name="version" type="xs:string"/>
          </xs:complexType>
          <xs:complexType name="Extended">
            <xs:complexContent>
              <xs:extension base="tns:Base">
                <xs:sequence>
                  <xs:element name="note" type="xs:string" minOccurs="0"/>
                </xs:sequence>
              </xs:extension>
            </xs:complexContent>
          </xs:complexType>
          <xs:complexType name="Amount">
            <xs:simpleContent>
              <xs:extension base="xs:decimal">
                <xs:attribute name="currency" type="xs:token"
                              use="required"/>
              </xs:extension>
            </xs:simpleContent>
          </xs:complexType>
        </xs:schema>
      XML
    )
    extended = derived.definition("Extended")
    expect(extended.metadata[:base]).to eq("tns:Base")
    expect(extended.metadata[:derivation]).to eq(:extension)
    expect(extended.content_model.children.map(&:name)).to eq(["note"])

    amount = derived.definition("Amount")
    expect(amount.metadata[:simple_content]).to be(true)
    expect(amount.datatype.name).to eq("xs:decimal")
    expect(amount.datatype.value_space.kind).to eq(:decimal)
    expect(amount.properties["currency"].cardinality.to_h)
      .to eq(min: 1, max: 1)
  end

  it "extracts substitution groups, abstract and mixed declarations" do
    derived = described_class.load(
      <<~XML,
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:x" xmlns:tns="urn:x">
          <xs:element name="payment" type="xs:string" abstract="true"/>
          <xs:element name="card" type="xs:string"
                      substitutionGroup="tns:payment"/>
          <xs:complexType name="Mixed" mixed="true">
            <xs:sequence minOccurs="0" maxOccurs="unbounded">
              <xs:element name="b" type="xs:string"/>
            </xs:sequence>
          </xs:complexType>
        </xs:schema>
      XML
    )
    payment = derived.root.properties["payment"]
    expect(payment.metadata[:abstract]).to be(true)
    card = derived.root.properties["card"]
    expect(card.metadata[:substitution_group]).to eq("tns:payment")
    expect(card.metadata[:substitution_group_local]).to eq("payment")
    mixed = derived.definition("Mixed")
    expect(mixed.metadata[:mixed]).to be(true)
    expect(mixed.content_model.cardinality.to_h).to eq(min: 0, max: nil)
  end

  it "records unsupported XSD 1.1 constructs and includes explicitly" do
    derived = described_class.load(
      <<~XML,
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:x">
          <xs:include schemaLocation="common.xsd"/>
          <xs:import namespace="urn:y"
                     schemaLocation="https://example.test/y.xsd"/>
          <xs:complexType name="T">
            <xs:assert test="true()"/>
            <xs:openContent mode="interleave">
              <xs:any namespace="##any"/>
            </xs:openContent>
          </xs:complexType>
        </xs:schema>
      XML
    )
    metadata = derived.root.metadata
    expect(metadata[:includes]).to eq([
                                        { kind: "include", location: "common.xsd" },
                                      ])
    expect(metadata[:imports]).to eq([
                                       { namespace: "urn:y",
                                         location: "https://example.test/y.xsd" },
                                     ])
    expect(metadata[:unsupported]).to include("assert", "openContent")
  end

  it "round-trips extracted XSD declarations through IR to_h/from_h" do
    expect(Canon::Schema::IR.from_h(ir.to_h)).to eq(ir)
  end

  it "refuses malformed XSD source" do
    expect { described_class.load("<xs:schema><element") }
      .to raise_error(Canon::Schema::InvalidSchemaError, /invalid XML/)
    expect do
      described_class.load('<schema xmlns="urn:other"><element name="a"/></schema>')
    end.to raise_error(Canon::Schema::InvalidSchemaError, /XSD schema/)
    expect do
      described_class.load(
        '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
        "<xs:element/></xs:schema>",
      )
    end.to raise_error(Canon::Schema::InvalidSchemaError, /no name or ref/)
    expect do
      described_class.load(
        '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
        '<xs:element name="a"><xs:complexType><xs:sequence>' \
        '<xs:element name="b" minOccurs="3" maxOccurs="1"/>' \
        "</xs:sequence></xs:complexType></xs:element></xs:schema>",
      )
    end.to raise_error(Canon::Schema::InvalidSchemaError, /occurrence/)
  end
end
