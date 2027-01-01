# frozen_string_literal: true

module Canon
  # Schema IR and schema-typed instance model (moxml/canon#543).
  #
  # Canon's canonical forms, digests and format parsers operate on wire
  # bytes and format-native models (layers L0 and L1). This module adds
  # the schema layer:
  #
  # * L0 — wire canonical form (C14N, JCS, CBOR, RDFC, canonical
  #   YAML/TOML): never rewritten by schema processing;
  # * L1 — format-native parsed model (XML tree, JSON/YAML/TOML data
  #   model);
  # * L2 — schema-typed model ({Node}, {IR}, {TypedDocument}): schema
  #   declarations and typed values with validity annotations;
  # * L3 — schema-aware diff/merge (consumers of this layer);
  # * L4 — application policy/profile ({Canon::Policy}).
  #
  # The invariant is that schema-aware comparison never changes
  # canonical wire bytes or digests: the schema layer annotates and
  # types an instance; it does not re-serialize it.
  module Schema
    # Supported JSON Schema dialect (2020-12).
    JSON_SCHEMA_2020_12 = "https://json-schema.org/draft/2020-12/schema"

    # Layer definitions (see docs/_references/schema-ir.adoc).
    LAYERS = {
      l0: "wire canonical form (C14N, JCS, CBOR, RDFC, canonical YAML/TOML)",
      l1: "format-native parsed model (XML/YAML/TOML/JSON data model)",
      l2: "schema-typed model (Schema IR + typed instance graph)",
      l3: "schema-aware diff and merge",
      l4: "application policy/profile",
    }.freeze

    # UNSET sentinel for optional declaration values (default/fixed/const)
    # so an explicit nil declaration is distinct from an absent one.
    UNDEFINED = Object.new.freeze

    autoload :AwareDiff, "canon/schema/aware_diff"
    autoload :AwareMerge, "canon/schema/aware_merge"
    autoload :Cardinality, "canon/schema/types"
    autoload :Compatibility, "canon/schema/compatibility"
    autoload :ContentModel, "canon/schema/types"
    autoload :Datatype, "canon/schema/types"
    autoload :IR, "canon/schema/ir"
    autoload :Identity, "canon/schema/types"
    autoload :JSONSchema, "canon/schema/json_schema"
    autoload :Node, "canon/schema/node"
    autoload :TypedDocument, "canon/schema/typed"
    autoload :TypedXML, "canon/schema/typed_xml"
    autoload :TypedNode, "canon/schema/typed"
    autoload :TypedViolation, "canon/schema/typed"
    autoload :ValueComparator, "canon/schema/value_comparator"
    autoload :ValueSpace, "canon/schema/types"
    autoload :XMLSchema, "canon/schema/xml"
    autoload :YAMLNative, "canon/schema/yaml_native"
    autoload :XMLTypedAttribute, "canon/schema/typed_xml"
    autoload :XMLTypedDocument, "canon/schema/typed_xml"
    autoload :XMLTypedNode, "canon/schema/typed_xml"

    # Base error class for schema processing.
    class Error < Canon::Error; end

    # Raised when a schema document is malformed or uses an unsupported
    # construct.
    class InvalidSchemaError < Error; end

    # Raised when a schema declares an unsupported JSON Schema dialect.
    class UnsupportedDialectError < Error; end

    # Raised when a schema references a remote schema (network refs are
    # never fetched).
    class RemoteRefError < Error; end

    # Raised when an instance document cannot be parsed in the native
    # data model (unknown/cyclic YAML alias, invalid explicit tag, ...).
    class InvalidInstanceError < Error; end

    # Loads a JSON Schema 2020-12 document (Hash or JSON String) into a
    # {Canon::Schema::IR}.
    #
    # @param source [Hash, String] JSON Schema document or JSON text
    # @param dialect [String, nil] expected dialect override
    # @return [Canon::Schema::IR]
    def self.load_json_schema(source = nil, dialect: nil, **document)
      JSONSchema.load(source, dialect: dialect, **document)
    end

    # Builds a schema-typed instance document from a JSON/YAML/TOML
    # String or a parsed Ruby value tree.
    #
    # @param document [String, Object] document text or parsed value
    # @param schema [Canon::Schema::IR, Canon::Schema::Node, Hash, String]
    # @param format [Symbol] :json, :yaml or :toml
    # @return [Canon::Schema::TypedDocument]
    def self.typed_document(document, schema, format: :json)
      TypedDocument.build(document, schema, format: format)
    end
  end
end
