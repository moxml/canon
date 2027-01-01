# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Schema do
  describe "module surface" do
    it "defines the layer table L0 through L4" do
      expect(described_class::LAYERS.keys).to eq(%i[l0 l1 l2 l3 l4])
      expect(described_class::LAYERS[:l0]).to include("canonical")
      expect(described_class::LAYERS[:l4]).to include("policy")
      expect(described_class::LAYERS).to be_frozen
    end

    it "names the supported JSON Schema dialect" do
      expect(described_class::JSON_SCHEMA_2020_12)
        .to eq("https://json-schema.org/draft/2020-12/schema")
    end

    it "exposes the error taxonomy rooted at Canon::Error" do
      expect(described_class::Error.superclass).to eq(Canon::Error)
      expect(described_class::InvalidSchemaError).to be < described_class::Error
      expect(described_class::UnsupportedDialectError)
        .to be < described_class::Error
      expect(described_class::RemoteRefError).to be < described_class::Error
    end

    it "delegates load_json_schema and typed_document" do
      ir = described_class.load_json_schema("type" => "string")
      expect(ir).to be_a(described_class::IR)

      doc = described_class.typed_document('"abc"', ir)
      expect(doc).to be_a(described_class::TypedDocument)
      expect(doc).to be_valid
    end
  end

  describe "Cardinality" do
    it "validates bounds and answers occurrence queries" do
      card = described_class::Cardinality.new(min: 1, max: 3)
      expect(card.min).to eq(1)
      expect(card.max).to eq(3)
      expect(card).to be_required
      expect(card).not_to be_optional
      expect(card).not_to be_unbounded
      expect(card.allows?(1)).to be(true)
      expect(card.allows?(3)).to be(true)
      expect(card.allows?(4)).to be(false)
      expect(card.allows?(0)).to be(false)
      expect(card.to_s).to eq("1..3")
    end

    it "supports unbounded maxima and rebuilds from a hash" do
      card = described_class::Cardinality.new(min: 0)
      expect(card).to be_optional
      expect(card).to be_unbounded
      expect(card.to_s).to eq("0..*")
      expect(described_class::Cardinality.from_h(card.to_h)).to eq(card)
    end

    it "rejects invalid bounds" do
      expect { described_class::Cardinality.new(min: -1) }
        .to raise_error(described_class::InvalidSchemaError)
      expect { described_class::Cardinality.new(min: 2, max: 1) }
        .to raise_error(described_class::InvalidSchemaError)
      expect { described_class::Cardinality.new(max: 1.5) }
        .to raise_error(described_class::InvalidSchemaError)
    end
  end

  describe "ContentModel" do
    it "normalizes ordered/unordered aliases and answers kind queries" do
      sequence = described_class::ContentModel.new(kind: :ordered)
      expect(sequence.kind).to eq(:sequence)
      expect(sequence).to be_ordered
      expect(sequence).not_to be_unordered

      all = described_class::ContentModel.new(kind: :unordered)
      expect(all.kind).to eq(:all)
      expect(all).to be_unordered
      expect(all).not_to be_ordered

      choice = described_class::ContentModel.new(kind: :choice)
      expect(choice).to be_choice
      wildcard = described_class::ContentModel.new(
        kind: :wildcard, namespace: "urn:example", process_contents: "lax",
      )
      expect(wildcard).to be_wildcard
      expect(wildcard.namespace).to eq("urn:example")
      expect(wildcard.process_contents).to eq(:lax)
    end

    it "rejects unknown kinds and processContents values" do
      expect { described_class::ContentModel.new(kind: :shuffle) }
        .to raise_error(described_class::InvalidSchemaError)
      expect do
        described_class::ContentModel.new(kind: :wildcard,
                                          process_contents: "bogus")
      end.to raise_error(described_class::InvalidSchemaError)
    end

    it "round-trips nested particles" do
      leaf = described_class::Node.new(kind: :element, name: "item")
      model = described_class::ContentModel.new(
        kind: :sequence,
        children: [leaf],
        cardinality: described_class::Cardinality.new(min: 0, max: 2),
      )
      expect(described_class::ContentModel.from_h(model.to_h)).to eq(model)
    end
  end

  describe "Identity" do
    it "defaults xml:id identity fields to @xml:id" do
      identity = described_class::Identity.new(kind: :xml_id)
      expect(identity.fields).to eq(["@xml:id"])
      expect(described_class::Identity.from_h(identity.to_h)).to eq(identity)
    end

    it "supports XSD key/keyref/unique and key hints" do
      key = described_class::Identity.new(kind: :key, name: "pk",
                                          fields: ["@id"])
      keyref = described_class::Identity.new(kind: :keyref, name: "fk",
                                             fields: ["@ref"],
                                             refer: "pk")
      hint = described_class::Identity.new(kind: :key_hint, name: "id",
                                           fields: ["id"])
      expect(key.to_h).to eq(kind: :key, name: "pk", fields: ["@id"],
                             refer: nil)
      expect(keyref.refer).to eq("pk")
      expect(hint.kind).to eq(:key_hint)
    end

    it "rejects unknown identity kinds" do
      expect { described_class::Identity.new(kind: :fingerprint) }
        .to raise_error(described_class::InvalidSchemaError)
    end
  end

  describe "ValueSpace" do
    it "normalizes kind names and validates timezones" do
      space = described_class::ValueSpace.new(kind: "date-time",
                                              timezone: "required",
                                              lexical: false)
      expect(space.kind).to eq(:date_time)
      expect(space.timezone).to eq(:required)
      expect(space).to be_temporal
      expect(space).not_to be_numeric
      expect(space.lexical_fallback?).to be(false)
      expect(described_class::ValueSpace.from_h(space.to_h)).to eq(space)
    end

    it "supports union and list member spaces" do
      space = described_class::ValueSpace.new(
        kind: :union,
        items: [described_class::ValueSpace.new(kind: :integer),
                described_class::ValueSpace.new(kind: :string)],
      )
      expect(space.items.map(&:kind)).to eq(%i[integer string])
      expect(described_class::ValueSpace.from_h(space.to_h)).to eq(space)
    end

    it "rejects unknown kinds and timezone values" do
      expect { described_class::ValueSpace.new(kind: :blob) }
        .to raise_error(described_class::InvalidSchemaError)
      expect do
        described_class::ValueSpace.new(kind: :date_time, timezone: :sometimes)
      end.to raise_error(described_class::InvalidSchemaError)
    end
  end

  describe "Datatype" do
    it "exposes facets and round-trips" do
      datatype = described_class::Datatype.new(
        name: "xs:string",
        base: "xs:anySimpleType",
        derived_by: :restriction,
        value_space: described_class::ValueSpace.new(kind: :string),
        facets: { minLength: 1, pattern: "^[A-Z]+$" },
      )
      expect(datatype.facet(:minLength)).to eq(1)
      expect(datatype.facet("pattern")).to eq("^[A-Z]+$")
      expect(described_class::Datatype.from_h(datatype.to_h)).to eq(datatype)
    end

    it "validates name and derivation" do
      expect { described_class::Datatype.new(name: "") }
        .to raise_error(described_class::InvalidSchemaError)
      expect { described_class::Datatype.new(name: "x", derived_by: :magic) }
        .to raise_error(described_class::InvalidSchemaError)
    end
  end

  describe "Node" do
    it "represents XML constructs without loss" do
      xml_element = described_class::Node.new(
        kind: :element,
        name: "invoice",
        path: "/element",
        children: [
          described_class::Node.new(kind: :attribute, name: "id"),
          described_class::Node.new(kind: :text, name: "text"),
          described_class::Node.new(kind: :namespace, name: "inv"),
        ],
        content_model: described_class::ContentModel.new(kind: :sequence),
        cardinality: described_class::Cardinality.new(min: 1, max: 1),
        nillable: true,
        default: "fallback",
        identities: [
          described_class::Identity.new(kind: :key, name: "invoice-key",
                                        fields: ["@id"]),
          described_class::Identity.new(kind: :xml_id, name: "xml-id"),
        ],
        datatype: described_class::Datatype.new(name: "xs:string"),
        ordering: :ordered,
        metadata: { namespace: "urn:example:invoice" },
      )
      expect(described_class::Node.from_h(xml_element.to_h)).to eq(xml_element)
      expect(xml_element.children.map(&:kind)).to eq(%i[attribute text
                                                        namespace])
    end

    it "represents YAML and TOML constructs without loss" do
      yaml_mapping = described_class::Node.new(
        kind: :mapping,
        path: "/yaml",
        properties: {
          "tagged" => described_class::Node.new(kind: :scalar,
                                                metadata: { tag: "!!str" }),
          "items" => described_class::Node.new(
            kind: :sequence,
            items: described_class::Node.new(kind: :scalar),
          ),
        },
        metadata: { multi_doc: true },
        ordering: :unordered,
      )
      expect(described_class::Node.from_h(yaml_mapping.to_h))
        .to eq(yaml_mapping)

      toml_table = described_class::Node.new(
        kind: :table,
        path: "/toml",
        properties: {
          "owner" => described_class::Node.new(
            kind: :inline_table,
            datatype: described_class::Datatype.new(
              name: "xs:dateTime",
              value_space: described_class::ValueSpace.new(
                kind: :date_time, timezone: :optional,
              ),
            ),
          ),
          "items" => described_class::Node.new(kind: :array_of_tables),
          "dotted.key" => described_class::Node.new(kind: :dotted_key),
        },
        ordering: :unordered,
      )
      expect(described_class::Node.from_h(toml_table.to_h)).to eq(toml_table)
    end

    it "distinguishes absent, nil and present default/fixed/const declarations" do
      absent = described_class::Node.new(kind: :string)
      expect(absent.default?).to be(false)
      expect(absent.default_value).to be_nil
      expect(absent.fixed?).to be(false)
      expect(absent.const?).to be(false)
      expect(absent.to_h).not_to have_key(:default)

      explicit_nil = described_class::Node.new(kind: :string, default: nil)
      expect(explicit_nil.default?).to be(true)
      expect(explicit_nil.default_value).to be_nil
      expect(explicit_nil.to_h).to have_key(:default)

      fixed = described_class::Node.new(kind: :string, fixed: "v1")
      expect(fixed.fixed?).to be(true)
      expect(fixed.fixed_value).to eq("v1")
      expect(described_class::Node.from_h(fixed.to_h)).to eq(fixed)
    end

    it "answers kind/ordering probes and resolves local refs" do
      any_node = described_class::Node.new(kind: :any)
      never_node = described_class::Node.new(kind: :never)
      expect(any_node).to be_any
      expect(never_node).to be_never

      target = described_class::Node.new(kind: :object, path: "/$defs/target")
      ref = described_class::Node.new(kind: :ref, ref: "#/$defs/target")
      ir = described_class::IR.new(dialect: "inline", root: target,
                                   definitions: { "target" => target })
      expect(ref).to be_reference
      expect(ref.resolved(ir)).to equal(target)
      expect(target.resolved(ir)).to equal(target)
    end

    it "coerces nested node hashes in from_h" do
      node = described_class::Node.new(
        kind: :object,
        properties: { "a" => described_class::Node.new(kind: :string) },
        items: described_class::Node.new(kind: :integer),
      )
      rebuilt = described_class::Node.from_h(node.to_h)
      expect(rebuilt.properties["a"]).to be_a(described_class::Node)
      expect(rebuilt.items).to be_a(described_class::Node)
      expect(rebuilt).to eq(node)
    end

    it "rejects malformed declarations" do
      expect { described_class::Node.new(kind: "") }
        .to raise_error(described_class::InvalidSchemaError)
      expect { described_class::Node.new(kind: :string, properties: []) }
        .to raise_error(described_class::InvalidSchemaError)
      expect { described_class::Node.new(kind: :string, ordering: :shuffled) }
        .to raise_error(described_class::InvalidSchemaError)
      expect { described_class::Node.new(kind: :string, metadata: []) }
        .to raise_error(described_class::InvalidSchemaError)
    end
  end

  describe "IR" do
    it "resolves local definition references and finds nodes by path" do
      prop = described_class::Node.new(kind: :string, path: "/properties/name",
                                       name: "name")
      root = described_class::Node.new(kind: :object, path: "",
                                       properties: { "name" => prop })
      ir = described_class::IR.new(
        dialect: described_class::JSON_SCHEMA_2020_12,
        root: root,
        definitions: { "name" => prop },
      )
      expect(ir.definition("name")).to equal(prop)
      expect(ir.resolve_ref("#/$defs/name")).to equal(prop)
      expect(ir.resolve_ref("#")).to equal(root)
      expect(ir.node_at("/properties/name")).to equal(prop)
      expect(ir.node_at("name")).to equal(prop)
      expect(ir.resolve_node(described_class::Node.new(
                               kind: :ref, ref: "#/$defs/name",
                             ))).to equal(prop)
    end

    it "refuses remote references" do
      ir = described_class::IR.new(
        dialect: "inline",
        root: described_class::Node.new(kind: :ref,
                                        ref: "https://example.test/s.json"),
      )
      expect { ir.resolve_ref("https://example.test/s.json") }
        .to raise_error(described_class::RemoteRefError)
    end

    it "raises on unknown paths and unresolved local refs" do
      ir = described_class::IR.new(
        dialect: "inline",
        root: described_class::Node.new(kind: :object, path: ""),
      )
      expect { ir.node_at("/missing") }
        .to raise_error(described_class::InvalidSchemaError)
      expect { ir.resolve_ref("#/$defs/missing") }
        .to raise_error(described_class::InvalidSchemaError)
    end

    it "round-trips through to_h/from_h" do
      root = described_class::Node.new(
        kind: :object,
        properties: { "a" => described_class::Node.new(kind: :string) },
      )
      ir = described_class::IR.new(dialect: described_class::JSON_SCHEMA_2020_12,
                                   root: root,
                                   definitions: { "a" => root })
      rebuilt = described_class::IR.from_h(ir.to_h)
      expect(rebuilt).to eq(ir)
      expect(rebuilt.root).to be_a(described_class::Node)
    end
  end
end
