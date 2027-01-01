# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema::XMLSchema::DTD do
  let(:dtd) do
    <<~DTD
      <!ELEMENT invoice (id, line+, note?)>
      <!ATTLIST invoice version CDATA #REQUIRED
                        currency (USD|EUR) "USD"
                        code ID #IMPLIED>
      <!ELEMENT id (#PCDATA)>
      <!ELEMENT line EMPTY>
      <!ATTLIST line no ID #REQUIRED
                     parent IDREF #IMPLIED
                     status (a|b) #FIXED "a">
      <!ELEMENT note (#PCDATA|b|i)*>
      <!ATTLIST note xml:id ID #IMPLIED>
      <!ELEMENT mixed (choice1?, (seq1 | seq2)+)*>
      <!ELEMENT ANYTHING ANY>
      <!ENTITY ignored "value">
    DTD
  end
  let(:ir) { described_class.load(dtd) }

  it "extracts element content models and occurrences" do
    invoice = ir.root.properties["invoice"]
    expect(invoice.kind).to eq(:element)
    expect(invoice.content_model.kind).to eq(:sequence)
    expect(invoice.content_model.ordered?).to be(true)
    children = invoice.content_model.children
    expect(children.map(&:name)).to eq(%w[id line note])
    expect(children.map(&:kind)).to eq(%i[element element element])
    expect(children[0].cardinality.to_h).to eq(min: 1, max: 1)
    expect(children[1].cardinality.to_h).to eq(min: 1, max: nil)
    expect(children[2].cardinality.to_h).to eq(min: 0, max: 1)
  end

  it "extracts nested choices, sequences and cardinality" do
    mixed = ir.root.properties["mixed"]
    model = mixed.content_model
    expect(model.kind).to eq(:sequence)
    expect(model.cardinality.to_h).to eq(min: 0, max: nil)
    first = model.children[0]
    expect(first.kind).to eq(:element)
    expect(first.cardinality.to_h).to eq(min: 0, max: 1)
    group = model.children[1]
    expect(group.kind).to eq(:group)
    expect(group.content_model.kind).to eq(:choice)
    expect(group.content_model.children.map(&:name)).to eq(%w[seq1 seq2])
    expect(group.cardinality.to_h).to eq(min: 1, max: nil)
    expect(group.content_model.children.map { |c| c.cardinality.to_h })
      .to all(eq(min: 1, max: 1))
  end

  it "maps EMPTY, ANY and mixed content" do
    line = ir.root.properties["line"]
    expect(line.content_model.kind).to eq(:sequence)
    expect(line.content_model.children).to be_empty
    expect(line.metadata[:dtd_content]).to eq("EMPTY")

    anything = ir.root.properties["ANYTHING"]
    expect(anything.content_model.kind).to eq(:wildcard)
    expect(anything.content_model.namespace).to eq("#any")
    expect(anything.content_model.process_contents).to eq(:lax)

    note = ir.root.properties["note"]
    expect(note.content_model.kind).to eq(:choice)
    expect(note.content_model.cardinality.to_h).to eq(min: 0, max: nil)
    expect(note.metadata[:mixed]).to be(true)
    expect(note.content_model.children.map(&:kind)).to eq(%i[text element
                                                             element])
    expect(note.content_model.children.map(&:name))
      .to eq(["#PCDATA", "b", "i"])
  end

  it "extracts ATTLIST types, defaults, enumeration and identities" do
    invoice = ir.root.properties["invoice"]
    version = invoice.properties["version"]
    expect(version.cardinality.to_h).to eq(min: 1, max: 1)
    expect(version.metadata[:use]).to eq(:required)
    expect(version.datatype.name).to eq("xs:string")

    currency = invoice.properties["currency"]
    expect(currency.cardinality.to_h).to eq(min: 0, max: 1)
    expect(currency).to be_default
    expect(currency.default_value).to eq("USD")
    expect(currency.enum).to eq(%w[USD EUR])
    expect(currency.facets[:enumeration]).to eq(%w[USD EUR])
    expect(currency.datatype.name).to eq("xs:NMTOKEN")

    code = invoice.properties["code"]
    expect(code.datatype.name).to eq("xs:ID")
    expect(code.identities.first.kind).to eq(:id)
    expect(invoice.identities.map(&:to_h)).to eq([
                                                   { kind: :id, name: "code", fields: ["@code"], refer: nil },
                                                 ])
  end

  it "extracts #FIXED, IDREF and xml:id declarations" do
    line = ir.root.properties["line"]
    status = line.properties["status"]
    expect(status).to be_fixed
    expect(status.fixed_value).to eq("a")
    expect(status.enum).to eq(%w[a b])

    expect(line.identities.map(&:to_h)).to eq([
                                                { kind: :id, name: "no", fields: ["@no"], refer: nil },
                                                { kind: :idref, name: "parent", fields: ["@parent"], refer: nil },
                                              ])
    note = ir.root.properties["note"]
    expect(note.properties["xml:id"].identities.first.kind).to eq(:xml_id)
    expect(note.identities.map(&:kind)).to eq([:xml_id])
  end

  it "extracts an internal DTD subset from an XML document" do
    xml = <<~XML
      <?xml version="1.0"?>
      <!DOCTYPE invoice [
        <!ELEMENT invoice (id)>
        <!ELEMENT id (#PCDATA)>
        <!ATTLIST id value CDATA "x">
      ]>
      <invoice><id value="a"/></invoice>
    XML
    extracted = described_class.load(xml)
    expect(extracted.root.metadata[:root_element]).to eq("invoice")
    expect(extracted.root.properties.keys).to eq(["invoice", "id"])
    expect(extracted.root.properties["id"].properties["value"].default_value)
      .to eq("x")
  end

  it "records unsupported content models without crashing" do
    broken = described_class.load(
      "<!ELEMENT bad (a, | b)>",
    )
    element = broken.root.properties["bad"]
    expect(element.content_model).to be_nil
    expect(broken.root.metadata[:unsupported].first).to include("bad")
  end

  it "round-trips extracted DTD declarations through IR to_h/from_h" do
    expect(Canon::Schema::IR.from_h(ir.to_h)).to eq(ir)
  end
end
