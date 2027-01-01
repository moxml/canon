# frozen_string_literal: true

module Canon
  # CBOR-LD 1.0 (moxml/canon#528): a compact CBOR representation of a
  # JSON-LD document built from semantic compression (context-derived
  # term identifiers), typed-value codecs and registry dictionaries, on
  # top of the deterministic CBOR lane in {Canon::Cbor}.
  #
  # The implementation follows the W3C CBOR-LD 1.0 Working Draft
  # (Editor's Draft of 2026-12-29, `w3c/cbor-ld` commit
  # `df52dbaa5ff8be0c5d76c2caad139fded1be0397`): the JSON-LD to CBOR-LD
  # Encoding Algorithm, the CBOR-LD to JSON-LD Decoding Algorithm, the
  # conversion algorithms, active context processing, context loading,
  # and the codecs (context, value, URL family, XSD date/dateTime and
  # multibase). The W3C test suite for CBOR-LD has not been published
  # yet; the specification's compressed-ticket examples are vendored as
  # byte-exact vectors in `spec/fixtures/cborld/` and described in
  # `docs/_references/jsonld-and-cborld.adoc`.
  #
  # == Wire form
  #
  # A CBOR-LD payload is a CBOR tag 51997 (`0xCB1D`) whose content is a
  # two-element array `[registry_entry_id, document]`; the registry entry
  # ID selects the CBOR-LD Registry Entry (processing model and registry
  # dictionaries). Output is encoded in RFC 8949 Section 4.2.1 core
  # deterministic CBOR through {Canon::Cbor}; the decoder accepts any
  # well-formed CBOR payload with that tag.
  #
  # == Entry points
  #
  # * {encode} — convert a JSON-LD document (JSON text, Hash or Array)
  #   to CBOR-LD bytes for a registry entry.
  # * {decode} — convert CBOR-LD bytes back to the JSON-LD document as
  #   Ruby Hash/Array values.
  # * {decode_json} — the decoded document as JSON text.
  #
  # Both directions resolve registry entries offline: either from the
  # built-in snapshot of the published CBOR-LD Registry
  # (`json-ld/cborld-registry` commit
  # `c7ece75bae6ef40c23e19ce111b5c51f3cf38950`, see {Registry.default}),
  # from a caller-supplied `registry:` map, or as an explicit
  # `registry_entry:` definition. Contexts are likewise supplied offline
  # through `contexts:` (URL => context document) or an explicit
  # `resolver:` callable; canon never performs network access.
  #
  # == Codec surface
  #
  # The default processing model enables semantic compression and the
  # `url`, `xsd-date`, `xsd-date-time` and `multibase` codecs. The
  # published registry entries (including the uncompressed entry 0, the
  # default compressed entry 1, and the provisional entries 100 and
  # 10001-32000000) are bundled as data. `type_tables:` supplies
  # caller-provided registry dictionaries (the specification's
  # `callerProvidedTable`) or overrides a registry entry's tables.
  #
  # == Hazard limits
  #
  # The CBOR decoder's limits apply to payloads: nesting deeper than
  # {MAX_DEPTH} (128) or more than {MAX_NODES} (1,000,000) data items
  # raise {Canon::SizeLimitExceededError} with limit_type `:cbor_depth`
  # / `:cbor_nodes`. Conversion enforces the same nesting limit, and
  # remote-context chaining is bounded by {MAX_CONTEXT_DEPTH} (16).
  # Only contexts supplied by the caller are ever read (no network, no
  # SSRF).
  #
  # == Provenance and specification status
  #
  # {SPEC_STATUS} records the draft status; {UPSTREAM_REVISION} and
  # {REGISTRY_REVISION} are the vendored upstream revisions.
  module Cborld
    # CBOR tag number for CBOR-LD payloads (IANA CBOR Tags registry:
    # 51997, hexadecimal 0xCB1D).
    TAG = 0xCB1D

    # The four-byte prefix of a CBOR-LD payload before the registry
    # entry ID: tag 51997 encoded with a 16-bit tag argument (major type
    # 6, additional information 25), followed by the array(2) header.
    # This is the `0xD9CB1D82` byte string of the Get CBOR Tag Structure
    # Algorithm.
    PREFIX = [0xD9, 0xCB, 0x1D, 0x82].pack("C*").freeze

    # First automatically assigned term identifier (increments by 2).
    FIRST_TERM_ID = 100

    # Largest integer represented exactly as an ECMAScript Number
    # (2^53 - 1). Numbers that are safe integers serialize as CBOR
    # integers; other numbers serialize as CBOR floating-point values.
    MAX_SAFE_INTEGER = 9_007_199_254_740_991

    # Maximum nesting depth for payloads and conversion.
    MAX_DEPTH = Canon::Cbor::MAX_DEPTH

    # Maximum number of data items in a payload.
    MAX_NODES = Canon::Cbor::MAX_NODES

    # Maximum remote-context chaining depth (including `@import`).
    MAX_CONTEXT_DEPTH = 16

    # Registry entry used when `encode` is called without an explicit
    # entry: the published "Compressed CBOR-LD" entry (default processing
    # model, empty registry dictionaries).
    DEFAULT_REGISTRY_ENTRY_ID = 1

    # Fixed JSON-LD keyword to term identifier table (Initialize Context
    # Loader Algorithm).
    KEYWORDS_TABLE = {
      "@context" => 0,
      "@type" => 2,
      "@id" => 4,
      "@value" => 6,
      "@direction" => 8,
      "@graph" => 10,
      "@included" => 12,
      "@index" => 14,
      "@json" => 16,
      "@language" => 18,
      "@list" => 20,
      "@nest" => 22,
      "@reverse" => 24,
      "@base" => 26,
      "@container" => 28,
      "@default" => 30,
      "@embed" => 32,
      "@explicit" => 34,
      "@none" => 36,
      "@omitDefault" => 38,
      "@prefix" => 40,
      "@preserve" => 42,
      "@protected" => 44,
      "@requireAll" => 46,
      "@set" => 48,
      "@version" => 50,
      "@vocab" => 52,
      "@propagate" => 54,
    }.freeze

    # The URL Prefix Table (URL Codec).
    URL_PREFIX_TABLE = {
      "http://" => 1,
      "https://" => 2,
      "urn:uuid:" => 3,
      "data:" => 4,
      "did:v1:nym:" => 1024,
      "did:key:" => 1025,
    }.freeze

    # The inversion of {URL_PREFIX_TABLE}.
    URL_PREFIX_REVERSE = URL_PREFIX_TABLE.invert.freeze

    # Codec bindings of the default processing model (codec identifier
    # by JSON-LD type; `url` is the reserved binding for node references
    # and `@id`-typed terms).
    DEFAULT_CODECS = {
      "url" => "url",
      "http://www.w3.org/2001/XMLSchema#date" => "xsd-date",
      "http://www.w3.org/2001/XMLSchema#dateTime" => "xsd-date-time",
      "https://w3id.org/security#multibase" => "multibase",
    }.freeze

    # Type-table types whose dictionary entries are encoded as CBOR byte
    # sequences (`typesEncodedAsBytes` in the specification).
    TYPES_ENCODED_AS_BYTES = [
      "none",
      "http://www.w3.org/2001/XMLSchema#date",
      "http://www.w3.org/2001/XMLSchema#dateTime",
      "url",
    ].freeze

    # Lookup set form of {TYPES_ENCODED_AS_BYTES}.
    TYPES_ENCODED_AS_BYTES_SET = TYPES_ENCODED_AS_BYTES.to_h do |type|
      [type, true]
    end.freeze

    # Sentinel returned when a codec produces no replacement value.
    NO_VALUE = Object.new.freeze

    # Sentinel returned when a value still needs structural conversion.
    NO_CONVERSION = Object.new.freeze

    # Sentinel returned when no value decoder applies to an array.
    NO_DECODER = Object.new.freeze

    # Human-readable specification status.
    SPEC_STATUS =
      "W3C CBOR-LD 1.0 Working Draft (Editor's Draft of 2026-12-29); " \
      "the W3C CBOR-LD test suite has not been published yet; " \
      "the specification's compressed-ticket examples are the vendored " \
      "byte-exact vectors"

    # Upstream W3C CBOR-LD editor's draft revision the algorithms follow.
    UPSTREAM_REVISION = "df52dbaa5ff8be0c5d76c2caad139fded1be0397"

    # Upstream CBOR-LD Registry revision the bundled snapshot mirrors.
    REGISTRY_REVISION = "c7ece75bae6ef40c23e19ce111b5c51f3cf38950"

    autoload :ActiveContext, "canon/cborld/active_context"
    autoload :Base58, "canon/cborld/base58"
    autoload :Base64Codec, "canon/cborld/base64_codec"
    autoload :ByteString, "canon/cborld/data_model"
    autoload :Codecs, "canon/cborld/codecs"
    autoload :Compressor, "canon/cborld/compressor"
    autoload :ContextLoader, "canon/cborld/context_loader"
    autoload :Converter, "canon/cborld/converter"
    autoload :DataModel, "canon/cborld/data_model"
    autoload :Decompressor, "canon/cborld/decompressor"
    autoload :PublishedRegistry, "canon/cborld/published_registry"
    autoload :Registry, "canon/cborld/registry"
    autoload :RegistryEntry, "canon/cborld/registry"
    autoload :State, "canon/cborld/state"
    autoload :Timestamp, "canon/cborld/timestamp"
    autoload :ValueCodec, "canon/cborld/value_codec"

    class << self
      # Encodes a JSON-LD document as a CBOR-LD 1.0 payload.
      #
      # @param document [String, Hash, Array] the JSON-LD document: JSON
      #   text, or the JSON-LD internal representation as Ruby values
      #   (string keys; Symbol keys are converted to strings)
      # @param registry_entry [Hash, RegistryEntry, nil] an explicit
      #   registry entry definition (the specification's `typeTables` /
      #   `processingModel` shape, or a published registry YAML entry)
      # @param registry_entry_id [Integer, nil] the registry entry ID to
      #   look up in `registry:` (defaults to
      #   {DEFAULT_REGISTRY_ENTRY_ID} when no `registry_entry:` is given)
      # @param registry [Registry, Hash, nil] the registry to resolve
      #   `registry_entry_id` from; nil uses {Registry.default}
      # @param contexts [Hash{String => Hash, String}] static offline
      #   context loader: context URL => context document (with a
      #   top-level `@context` entry)
      # @param resolver [Proc, nil] an explicit context resolver callable
      #   (URL => context document); canon never fetches URLs itself
      # @param type_tables [Hash, nil] caller-provided registry
      #   dictionaries (the specification's `callerProvidedTable`),
      #   merged over the registry entry's `typeTables`
      # @return [String] the CBOR-LD bytes (ASCII-8BIT)
      # @raise [Canon::CborLdInvalidDocumentError] malformed document
      # @raise [Canon::CborLdRegistryError] unknown or invalid entry
      # @raise [Canon::CborLdUnsupportedCodecError] unsupported codec
      # @raise [Canon::CborLdInvalidContextError] missing context
      # @raise [Canon::CborLdTermDefinitionError] invalid term definition
      # @raise [Canon::CborLdUnknownValueError] unsupported value type
      # @raise [Canon::SizeLimitExceededError] hazard limit exceeded
      def encode(document, registry_entry: nil, registry_entry_id: nil,
                 registry: nil, contexts: {}, resolver: nil,
                 type_tables: nil)
        normalized = DataModel.normalize_document(document)
        entry = resolve_encode_entry(registry_entry, registry_entry_id,
                                     registry, type_tables)
        state = build_state(entry, type_tables)
        initialize_processing_model(state, entry)
        if compression_strategy?(state)
          state.strategy = :compression
          initialize_conversion(state, contexts, resolver)
          output = Converter.new(state).convert_document(normalized)
          DataModel.encode_payload(entry.id, output)
        else
          DataModel.encode_payload(entry.id, normalized)
        end
      end

      # Decodes a CBOR-LD 1.0 payload to its JSON-LD document.
      #
      # @param payload [String] the CBOR-LD bytes (any encoding; read as
      #   bytes)
      # @param registry_entry [Hash, RegistryEntry, nil] an explicit
      #   registry entry definition; when given its ID must match the
      #   payload's registry entry ID
      # @param registry_entry_id [Integer, nil] an expected registry
      #   entry ID; when given it must match the payload's ID
      # @param registry [Registry, Hash, nil] the registry to resolve the
      #   payload's registry entry ID from; nil uses {Registry.default}
      # @param contexts [Hash{String => Hash, String}] static offline
      #   context loader
      # @param resolver [Proc, nil] an explicit context resolver callable
      # @param type_tables [Hash, nil] caller-provided registry
      #   dictionaries, merged over the registry entry's `typeTables`
      # @return [Hash, Array] the decoded JSON-LD document
      # @raise [Canon::CborLdTagError] top-level CBOR tag is not 51997
      # @raise [Canon::CborLdMalformedPayloadError] malformed payload
      # @raise [Canon::CborLdRegistryError] unknown or invalid entry
      # @raise [Canon::CborLdUnsupportedCodecError] unsupported codec
      # @raise [Canon::CborLdInvalidContextError] context failure
      # @raise [Canon::CborLdUnknownTermError] unknown term identifier
      # @raise [Canon::CborLdUnknownValueError] unknown compressed value
      # @raise [Canon::SizeLimitExceededError] hazard limit exceeded
      def decode(payload, registry_entry: nil, registry_entry_id: nil,
                 registry: nil, contexts: {}, resolver: nil,
                 type_tables: nil)
        parsed = DataModel.parse_payload(payload)
        entry = resolve_decode_entry(parsed[:registry_entry_id],
                                     registry_entry, registry_entry_id,
                                     registry, type_tables)
        state = build_state(entry, type_tables)
        initialize_processing_model(state, entry)
        input = parsed[:document]
        unless input.is_a?(Hash) || input.is_a?(Array)
          raise CborLdMalformedPayloadError.new(
            "CBOR-LD payload document must be a map or an array, got " \
            "#{input.class}",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        end

        output =
          if compression_strategy?(state)
            state.strategy = :decompression
            initialize_conversion(state, contexts, resolver)
            Converter.new(state).convert_document(input)
          else
            input
          end
        DataModel.validate_document!(output)
        output
      end

      # Decodes a CBOR-LD payload to JSON text.
      #
      # @param payload [String] the CBOR-LD bytes
      # @param options [Hash] the keyword options of {decode}
      # @return [String] the JSON-LD document as compact JSON text
      def decode_json(payload, **options)
        Canon::JsonParsing.generate(decode(payload, **options))
      end

      # Resolves a CBOR-LD Registry Entry for encoding.
      #
      # @api private
      def resolve_encode_entry(registry_entry, registry_entry_id, registry,
                               _type_tables)
        if registry_entry
          entry = coerce_entry(registry_entry,
                               default_id: registry_entry_id,
                               require_id: true)
          if registry_entry_id && entry.id != registry_entry_id
            raise CborLdRegistryError.new(
              "registry entry ID #{entry.id} does not match " \
              "registry_entry_id #{registry_entry_id}",
              code: "ERR_REGISTRY_ENTRY_MISMATCH",
            )
          end
          return entry
        end

        reg = Registry.coerce(registry)
        id = registry_entry_id.nil? ? DEFAULT_REGISTRY_ENTRY_ID : registry_entry_id
        unless id.is_a?(Integer) && id >= 0
          raise CborLdRegistryError.new(
            "registry entry ID must be a non-negative integer, got #{id.inspect}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        reg.fetch(id)
      end

      # Resolves a CBOR-LD Registry Entry for decoding.
      #
      # @api private
      def resolve_decode_entry(payload_id, registry_entry, registry_entry_id,
                               registry, _type_tables)
        if registry_entry_id && registry_entry_id != payload_id
          raise CborLdRegistryError.new(
            "payload names registry entry #{payload_id} but " \
            "registry_entry_id #{registry_entry_id} was supplied",
            code: "ERR_REGISTRY_ENTRY_MISMATCH",
          )
        end
        if registry_entry
          entry = coerce_entry(registry_entry, default_id: payload_id,
                                               require_id: false)
          if entry.id != payload_id
            raise CborLdRegistryError.new(
              "payload names registry entry #{payload_id} but the supplied " \
              "registry entry has ID #{entry.id}",
              code: "ERR_REGISTRY_ENTRY_MISMATCH",
            )
          end
          return entry
        end

        Registry.coerce(registry).fetch(payload_id)
      end

      # Coerces a registry entry definition into a {RegistryEntry}.
      #
      # @api private
      def coerce_entry(value, default_id:, require_id:)
        return value if value.is_a?(RegistryEntry)

        unless value.is_a?(Hash)
          raise CborLdRegistryError.new(
            "registry entry must be a Hash or Canon::Cborld::RegistryEntry, " \
            "got #{value.class}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        id = extract_entry_id(value)
        id = default_id if id.nil?
        if id.nil? && require_id
          raise CborLdRegistryError.new(
            "registry entry has no id and no registry_entry_id was given",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        unless id.is_a?(Integer) && id >= 0
          raise CborLdRegistryError.new(
            "registry entry ID must be a non-negative integer, got #{id.inspect}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        RegistryEntry.from_hash(value, id: id)
      end

      # Extracts an entry ID from a registry entry Hash.
      #
      # @api private
      def extract_entry_id(hash)
        ["id", :id, "registryEntryId", :registryEntryId,
         "registry_entry_id", :registry_entry_id].each do |key|
          return hash[key] if hash.key?(key) && !hash[key].nil?
        end
        nil
      end

      # Builds the conversion state with the registry type tables (plus
      # caller-provided type tables).
      #
      # @api private
      def build_state(entry, type_tables)
        state = State.new
        state.registry_entry = entry
        state.registry_entry_id = entry.id
        state.keywords_map = KEYWORDS_TABLE
        tables = entry.resolve_type_tables(type_tables)
        state.type_table = tables
        state.reverse_type_table = tables.to_h do |type, table|
          inverse = {}
          table.each do |value, code|
            if inverse.key?(code)
              raise CborLdRegistryError.new(
                "registry type table #{type.inspect} maps two values to the " \
                "same code #{code}",
                code: "ERR_INVALID_REGISTRY_ENTRY",
              )
            end
            inverse[code] = value
          end
          [type, inverse]
        end
        state.types_encoded_as_bytes = TYPES_ENCODED_AS_BYTES_SET
        state.processing_mode_type_encoders = {}
        state.processing_mode_type_decoders = {}
        state.semantic_compression = true
        state
      end

      # Initializes the processing model from the registry entry
      # (Initialize Processing Model Algorithm).
      #
      # @api private
      def initialize_processing_model(state, entry)
        model = entry.processing_model
        if model.nil?
          model = {
            "semanticCompression" => true,
            "codecs" => DEFAULT_CODECS,
          }
        end

        semantic = model.key?("semanticCompression") ? model["semanticCompression"] : true
        unless semantic.equal?(true) || semantic.equal?(false)
          raise CborLdRegistryError.new(
            "processingModel semanticCompression must be a boolean, got " \
            "#{semantic.inspect}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        state.semantic_compression = semantic

        codecs = model["codecs"] || {}
        unless codecs.is_a?(Hash)
          raise CborLdRegistryError.new(
            "processingModel codecs must be a map, got #{codecs.class}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        codecs.each do |type, identifier|
          implementation = Codecs.fetch(identifier)
          unless implementation
            raise CborLdUnsupportedCodecError.new(
              "unsupported CBOR-LD codec #{identifier.inspect} for type " \
              "#{type.inspect}",
              code: "ERR_UNSUPPORTED_CODEC",
            )
          end
          state.processing_mode_type_encoders[type.to_s] = implementation
          state.processing_mode_type_decoders[type.to_s] = implementation
        end
        state
      end

      # True when the specification's encoding/decoding algorithms run
      # (semantic compression enabled, a processing-model codec bound,
      # or at least one non-empty registry dictionary).
      #
      # @api private
      def compression_strategy?(state)
        return true if state.semantic_compression
        return true unless state.processing_mode_type_encoders.empty?

        state.type_table.any? { |_type, table| !table.empty? }
      end

      # Initializes the context loader, initial active context and
      # types-encoded-as-bytes set (Initialize Conversion Algorithm).
      #
      # @api private
      def initialize_conversion(state, contexts, resolver)
        state.context_loader = ContextLoader.new(
          strategy: state.strategy, contexts: contexts, resolver: resolver,
        )
        state.initial_active_context = ActiveContext.new(term_map: {},
                                                         previous: nil)
        state.types_encoded_as_bytes = TYPES_ENCODED_AS_BYTES_SET
        state
      end
    end
  end
end
