# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema::XMLSchema do
  let(:xsd) do
    '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
      '<xs:element name="root" type="xs:string"/>' \
      "</xs:schema>"
  end
  let(:dtd) { "<!ELEMENT root (#PCDATA)>" }
  let(:rng) do
    '<grammar xmlns="http://relaxng.org/ns/structure/1.0">' \
      '<start><element name="root"><text/></element></start>' \
      "</grammar>"
  end

  describe ".load" do
    it "loads each dialect explicitly" do
      expect(described_class.load(xsd, dialect: :xsd).dialect).to eq("xsd")
      expect(described_class.load(dtd, dialect: :dtd).dialect).to eq("dtd")
      expect(described_class.load(rng, dialect: :relax_ng).dialect)
        .to eq("relax_ng")
    end

    it "detects the dialect when omitted" do
      expect(described_class.load(xsd).dialect).to eq("xsd")
      expect(described_class.load(dtd).dialect).to eq("dtd")
      expect(described_class.load(rng).dialect).to eq("relax_ng")
    end

    it "normalizes dialect spellings" do
      expect(described_class.normalize_dialect("relaxng")).to eq(:relax_ng)
      expect(described_class.normalize_dialect("rng")).to eq(:relax_ng)
      expect(described_class.normalize_dialect("XMLSchema")).to eq(:xsd)
      expect { described_class.normalize_dialect(:wsdl) }
        .to raise_error(Canon::Schema::InvalidSchemaError, /wsdl/)
    end

    it "exposes per-dialect loaders and the alias" do
      expect(described_class.load_xsd(xsd)).to be_a(Canon::Schema::IR)
      expect(described_class.load_dtd(dtd)).to be_a(Canon::Schema::IR)
      expect(described_class.load_relax_ng(rng))
        .to be_a(Canon::Schema::IR)
      expect(described_class.load_relaxng(rng))
        .to be_a(Canon::Schema::IR)
    end

    it "rejects non-String sources and unsupported dialects" do
      expect { described_class.load_dtd(nil) }
        .to raise_error(Canon::Schema::InvalidSchemaError)
      expect do
        described_class.load(xsd, dialect: :schematron)
      end.to raise_error(Canon::Schema::InvalidSchemaError, /schematron/)
    end
  end

  describe ".resolve" do
    it "resolves definitions, global elements and built-in datatypes" do
      ir = described_class.load_xsd(
        '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
        '<xs:element name="root" type="T"/>' \
        '<xs:complexType name="T"><xs:sequence>' \
        '<xs:element name="child" type="xs:integer"/>' \
        "</xs:sequence></xs:complexType></xs:schema>",
      )
      expect(described_class.resolve(ir, "T")).to be_a(Canon::Schema::Node)
      expect(described_class.resolve(ir, "root")).to be_a(Canon::Schema::Node)
      datatype = described_class.resolve(ir, "xs:integer")
      expect(datatype).to be_a(Canon::Schema::Datatype)
      expect(datatype.name).to eq("xs:integer")
      expect(described_class.resolve(ir, "missing")).to be_nil
      expect(described_class.resolve(ir, nil)).to be_nil
    end
  end

  it "does not implement document validation (delegated to engine validators)" do
    expect(described_class.singleton_methods).not_to include(:validate)
    expect(Canon::Validators::XsdValidator.singleton_methods)
      .to include(:validate!)
  end
end
