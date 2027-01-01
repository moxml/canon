# frozen_string_literal: true

require "openssl"

module Canon
  # JSON-LD 1.1 expansion to an RDF dataset, canonicalized under
  # RDFC-1.0 (moxml/canon#486).
  #
  # The lane turns a JSON-LD document into an RDF dataset, then runs the
  # same W3C RDF Dataset Canonicalization 1.0 pipeline as {Canon::Rdfc}
  # over it: canonical N-Quads, the canonical SHA-256 digest and dataset
  # equivalence (only blank node labels are renamed).
  #
  # == Entry points
  #
  # * {expand} — the expanded document as a {Canon::Rdfc::Dataset} of
  #   {Canon::Rdfc::Quad}s, with deterministic blank node labels
  #   (`_:b0`, `_:b1`, ... in processing order).
  # * {canonical_rdf} — the canonical N-Quads form of the dataset, via
  #   RDFC-1.0.
  # * {canonical_digest} — lowercase SHA-256 hex digest of the canonical
  #   N-Quads.
  # * {equivalent?} — true when two JSON-LD documents describe the same
  #   RDF dataset (identical canonical N-Quads).
  #
  # The top-level shorthands {Canon.jsonld_canonical_rdf},
  # {Canon.jsonld_canonical_digest} and {Canon.jsonld_equivalent?}
  # delegate to these methods.
  #
  # == Engine
  #
  # The canon-rs native engine ({Canon::Native.jsonld_canonical_rdf},
  # {Canon::Native.jsonld_canonical_digest},
  # {Canon::Native.jsonld_equivalent}) serves {canonical_rdf},
  # {canonical_digest} and {equivalent?} as the fast path when the magnus
  # extension is loaded, the inputs are Strings and every option is the
  # default (no static contexts, resolver, base URL, expand context,
  # `rdf_direction` or non-default limits): `native: false` forces the
  # pure-Ruby lane, `native: true` forces the native lane (raising
  # `Canon::Error` for non-default options) and `native: :auto` (the
  # default) uses native when available. Any native failure falls back
  # to the pure-Ruby lane for `:auto`, so refusals keep this library's
  # exception classes and messages exactly.
  #
  # == Supported JSON-LD surface
  #
  # Expansion follows the W3C JSON-LD 1.1 Processing Algorithms and API
  # (Recommendation of 2020) Expansion Algorithm (Section 5.1) and
  # Deserialize JSON-LD to RDF algorithm (Section 8.1): `@context`
  # processing with `@base`, `@vocab`, `@language`, `@direction`,
  # `@version`, `@import`, `@propagate` and `@protected`; term
  # definitions with `@id`, `@type` (including `@json`, `@id`, `@vocab`
  # and `@none`), `@reverse`, `@container` (`@list`, `@set`, `@index`,
  # `@language`, `@id`, `@type`, `@graph` and the legal combinations),
  # `@index` (property-valued indexes), `@language`, `@direction`,
  # `@nest`, `@prefix` and scoped `@context` (property-scoped and
  # type-scoped); `@id`, `@type`, `@value`, `@graph`, `@list`, `@set`,
  # `@reverse`, `@included`; native JSON values (booleans, integer and
  # double numbers in canonical XSD lexical form per Section 8.6),
  # language-tagged strings, typed literals, `rdf:JSON` literals (JCS
  # canonical form, RFC 8785), `i18n-datatype` and `compound-literal`
  # `@direction` output. Named graphs, blank nodes, list-to-RDF
  # (`rdf:first`/`rdf:rest`/`rdf:nil`) and the well-formedness filter
  # (malformed IRIs, language tags and blank node labels are dropped
  # from quads) follow the specification.
  #
  # == Context loading (no network, no SSRF)
  #
  # Remote contexts (`@context` string values, `@import` URLs) are
  # *never* fetched over the network. They are resolved against the
  # document base URL and looked up in the caller-supplied static
  # context map (`contexts:`: URL => context document as a Hash or JSON
  # text with a top-level `@context` entry). A remote context that is
  # not in the map is refused with {Canon::JsonLdRemoteContextError}. A
  # caller that wants other sources supplies an explicit resolver
  # (`resolver:`: a callable taking the resolved URL and returning a
  # context document Hash, JSON text, or nil) — the only way a URL is
  # ever dereferenced is the caller's own code.
  #
  # == Hazard limits
  #
  # * {MAX_DEPTH} (128) — maximum JSON nesting depth walked by
  #   expansion and node map generation; past it,
  #   {Canon::SizeLimitExceededError} with `limit_type` `:jsonld_depth`.
  # * {MAX_NODES} (1,000,000) — maximum JSON values visited by
  #   expansion; past it, `:jsonld_nodes`.
  # * {MAX_QUADS} (1,000,000) — maximum distinct quads produced; past
  #   it, `:jsonld_quads`.
  # * {MAX_CONTEXT_DEPTH} (16) — maximum remote-context chaining depth
  #   (a remote context cycle exhausts it); past it,
  #   `:jsonld_context_depth`.
  # * RDFC-1.0's own work budget applies to the canonicalization step.
  #
  # The limits are configurable per call with the `max_depth:`,
  # `max_nodes:`, `max_quads:` and `max_context_depth:` keyword
  # arguments.
  #
  # == CBOR-LD 1.0
  #
  # The W3C CBOR-LD 1.0 Working Draft codec ships as {Canon::Cborld}
  # (moxml/canon#528). {cbor_ld_available?} is `true`; {cbor_ld_decode}
  # and {cbor_ld_encode} delegate to {Canon::Cborld.decode_json} and
  # {Canon::Cborld.encode}. Registry entries and contexts are supplied
  # offline (no network access). A decoded JSON-LD document enters
  # {canonical_rdf} unchanged.
  #
  # == Out of scope
  #
  # Generalised RDF (blank node predicates are dropped, as the 1.1
  # default requires), the JSON-LD 1.0 processing mode, framing,
  # `produceGeneralizedRdf`, remote document loading over the network,
  # and compaction/flattening APIs.
  module Jsonld
    # Default RDFC-1.0 hash algorithm.
    DEFAULT_ALGORITHM = "sha256"

    # Maximum JSON nesting depth walked by expansion and node map
    # generation.
    MAX_DEPTH = 128

    # Maximum number of JSON values visited by expansion.
    MAX_NODES = 1_000_000

    # Maximum number of distinct quads produced.
    MAX_QUADS = 1_000_000

    # Maximum remote-context chaining depth (the specification's context
    # overflow guard).
    MAX_CONTEXT_DEPTH = 16

    # Human-readable CBOR-LD specification status (the shipped
    # {Canon::Cborld::SPEC_STATUS}).
    SPEC_STATUS = Canon::Cborld::SPEC_STATUS

    autoload :Context, "canon/jsonld/context"
    autoload :Expander, "canon/jsonld/expand"
    autoload :Iri, "canon/jsonld/iri"
    autoload :NodeMap, "canon/jsonld/node_map"

    # Options controlling JSON-LD expansion and canonicalization.
    class Options
      # @return [Hash{String => Hash, String}] static offline context
      #   loader: remote context URL => context document
      attr_reader :contexts

      # @return [String, nil] the document base URL
      attr_reader :document_base

      # @return [Hash, String, nil] a context document applied before the
      #   document's own `@context`
      attr_reader :expand_context

      # @return [Symbol, nil] `:i18n_datatype`, `:compound_literal` or nil
      attr_reader :rdf_direction

      # @return [Integer] maximum JSON nesting depth
      attr_reader :max_depth

      # @return [Integer] maximum JSON values visited by expansion
      attr_reader :max_nodes

      # @return [Integer] maximum distinct quads produced
      attr_reader :max_quads

      # @return [Integer] maximum remote-context chaining depth
      attr_reader :max_context_depth

      def initialize(contexts: {}, document_base: nil, expand_context: nil,
                     rdf_direction: nil, max_depth: MAX_DEPTH,
                     max_nodes: MAX_NODES, max_quads: MAX_QUADS,
                     max_context_depth: MAX_CONTEXT_DEPTH)
        @contexts = contexts
        @document_base = document_base
        @expand_context = expand_context
        @rdf_direction = normalize_rdf_direction(rdf_direction)
        @max_depth = max_depth
        @max_nodes = max_nodes
        @max_quads = max_quads
        @max_context_depth = max_context_depth
      end

      private

      def normalize_rdf_direction(value)
        case value
        when nil then nil
        when :i18n_datatype, "i18n-datatype" then :i18n_datatype
        when :compound_literal, "compound-literal" then :compound_literal
        else
          raise Canon::JsonLdError,
                "unsupported rdf_direction: #{value.inspect} (expected " \
                ":i18n_datatype, :compound_literal or nil)"
        end
      end
    end

    # Per-document processing state: options, the context resolver and
    # the expansion node counter.
    class Processor
      # @return [Options] the processing options
      attr_reader :options

      # @return [Proc, nil] the explicit context resolver
      attr_reader :loader

      # @return [Hash{String => Hash}] the loaded remote context cache
      attr_reader :context_cache

      # @return [Integer] JSON values visited so far
      attr_accessor :nodes

      def initialize(options, loader)
        @options = options
        @loader = loader
        @context_cache = {}
        @nodes = 0
      end

      # Counts one visited JSON value against the node limit.
      def visit_node!
        @nodes += 1
        return if @nodes <= @options.max_nodes

        raise Canon::SizeLimitExceededError.new(
          :jsonld_nodes, @nodes, @options.max_nodes
        )
      end
    end

    class << self
      # Extracts the top-level `@context` value of a context document.
      #
      # @param value [Object] the parsed context document
      # @param what [String] a label for the error message
      # @return [Object] the document's `@context` value
      # @raise [Canon::JsonLdError] the document has no top-level
      #   `@context` entry or is not an object
      def context_document(value, what)
        unless value.is_a?(Hash)
          raise Canon::JsonLdError,
                "#{what} is not a JSON object with a @context entry"
        end
        unless value.key?("@context")
          raise Canon::JsonLdError,
                "#{what} has no top-level @context entry (invalid remote " \
                "context)"
        end
        value["@context"]
      end

      # Expands a JSON-LD document to an RDF dataset.
      #
      # @param input [String] the JSON-LD document
      # @param contexts [Hash{String => Hash, String}] static offline
      #   context loader
      # @param resolver [Proc, nil] explicit context resolver
      # @param base [String, nil] the document base URL
      # @param expand_context [Hash, String, nil] a context document
      #   applied before the document's own `@context`
      # @param rdf_direction [Symbol, String, nil] `:i18n_datatype` or
      #   `:compound_literal`
      # @param max_depth [Integer] JSON nesting depth limit
      # @param max_nodes [Integer] visited JSON value limit
      # @param max_quads [Integer] distinct quad limit
      # @param max_context_depth [Integer] remote context chaining limit
      # @return [Canon::Rdfc::Dataset] the RDF dataset
      # @raise [Canon::JsonLdError] JSON-LD processing error
      # @raise [Canon::JsonLdRemoteContextError] remote context refused
      # @raise [Canon::SizeLimitExceededError] past a hazard limit
      def expand(input, contexts: {}, resolver: nil, base: nil,
                 expand_context: nil, rdf_direction: nil,
                 max_depth: MAX_DEPTH, max_nodes: MAX_NODES,
                 max_quads: MAX_QUADS, max_context_depth: MAX_CONTEXT_DEPTH)
        options = Options.new(
          contexts: contexts, document_base: base,
          expand_context: expand_context, rdf_direction: rdf_direction,
          max_depth: max_depth, max_nodes: max_nodes, max_quads: max_quads,
          max_context_depth: max_context_depth
        )
        expand_with_loader(input, options, resolver)
      end

      # Expands a JSON-LD document with a prepared {Options} and an
      # explicit resolver.
      #
      # @param input [String] the JSON-LD document
      # @param options [Options] the options
      # @param resolver [Proc, nil] explicit context resolver
      # @return [Canon::Rdfc::Dataset] the RDF dataset
      def expand_with_loader(input, options, resolver = nil)
        document = Context.parse_json_text(input, "invalid JSON-LD document")
        loader =
          resolver || ->(url) { options.contexts[url] }
        Expander.expand_document(document, options, loader)
      end

      # The RDFC-1.0 canonical N-Quads form of a JSON-LD document's RDF
      # dataset.
      #
      # @param input [String] the JSON-LD document
      # @param contexts [Hash] static offline context loader
      # @param resolver [Proc, nil] explicit context resolver
      # @param base [String, nil] the document base URL
      # @param expand_context [Hash, String, nil] a context document
      #   applied before the document's own `@context`
      # @param rdf_direction [Symbol, String, nil] direction output mode
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [String] canonical N-Quads
      # rubocop:disable-next Metrics/ParameterLists
      def canonical_rdf(input, contexts: {}, resolver: nil, base: nil,
                        expand_context: nil, rdf_direction: nil,
                        max_depth: MAX_DEPTH, max_nodes: MAX_NODES,
                        max_quads: MAX_QUADS,
                        max_context_depth: MAX_CONTEXT_DEPTH,
                        native: :auto)
        options = {
          contexts: contexts, resolver: resolver, base: base,
          expand_context: expand_context, rdf_direction: rdf_direction,
          max_depth: max_depth, max_nodes: max_nodes, max_quads: max_quads,
          max_context_depth: max_context_depth
        }
        options_default = jsonld_options_default?(options)
        ok, value = native_attempt(
          native, options_default && native_utf8?(input), options_default
        ) do
          Canon::Native.jsonld_canonical_rdf(input)
        end
        return value if ok

        dataset = expand(
          input, contexts: contexts, resolver: resolver, base: base,
                 expand_context: expand_context, rdf_direction: rdf_direction,
                 max_depth: max_depth, max_nodes: max_nodes, max_quads: max_quads,
                 max_context_depth: max_context_depth
        )
        quads, = Canon::Rdfc::Canonicalizer.canonicalize_dataset(dataset)
        Canon::Rdfc::NQuads.serialize(Canon::Rdfc::Dataset.new(quads))
      end

      # Lowercase SHA-256 hex digest of {canonical_rdf}.
      #
      # @param input [String] the JSON-LD document
      # @param options [Hash] the keyword options of {canonical_rdf}
      #   (including `native:`)
      # @return [String] 64 lowercase hex characters
      def canonical_digest(input, **options)
        native = options.key?(:native) ? options.delete(:native) : :auto
        options_default = jsonld_options_default?(options)
        ok, value = native_attempt(
          native, options_default && native_utf8?(input), options_default
        ) do
          Canon::Native.jsonld_canonical_digest(input)
        end
        return value if ok

        OpenSSL::Digest.new("SHA256").hexdigest(
          canonical_rdf(input, **options, native: false),
        )
      end

      # True when two JSON-LD documents describe the same RDF dataset:
      # their RDFC-1.0 canonical N-Quads forms are identical (blank node
      # labels are renamed; every other term must match).
      #
      # @param first [String] first JSON-LD document
      # @param second [String] second JSON-LD document
      # @param options [Hash] the keyword options of {canonical_rdf}
      #   (including `native:`)
      # @return [Boolean] dataset equivalence
      def equivalent?(first, second, **options)
        native = options.key?(:native) ? options.delete(:native) : :auto
        options_default = jsonld_options_default?(options)
        eligible = options_default && native_utf8?(first) &&
          native_utf8?(second)
        ok, value = native_attempt(native, eligible, options_default) do
          Canon::Native.jsonld_equivalent(first, second)
        end
        return value if ok

        canonical_rdf(first, **options, native: false) ==
          canonical_rdf(second, **options, native: false)
      end

      # Keyword options that select the pure-Ruby JSON-LD lane when set
      # to anything but their defaults.
      NATIVE_OPTION_KEYS = %i[
        contexts resolver base expand_context rdf_direction
        max_depth max_nodes max_quads max_context_depth
      ].freeze

      # True when every JSON-LD option is at its default.
      # @api private
      def jsonld_options_default?(options)
        return false unless (options.keys - NATIVE_OPTION_KEYS).empty?

        contexts = options.fetch(:contexts, {})
        contexts.is_a?(Hash) && contexts.empty? &&
          options.fetch(:resolver, nil).nil? &&
          options.fetch(:base, nil).nil? &&
          options.fetch(:expand_context, nil).nil? &&
          options.fetch(:rdf_direction, nil).nil? &&
          options.fetch(:max_depth, MAX_DEPTH) == MAX_DEPTH &&
          options.fetch(:max_nodes, MAX_NODES) == MAX_NODES &&
          options.fetch(:max_quads, MAX_QUADS) == MAX_QUADS &&
          options.fetch(:max_context_depth, MAX_CONTEXT_DEPTH) == MAX_CONTEXT_DEPTH
      end

      # True when +value+ is a String whose bytes are valid UTF-8 (the
      # native binding reads raw UTF-8 bytes).
      # @api private
      def native_utf8?(value)
        return false unless value.is_a?(String)
        return value.valid_encoding? if value.encoding == Encoding::UTF_8

        value.dup.force_encoding(Encoding::UTF_8).valid_encoding?
      end

      # Runs the native block when the engine option selects it. Returns
      # `[true, result]` on success; on a native failure returns
      # `[false, nil]` for `:auto` and re-raises for explicit
      # `native: true`. Explicit `native: true` raises NotBuiltError when
      # the extension is absent and Canon::Error for non-default options.
      # @api private
      def native_attempt(native, eligible, options_default)
        enabled = Canon::Native.enabled?(native)
        if native == true
          unless Canon::Native.available?
            raise Canon::Native::NotBuiltError, Canon::Native::BUILD_HINT
          end
          unless options_default
            raise Canon::Error,
                  "native: true is not supported with non-default JSON-LD options"
          end
        end
        return [false, nil] unless eligible && enabled

        begin
          [true, yield]
        rescue StandardError
          raise if native == true

          [false, nil]
        end
      end
      private :jsonld_options_default?, :native_utf8?, :native_attempt

      # True: the CBOR-LD 1.0 codec is available as {Canon::Cborld}.
      #
      # @return [Boolean] always true
      def cbor_ld_available?
        true
      end

      # Decodes a CBOR-LD payload to a JSON-LD document as JSON text.
      #
      # Delegates to {Canon::Cborld.decode_json}: registry entries come
      # from the bundled published-registry snapshot (or the `registry:`
      # / `registry_entry:` options), contexts from `contexts:` /
      # `resolver:`; no network access is performed.
      #
      # @param bytes [String] a CBOR-LD payload
      # @param options [Hash] the keyword options of
      #   {Canon::Cborld.decode_json}
      # @return [String] JSON-LD text
      # @raise [Canon::CborLdError] malformed payload, unknown registry
      #   entry, unsupported codec or context failure
      def cbor_ld_decode(bytes, **options)
        Canon::Cborld.decode_json(bytes, **options)
      end

      # Encodes a JSON-LD document to CBOR-LD bytes.
      #
      # Delegates to {Canon::Cborld.encode}. The default registry entry
      # is the published "Compressed CBOR-LD" entry (ID 1, default
      # processing model).
      #
      # @param jsonld [String, Hash, Array] a JSON-LD document
      # @param options [Hash] the keyword options of
      #   {Canon::Cborld.encode}
      # @return [String] CBOR-LD bytes
      # @raise [Canon::CborLdError] malformed document, unknown registry
      #   entry, unsupported codec or context failure
      def cbor_ld_encode(jsonld, **options)
        Canon::Cborld.encode(jsonld, **options)
      end
    end
  end
end
