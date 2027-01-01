# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XML schema adapters document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/xml-schema-adapters.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/xml-schema-adapters[")
  end

  it "documents the entry points, classes and boundaries" do
    %w[
      Canon::Schema::XMLSchema.load
      load_xsd load_dtd load_relax_ng load_relaxng
      Canon::Schema::XMLSchema.resolve
      Canon::Schema::IR
      Canon::Schema::Node
      Canon::Schema::ContentModel
      Canon::Schema::Cardinality
      Canon::Schema::Identity
      Canon::Schema::Datatype
      Canon::Validators::XsdValidator
      InvalidSchemaError
      :dialect :target_namespace :unsupported :datatype_library
      :namespaces :includes :imports
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "documents XSD extraction tokens" do
    %w[
      targetNamespace elementFormDefault attributeFormDefault
      xs:schema xs:element xs:complexType xs:simpleType
      xs:sequence xs:all xs:choice xs:any xs:group xs:attribute
      xs:complexContent xs:simpleContent xs:extension restriction
      mixed xs:key xs:unique xs:keyref xs:selector xs:field
      xs:include xs:import xsi:type substitutionGroup
      minOccurs maxOccurs minLength maxLength pattern enumeration
      whiteSpace minInclusive maxInclusive minExclusive maxExclusive
      totalDigits fractionDigits derived_by
      assert assertion alternative openContent defaultOpenContent
      defaultAttributes override
      :type :type_local :base :derivation :mixed :simple_content
      :any_attribute :group_ref :wildcard :namespace :process_contents
      :ref :member_types :substitution_group
      xs:string xs:integer xs:decimal xs:date xs:dateTime xs:duration
      xs:anyURI xs:ID xs:IDREF xs:IDREFS xs:base64Binary xs:hexBinary
      xs:QName :id :idref :xml_id
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "documents DTD and RELAX NG extraction tokens" do
    %w[
      <!ELEMENT <!ATTLIST <!ENTITY <!NOTATION
      EMPTY ANY #PCDATA #REQUIRED #IMPLIED #FIXED
      CDATA ID IDREF IDREFS NMTOKEN NMTOKENS ENTITY ENTITIES NOTATION
      xml:id :root_element :mixed
      http://relaxng.org/ns/structure/1.0
      http://www.w3.org/2001/XMLSchema-datatypes
      grammar start define div ref
      group interleave choice optional zeroOrMore oneOrMore
      mixed empty text data value list param
      name anyName nsName externalRef
      :sequence :all :choice :ordered :unordered
      :group :attribute :element :wildcard :ref
      :base :derivation :member_types :any_attribute
      :id :idref :xml_id
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "names the schema-wave issues and no-validation boundary" do
    %w[#543 #544 #545 #546 #550 #552].each do |issue|
      expect(doc).to include(issue)
    end
    expect(doc).to include("never fetch remote schema documents")
    expect(doc).to include("not validators")
  end
end
