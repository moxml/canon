# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema::TypedXML do
  let(:xsd) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="order">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="amount" type="xs:decimal"/>
              <xs:element name="note" type="xs:string" minOccurs="0"
                          nillable="true" default="none"/>
              <xs:element name="line" minOccurs="0" maxOccurs="unbounded">
                <xs:complexType>
                  <xs:attribute name="id" type="xs:ID" use="required"/>
                  <xs:attribute name="qty" type="xs:integer" use="required"/>
                  <xs:attribute name="mode" type="xs:string" default="std"/>
                </xs:complexType>
              </xs:element>
            </xs:sequence>
            <xs:attribute name="version" type="xs:string" fixed="1"/>
          </xs:complexType>
          <xs:key name="line-key">
            <xs:selector xpath="line"/>
            <xs:field xpath="@id"/>
          </xs:key>
        </xs:element>
      </xs:schema>
    XSD
  end
  let(:ir) { Canon::Schema::XMLSchema.load(xsd) }

  def build(xml)
    described_class.build(xml, ir)
  end

  it "builds typed nodes with schema declarations and canonical simple values" do
    doc = build('<order version="1"><amount>1.00</amount>' \
                '<line id="a" qty="2"/></order>')
    expect(doc.format).to eq(:xml)
    expect(doc.valid?).to be(true)
    amount = doc.root.children.find { |child| child.name == "amount" }
    expect(amount.value).to eq(Rational(1))
    expect(amount.schema_node.datatype.name).to eq("xs:decimal")
    expect(doc.root.attributes["version"].raw_value).to eq("1")
    line = doc.root.children.find { |child| child.name == "line" }
    expect(line.attributes["mode"].defaulted?).to be(true)
    expect(line.attributes["mode"].raw_value).to eq("std")
  end

  it "reports required, type, fixed and unexpected violations" do
    doc = build('<order version="2"><amount>abc</amount><extra/>' \
                '<line id="a"/></order>')
    messages = doc.violations.map(&:message)
    expect(messages).to include(a_string_matching(/does not conform to decimal/))
    expect(messages).to include(a_string_matching(/required attribute 'qty'/))
    expect(messages).to include(a_string_matching(/fixed value/))
    expect(messages).to include(a_string_matching(/unexpected element 'extra'/))
  end

  it "validates nillable, xsi:nil content and duplicate IDs" do
    ns = 'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'
    nil_doc = build("<order #{ns}><amount>1</amount>" \
                    '<note xsi:nil="true"/></order>')
    expect(nil_doc.valid?).to be(true)
    expect(nil_doc.root.children[1].nilled?).to be(true)
    duplicate = build("<order><amount>1</amount>" \
                      '<line id="a" qty="1"/><line id="a" qty="2"/></order>')
    expect(duplicate.violations.map(&:keyword)).to include(:identity)
    content = build("<order #{ns}><amount>1</amount>" \
                    '<note xsi:nil="true">x</note></order>')
    expect(content.violations.map(&:keyword)).to include(:nil)
    bad_nil = build("<order #{ns}><amount>1</amount>" \
                    '<line id="a" qty="1" xsi:nil="true"/></order>')
    expect(bad_nil.valid?).to be(false)
  end

  it "checks key fields and duplicate identity values" do
    doc = build("<order><amount>1</amount>" \
                '<line id="a" qty="1"/><line id="b" qty="2"/></order>')
    expect(doc.valid?).to be(true)
    missing = build('<order><amount>1</amount><line qty="1"/></order>')
    expect(missing.violations.map(&:keyword)).to include(:required, :identity)
  end
end
