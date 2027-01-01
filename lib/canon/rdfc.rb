# frozen_string_literal: true

require "openssl"

module Canon
  # RDF Dataset Canonicalization 1.0 (RDFC-1.0, W3C Recommendation 2024,
  # formerly URDNA2015) for N-Quads datasets: canonical N-Quads, the
  # canonical SHA-256 digest, dataset equivalence and structured
  # statement-level diff (moxml/canon#446).
  #
  # The canonical form is deterministic blank node relabeling
  # (`_:c14n0`, `_:c14n1`, ...) with statements sorted into code point
  # order, canonical escaping and literal formatting, one statement per
  # line ending ` .\n` — the RDFC-1.0 Section 4 algorithm and the
  # canonical N-Quads form of Appendix A.
  #
  # Literal lexical forms are preserved exactly (RDF 1.1 literal term
  # equality is lexical, so `"01"^^xsd:integer` and `"1"^^xsd:integer`
  # are distinct); IRIs are never rewritten; datatypes and language tags
  # are untouched (an `xsd:string` datatype IRI is omitted on output, per
  # canonical N-Quads). The only transformation of a dataset is blank
  # node relabeling.
  #
  # The algorithm runs in pure Ruby without the native extension:
  #
  # 1. Build the canonicalization state (blank node to quads map and the
  #    canonical issuer, prefix `c14n`).
  # 2. Hash First Degree Quads ({Canonicalizer#hash_first_degree_quads},
  #    Section 4.6): each blank node's mention set is serialized with the
  #    reference node as `_:a` and every other blank node as `_:z`,
  #    sorted, concatenated and SHA-256 hashed.
  # 3. Issue canonical identifiers for unique first-degree hashes in code
  #    point order of the hash.
  # 4. Hash N-Degree Quads ({Canonicalizer#hash_n_degree_quads},
  #    Section 4.8) for shared hashes: related hashes (Section 4.7) of
  #    the blank node components are explored over every permutation of
  #    each related list with a temporary issuer (prefix `b`), keeping
  #    the shortest then code point least gossip path; the temporary
  #    issuers' identifiers are issued in order by the canonical issuer.
  # 5. Serialize the relabeled dataset in canonical N-Quads form.
  #
  # Hazard limits (dataset poisoning defense, Section 7.1):
  #
  # * {MAX_QUADS} distinct quads per document — past it, a
  #   {Canon::SizeLimitExceededError} (`kind: :rdfc_quads`).
  # * {MAX_RECURSION_DEPTH} recursion depth of Hash N-Degree Quads — past
  #   it, a {Canon::SizeLimitExceededError} (`kind: :rdfc_depth`).
  # * The number of Hash N-Degree Quads calls is capped at the cube of
  #   the number of blank nodes sharing a first-degree hash (the W3C
  #   suite's "high" complexity tier, rdf-canonize's `maxWorkFactor = 3`).
  #   Exhausting it raises {Canon::RdfcError}; override with
  #   `max_deep_iterations:`.
  #
  # `test075` of the W3C suite is SHA-384 and out of scope: RDFC-1.0
  # specifies SHA-256 only.
  module Rdfc
    # Default RDFC-1.0 hash algorithm (SHA-256).
    DEFAULT_ALGORITHM = "sha256"

    # Maximum number of distinct quads accepted in one N-Quads document.
    MAX_QUADS = 1_000_000

    # Maximum recursion depth of the Hash N-Degree Quads algorithm.
    MAX_RECURSION_DEPTH = 512

    # Datatype IRI of a plain literal without a language tag.
    XSD_STRING = "http://www.w3.org/2001/XMLSchema#string"

    # Datatype IRI of a language-tagged literal.
    RDF_LANGSTRING = "http://www.w3.org/1999/02/22-rdf-syntax-ns#langString"

    autoload :BlankNode, "canon/rdfc/nquads"
    autoload :Canonicalizer, "canon/rdfc/canonicalizer"
    autoload :Comparison, "canon/rdfc/compare"
    autoload :Dataset, "canon/rdfc/nquads"
    autoload :IdentifierIssuer, "canon/rdfc/canonicalizer"
    autoload :Iri, "canon/rdfc/nquads"
    autoload :Literal, "canon/rdfc/nquads"
    autoload :NQuads, "canon/rdfc/nquads"
    autoload :Patch, "canon/rdfc/patch"
    autoload :Quad, "canon/rdfc/nquads"

    # Result of canonicalizing an N-Quads document: the canonical
    # N-Quads form and the issued identifiers map.
    class Canonicalization
      # @return [String] canonical N-Quads in code point order, each
      #   statement ending ` .\n` (empty input gives `""`)
      attr_reader :canonical_nquads

      # @return [Hash{String => String}] input blank node label (without
      #   `_:`) mapped to its canonical label (`c14n0`, `c14n1`, ...)
      attr_reader :issued_identifiers

      # @param canonical_nquads [String] the canonical N-Quads document
      # @param issued_identifiers [Hash{String => String}] the map
      def initialize(canonical_nquads:, issued_identifiers:)
        @canonical_nquads = canonical_nquads
        @issued_identifiers = issued_identifiers
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(Canonicalization) &&
          other.canonical_nquads == @canonical_nquads &&
          other.issued_identifiers == @issued_identifiers
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @canonical_nquads, @issued_identifiers].hash
      end
    end

    # One statement-level difference between two RDF datasets, expressed
    # over their canonical N-Quads forms.
    class Difference
      # @return [String] graph the statement belongs to: `""` for the
      #   default graph, otherwise the canonical N-Quads graph term
      #   (`<iri>` or `_:c14nN`)
      attr_reader :graph

      # @return [Symbol] `:missing_quad` (present only in the first
      #   dataset) or `:extra_quad` (present only in the second)
      attr_reader :kind

      # @return [String] the canonical statement without its trailing
      #   newline (e.g. `<s> <p> <o> .`)
      attr_reader :statement

      # @return [String] human-readable explanation
      attr_reader :message

      # @param graph [String] graph label display
      # @param kind [Symbol] difference kind
      # @param statement [String] canonical statement without newline
      # @param message [String] human-readable explanation
      def initialize(graph, kind, statement, message)
        @graph = graph
        @kind = kind
        @statement = statement
        @message = message
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(Difference) &&
          other.graph == @graph && other.kind == @kind &&
          other.statement == @statement && other.message == @message
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @graph, @kind, @statement, @message].hash
      end
    end

    # Result of comparing two RDF datasets over their canonical
    # N-Quads forms.
    class DiffResult
      # @return [Array<Difference>] differences in deterministic
      #   `(graph, statement, kind)` order
      attr_reader :differences

      # @param equivalent [Boolean] whether the datasets are equivalent
      # @param differences [Array<Difference>] the differences
      def initialize(equivalent, differences)
        @equivalent = equivalent
        @differences = differences
      end

      # @return [Boolean] true when the datasets are equivalent (same
      #   canonical N-Quads form)
      def equivalent?
        @equivalent
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(DiffResult) &&
          other.equivalent? == @equivalent &&
          other.differences == @differences
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @equivalent, @differences].hash
      end
    end

    class << self
      # The RDFC-1.0 canonical N-Quads form of an N-Quads document.
      #
      # The canon-rs native engine ({Canon::Native.rdfc_canonicalize})
      # serves as the fast path when the magnus extension is loaded, the
      # input is a String and no explicit Hash N-Degree Quads work budget
      # is requested; `native: false` forces the pure-Ruby lane,
      # `native: true` forces the native lane, and `native: :auto` (the
      # default) uses native when available. Any native failure falls
      # back to the pure-Ruby lane, so refusals keep this library's
      # exception classes and messages exactly.
      #
      # @param input [String] a strict N-Quads document
      # @param max_deep_iterations [Integer, nil] Hash N-Degree Quads
      #   work budget; `nil` (the default) caps it at the cube of the
      #   number of blank nodes sharing a first-degree hash
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [String] canonical N-Quads in code point order
      # @raise [Canon::NQuadsParseError] malformed N-Quads
      # @raise [Canon::RdfcError] work budget exhausted
      # @raise [Canon::SizeLimitExceededError] past {MAX_QUADS} or
      #   {MAX_RECURSION_DEPTH}
      def canonicalize(input, max_deep_iterations: nil, native: :auto)
        if max_deep_iterations.nil?
          ok, value = native_attempt(native, input) do
            Canon::Native.rdfc_canonicalize(input)
          end
          return value if ok
        end
        canonicalize_with_identifiers(
          input, max_deep_iterations: max_deep_iterations
        ).canonical_nquads
      end

      # Canonicalizes an N-Quads document and returns both the canonical
      # N-Quads form and the issued identifiers map.
      #
      # This is always the pure-Ruby lane: the issued identifiers map is
      # a Ruby-side artifact with no canon-rs counterpart.
      #
      # @param input [String] a strict N-Quads document
      # @param max_deep_iterations [Integer, nil] Hash N-Degree Quads
      #   work budget
      # @return [Canonicalization] the canonical form and the map
      # @raise [Canon::NQuadsParseError] malformed N-Quads
      # @raise [Canon::RdfcError] work budget exhausted
      # @raise [Canon::SizeLimitExceededError] past a hazard limit
      def canonicalize_with_identifiers(input, max_deep_iterations: nil)
        dataset = NQuads.parse(input)
        quads, issued = Canonicalizer.canonicalize_dataset(
          dataset, max_deep_iterations: max_deep_iterations
        )
        Canonicalization.new(
          canonical_nquads: NQuads.serialize(Dataset.new(quads)),
          issued_identifiers: issued,
        )
      end

      # Lowercase SHA-256 hex digest of the canonical N-Quads form.
      #
      # @param input [String] a strict N-Quads document
      # @param algorithm [String, Symbol] `"sha256"` (RDFC-1.0 specifies
      #   SHA-256; other algorithms are refused)
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [String] 64 lowercase hex characters
      # @raise [Canon::NQuadsParseError] malformed N-Quads
      # @raise [Canon::RdfcError] work budget exhausted or unsupported
      #   algorithm
      # @raise [Canon::SizeLimitExceededError] past a hazard limit
      def canonical_digest(input, algorithm: DEFAULT_ALGORITHM,
                           native: :auto)
        normalized = algorithm.to_s.downcase.delete("-")
        unless normalized == DEFAULT_ALGORITHM
          raise Canon::RdfcError,
                "RDFC-1.0 uses SHA-256; unsupported digest algorithm: " \
                "#{algorithm.inspect}"
        end
        ok, value = native_attempt(native, input) do
          Canon::Native.rdfc_canonical_digest(input)
        end
        return value if ok

        sha256_hex(canonicalize(input, native: false))
      end

      # True when two N-Quads documents describe equivalent RDF
      # datasets: their canonical N-Quads forms are identical. IRIs,
      # literals, datatypes and language tags must match term-for-term;
      # only blank node labels are renamed.
      #
      # @param first [String] first N-Quads document
      # @param second [String] second N-Quads document
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [Boolean] dataset equivalence
      # @raise [Canon::NQuadsParseError] malformed N-Quads
      # @raise [Canon::RdfcError] work budget exhausted
      def equivalent?(first, second, native: :auto)
        ok, value = native_attempt(native, first, second) do
          Canon::Native.rdfc_equivalent(first, second)
        end
        return value if ok

        canonicalize(first, native: false) == canonicalize(second, native: false)
      end

      # Structured statement-level comparison of two N-Quads documents
      # over their canonical N-Quads forms.
      #
      # @param first [String] first N-Quads document
      # @param second [String] second N-Quads document
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [DiffResult] the equivalence verdict and differences
      # @raise [Canon::NQuadsParseError] malformed N-Quads
      # @raise [Canon::RdfcError] work budget exhausted
      def diff(first, second, native: :auto)
        ok, value = native_attempt(native, first, second) do
          Canon::Native.rdfc_diff(first, second)
        end
        return native_diff_result(value) if ok

        first_dataset = canonicalize_relabeled(first)
        second_dataset = canonicalize_relabeled(second)
        Comparison.diff_datasets(first_dataset, second_dataset)
      end

      # Emits an RDF Patch turning +first+ into +second+ (see
      # {Canon::Rdfc::Patch.rdf_patch}).
      def rdf_patch(first, second, **options)
        Patch.rdf_patch(first, second, **options)
      end

      # Emits a simple SPARQL Update (`DELETE DATA` / `INSERT DATA`) turning
      # +first+ into +second+ (see {Canon::Rdfc::Patch.sparql_update}).
      def sparql_update(first, second, **options)
        Patch.sparql_update(first, second, **options)
      end

      # Applies an RDF Patch to a target N-Quads dataset (see
      # {Canon::Rdfc::Patch.apply}).
      def apply_patch(patch, target, **options)
        Patch.apply(patch, target, **options)
      end

      # Lowercase SHA-256 hex digest of +bytes+ — the RDFC-1.0 hash
      # algorithm, shared by the canonicalization algorithm and
      # {canonical_digest}.
      #
      # @param bytes [String] the data to hash
      # @return [String] 64 lowercase hex characters
      def sha256_hex(bytes)
        # Instantiate the digest rather than calling the OpenSSL digest
        # class method: the class methods are defined with blocks and
        # cannot be called from a worker Ractor (the JSON-LD lane runs
        # canonicalization from worker Ractors).
        OpenSSL::Digest.new("SHA256").hexdigest(bytes)
      end

      private

      # Runs the native block when the engine option selects it and every
      # input is a String. Returns `[true, result]` on success; on a
      # native failure returns `[false, nil]` for `:auto` (the caller
      # falls back to the pure-Ruby lane for exact Ruby error semantics)
      # and re-raises for explicit `native: true`.
      def native_attempt(native, *inputs)
        return [false, nil] unless inputs.all?(String)
        return [false, nil] unless Canon::Native.enabled?(native)

        begin
          [true, yield]
        rescue StandardError
          raise if native == true

          [false, nil]
        end
      end

      # Builds the Ruby {DiffResult} from the native `{ "equivalent",
      # "differences" }` payload.
      def native_diff_result(payload)
        differences = payload.fetch("differences").map do |entry|
          Difference.new(
            entry.fetch("graph"),
            entry.fetch("kind").to_sym,
            entry.fetch("statement"),
            entry.fetch("message"),
          )
        end
        DiffResult.new(payload.fetch("equivalent"), differences)
      end

      # Canonicalizes +input+ and returns the relabeled dataset (blank
      # nodes carry their canonical labels).
      def canonicalize_relabeled(input)
        dataset = NQuads.parse(input)
        quads, = Canonicalizer.canonicalize_dataset(dataset)
        Dataset.new(quads)
      end
    end
  end
end
