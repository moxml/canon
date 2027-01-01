# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema::XMLSchema::RelaxNG do
  let(:rng) do
    <<~RNG
      <grammar xmlns="http://relaxng.org/ns/structure/1.0"
               ns="urn:example:invoice"
               datatypeLibrary="http://www.w3.org/2001/XMLSchema-datatypes">
        <start>
          <ref name="invoice"/>
        </start>
        <define name="invoice">
          <element name="invoice">
            <attribute name="version"><data type="string"/></attribute>
            <attribute name="legacy"><text/></attribute>
            <optional>
              <attribute name="currency"><data type="token"/></attribute>
            </optional>
            <interleave>
              <element name="id"><data type="string"/></element>
              <element name="line">
                <attribute name="no"><data type="ID"/></attribute>
                <oneOrMore>
                  <element name="qty"><data type="integer"/></element>
                </oneOrMore>
              </element>
              <optional>
                <element name="note">
                  <mixed>
                    <text/>
                    <ref name="em"/>
                  </mixed>
                </element>
              </optional>
              <choice>
                <element name="card"><text/></element>
                <element name="bank"><text/></element>
              </choice>
            </interleave>
          </element>
        </define>
        <define name="em">
          <element name="em"><text/></element>
        </define>
      </grammar>
    RNG
  end
  let(:ir) { described_class.load(rng) }

  it "extracts grammar defines and the start pattern" do
    expect(ir.dialect).to eq("relax_ng")
    expect(ir.root.metadata[:target_namespace]).to eq("urn:example:invoice")
    expect(ir.root.metadata[:datatype_library])
      .to eq("http://www.w3.org/2001/XMLSchema-datatypes")
    expect(ir.definitions.keys).to eq(%w[invoice em])
    expect(ir.root.properties.keys).to eq(["start"])

    start = ir.root.properties["start"]
    expect(start.kind).to eq(:ref)
    expect(start.ref).to eq("define:invoice")
    expect(start.metadata[:define]).to eq("invoice")
  end

  # rubocop:disable-next RSpec/MultipleExpectations
  it "extracts interleave as unordered content and element typing" do
    invoice = ir.definition("invoice")
    expect(invoice.kind).to eq(:element)
    expect(invoice.name).to eq("invoice")
    expect(invoice.metadata[:namespace]).to eq("urn:example:invoice")
    expect(invoice.content_model.kind).to eq(:all)
    expect(invoice.content_model.unordered?).to be(true)

    children = invoice.content_model.children
    expect(children.map(&:name)).to eq(%w[id line note choice])
    id = children[0]
    expect(id.datatype.name).to eq("xs:string")
    line = children[1]
    expect(line.content_model.kind).to eq(:sequence)
    qty = line.content_model.children.first
    expect(qty.name).to eq("qty")
    expect(qty.cardinality.to_h).to eq(min: 1, max: nil)
    expect(qty.datatype.name).to eq("xs:integer")
    note = children[2]
    expect(note.cardinality.to_h).to eq(min: 0, max: 1)
    expect(note.metadata[:mixed]).to be(true)
    expect(note.content_model.children.map(&:kind)).to eq(%i[text ref])
    expect(note.content_model.children[1].ref).to eq("define:em")
    card = children[3]
    expect(card.kind).to eq(:group)
    expect(card.content_model.kind).to eq(:choice)
    expect(card.content_model.children.map(&:name)).to eq(%w[card bank])
  end

  it "extracts attributes, optional cardinality and datatypes" do
    invoice = ir.definition("invoice")
    version = invoice.properties["version"]
    expect(version.kind).to eq(:attribute)
    expect(version.cardinality.to_h).to eq(min: 1, max: 1)
    expect(version.datatype.name).to eq("xs:string")
    expect(version.metadata[:namespace]).to be_nil

    legacy = invoice.properties["legacy"]
    expect(legacy.datatype.name).to eq("xs:string")

    currency = invoice.properties["currency"]
    expect(currency.cardinality.to_h).to eq(min: 0, max: 1)
    expect(currency.datatype.name).to eq("xs:token")

    line = invoice.content_model.children.find { |c| c.name == "line" }
    no = line.properties["no"]
    expect(no.datatype.name).to eq("xs:ID")
    expect(no.identities.first.kind).to eq(:id)
    expect(line.identities.map(&:to_h)).to eq([
                                                { kind: :id, name: "no", fields: ["@no"], refer: nil },
                                              ])
  end

  it "extracts data params, value enumeration, list and wildcards" do
    derived = described_class.load(
      <<~RNG,
        <grammar xmlns="http://relaxng.org/ns/structure/1.0"
                 datatypeLibrary="http://www.w3.org/2001/XMLSchema-datatypes">
          <start>
            <element name="root">
              <attribute name="code">
                <data type="token">
                  <param name="pattern">[A-Z]+</param>
                  <param name="maxLength">4</param>
                </data>
              </attribute>
              <attribute name="kind">
                <value type="token">primary</value>
              </attribute>
              <attribute name="tags">
                <list><data type="token"/></list>
              </attribute>
              <element name="*">
                <anyName/>
                <zeroOrMore>
                  <element name="item"><text/></element>
                </zeroOrMore>
              </element>
            </element>
          </start>
        </grammar>
      RNG
    )
    root = derived.root.properties["root"]
    code = root.properties["code"]
    expect(code.datatype.name).to eq("xs:token")
    expect(code.facets).to include(pattern: "[A-Z]+", maxLength: 4)
    kind = root.properties["kind"]
    expect(kind.enum).to eq(["primary"])
    expect(kind.fixed_value).to eq("primary")
    tags = root.properties["tags"]
    expect(tags.datatype.derived_by).to eq(:list)
    expect(tags.datatype.value_space.kind).to eq(:list)
    item = root.content_model.children.first
    expect(item.name).to eq("*")
    expect(item.metadata[:wildcard]).to be(true)
    expect(item.content_model.children.first.cardinality.to_h)
      .to eq(min: 0, max: nil)
  end

  it "extracts xml:id and IDREF attributes and reports externalRef" do
    derived = described_class.load(
      <<~RNG,
        <grammar xmlns="http://relaxng.org/ns/structure/1.0"
                 xmlns:xml="http://www.w3.org/XML/1998/namespace"
                 datatypeLibrary="http://www.w3.org/2001/XMLSchema-datatypes">
          <start>
            <element name="doc">
              <attribute name="xml:id" ns="http://www.w3.org/XML/1998/namespace">
                <data type="ID"/>
              </attribute>
              <attribute name="ref"><data type="IDREF"/></attribute>
              <ref name="missing"/>
            </element>
          </start>
          <define name="other">
            <externalRef href="other.rng"/>
          </define>
        </grammar>
      RNG
    )
    doc = derived.root.properties["doc"]
    xml_id = doc.properties["xml:id"] || doc.properties["id"]
    expect(xml_id.identities.first.kind).to eq(:xml_id)
    expect(doc.properties["ref"].identities.first.kind).to eq(:idref)
    expect(doc.identities.map(&:kind)).to include(:xml_id, :idref)
  end

  it "supports a direct pattern root without grammar" do
    derived = described_class.load(
      '<element xmlns="http://relaxng.org/ns/structure/1.0" name="doc">' \
      "<group><element name=\"a\"><text/></element>" \
      "<element name=\"b\"><text/></element></group></element>",
    )
    start = derived.root.properties["start"]
    expect(start.kind).to eq(:element)
    expect(start.name).to eq("doc")
    expect(derived.root.properties["doc"]).to equal(start)
    expect(start.content_model.kind).to eq(:sequence)
  end

  it "round-trips extracted RELAX NG declarations through IR to_h/from_h" do
    expect(Canon::Schema::IR.from_h(ir.to_h)).to eq(ir)
  end

  it "refuses a document from another namespace" do
    expect do
      described_class.load('<schema xmlns="urn:other"/>')
    end.to raise_error(Canon::Schema::InvalidSchemaError, /RELAX NG/)
  end
end
