# frozen_string_literal: true

require "openssl"

module Canon
  # TOML 1.1 canonical form, canonical digest, equivalence and
  # structured diff (moxml/canon#444).
  #
  # TOML is a genuine canonicalization problem: the same data has many
  # surface forms — dotted keys vs `[table]` headers, inline tables vs
  # standard tables, literal vs basic strings, integer/float lexical
  # forms. Canon's canonical TOML form is a single deterministic byte
  # sequence; two documents are equivalent exactly when their canonical
  # forms are equal. The rules (and the shared cross-runtime contract
  # with canon-rs's `src/toml/`) are specified in
  # `docs/_references/toml-canonical-form.adoc`.
  #
  # * {canonical_form} — parse a TOML 1.1 document (tables, arrays of
  #   tables, inline tables, dotted keys, strings, integers, floats,
  #   booleans, dates and times) and emit the canonical form: every
  #   table's keys sorted in code point order, table-valued members as
  #   `[table]` sections, all-table arrays as `[[array-of-tables]]`,
  #   values inline inside arrays and inline tables, basic strings with
  #   canonical escapes, decimal integers, ECMAScript shortest floats
  #   (`-0.0` normalizes to `0.0`, non-finite as `nan` / `inf` / `-inf`),
  #   RFC 3339 date-times with trimmed fractional seconds and `Z` for a
  #   zero offset, one blank line between sections and a single trailing
  #   newline (the empty document is the empty string). Comments and
  #   source formatting are discarded.
  # * {canonical_digest} — lowercase hex digest (SHA-256 by default;
  #   any OpenSSL digest name is accepted) of the canonical form.
  # * {equivalent?} — true when the two documents share one canonical
  #   form. Tables compare key-order-insensitively (strict key order is
  #   a {diff} option), arrays positionally, integers and floats are
  #   different types, all NaNs are equal, and date-times compare by
  #   kind and fields (`Z` equals `+00:00`; an instant written in two
  #   different offsets is two different values).
  # * {diff} — structured {DiffResult} over the data model
  #   ({Difference} entries carrying the generic canon diff codes).
  # * {parse} — the parsed value tree (Hash tables in document order,
  #   Arrays, and the TOML scalars; date-times as {Datetime}). {format}
  #   emits canonical TOML from such a tree.
  #
  # == Engine
  #
  # TOML runs on the teptris gem (libteptris, the TOML 1.1 parser and
  # emitter), loaded lazily on first use; when the gem is not
  # installable a {TomlUnavailableError} names the requirement. The
  # source is parsed with `Teptris::TOML.load_doc` and its canonical
  # emission (`Teptris::TOML.dump_doc`) is read back into the value
  # tree, because the binding's Ruby object graph is lossy for local
  # times and fractional date-times (see {Reader}).
  #
  # The canon-rs native engine ({Canon::Native.toml_canonical_form},
  # {Canon::Native.toml_canonical_digest}, {Canon::Native.toml_equivalent})
  # serves as the fast path for {canonical_form}, {canonical_digest} and
  # {equivalent?} when the magnus extension is loaded and the inputs are
  # Strings: `native: false` forces the pure-Ruby lane, `native: true`
  # forces the native lane, and `native: :auto` (the default) uses native
  # when available. Any native failure falls back to the pure-Ruby lane
  # for `:auto`, so refusals keep this library's exception classes and
  # messages exactly. {diff} stays on the pure-Ruby comparison because
  # canon-rs's TOML diff carries raw `DiffValue` entries while
  # {Difference} carries canonical TOML spellings ({Canon::Native.toml_diff}
  # exposes the native structured diff directly).
  #
  # == Hazard limits
  #
  # Nesting deeper than {MAX_DEPTH} (512, the engine's limit) raises
  # {Canon::SizeLimitExceededError} (`:toml_depth`); documents with more
  # than {MAX_NODES} (1,000,000) values raise the same error
  # (`:toml_nodes`), so the recursive reader and emitter cannot be
  # driven into stack exhaustion or pathological allocation by hostile
  # input.
  module Toml
    # Default digest algorithm for {canonical_digest} (any OpenSSL
    # digest name is accepted).
    DEFAULT_ALGORITHM = "sha256"

    # Maximum nesting depth of tables and arrays accepted in a document
    # (the engine's own parse-depth limit).
    MAX_DEPTH = 512

    # Maximum number of values (tables, arrays and scalars) accepted in
    # one document.
    MAX_NODES = 1_000_000

    autoload :Comparison, "canon/toml/comparison"
    autoload :Datetime, "canon/toml/datetime"
    autoload :Difference, "canon/toml/comparison"
    autoload :DiffResult, "canon/toml/comparison"
    autoload :Emitter, "canon/toml/emitter"
    autoload :Reader, "canon/toml/reader"

    module_function

    # Parses a TOML document into the value tree.
    #
    # @param source [String] the TOML document
    # @return [Hash] the root table: String keys in document order,
    #   values are Hash tables, Arrays, Strings, Integers, Floats,
    #   true/false, and {Datetime} date-times
    # @raise [TomlParseError] for malformed TOML (the engine's message
    #   with its 1-based line and column)
    # @raise [TomlUnavailableError] when the teptris gem is not loadable
    # @raise [Canon::SizeLimitExceededError] for `:toml_depth` or
    #   `:toml_nodes` past the hazard limits
    def parse(source)
      unless source.is_a?(String)
        raise TomlError, "TOML input must be a String, got #{source.class}"
      end

      engine = engine!
      document = begin
        engine.load_doc(source)
      rescue Teptris::Error => e
        raise translate_parse_error(e)
      end
      text = begin
        engine.dump_doc(document)
      rescue Teptris::Error => e
        raise TomlError, "teptris failed to emit the parsed TOML document: #{e.message}"
      end
      Reader.parse(text, max_nodes: MAX_NODES)
    end

    # Emits canonical TOML from a parsed value tree.
    #
    # @param tree [Hash] the root table (the shape {parse} returns)
    # @return [String] canonical TOML
    # @raise [TomlError] when the tree is not representable in TOML (a
    #   non-table root, a non-string key, or an unsupported value)
    def format(tree)
      Emitter.emit(tree)
    end

    # Canonical TOML spelling of a single value (tables and arrays
    # written inline with sorted keys; the canonical-form equality key
    # the patch lane shares with this module).
    #
    # @param value [Object] a parsed TOML value (Hash, Array, String,
    #   Integer, Float, true, false or {Datetime})
    # @return [String]
    # @raise [TomlError] for a value TOML cannot represent
    def value_text(value)
      Emitter.value_text(value)
    end

    # The canonical TOML form of a document.
    #
    # @param source [String] the TOML document
    # @param native [Symbol, Boolean] :auto, true or false
    # @return [String] canonical TOML
    def canonical_form(source, native: :auto)
      ok, value = native_attempt(native, native_eligible?(source)) do
        Canon::Native.toml_canonical_form(source)
      end
      return value if ok

      Emitter.emit(parse(source))
    end

    # The lowercase hex digest of the canonical TOML form.
    #
    # @param source [String] the TOML document
    # @param algorithm [String, Symbol] any OpenSSL digest name
    # @param native [Symbol, Boolean] :auto, true or false
    # @return [String] the hex digest
    def canonical_digest(source, algorithm: DEFAULT_ALGORITHM,
                         native: :auto)
      digest = OpenSSL::Digest.new(algorithm.to_s)
      if sha256_digest?(digest)
        ok, value = native_attempt(native, native_eligible?(source)) do
          Canon::Native.toml_canonical_digest(source)
        end
        return value if ok
      end
      digest.hexdigest(canonical_form(source, native: native))
    end

    # True when two TOML documents share one canonical form (data-model
    # equivalence).
    #
    # @param first [String] the first TOML document
    # @param second [String] the second TOML document
    # @param native [Symbol, Boolean] :auto, true or false
    # @return [Boolean]
    def equivalent?(first, second, native: :auto)
      eligible = native_eligible?(first) && native_eligible?(second)
      ok, value = native_attempt(native, eligible) do
        Canon::Native.toml_equivalent(first, second)
      end
      return value if ok

      canonical_form(first, native: native) == canonical_form(second, native: native)
    end

    # Structured data-model diff of two TOML documents.
    #
    # @param first [String] the first TOML document
    # @param second [String] the second TOML document
    # @param strict_key_order [Boolean] when true, table key order is
    #   significant at every level (the `:strict` comparison profile)
    # @return [DiffResult]
    def diff(first, second, strict_key_order: false)
      Comparison.diff(first, second, strict_key_order: strict_key_order)
    end

    # Whether the TOML engine (the teptris gem) is loadable in this
    # process. Canon's TOML lane loads the gem lazily; when it is not
    # part of the bundle every engine-backed call raises
    # {TomlUnavailableError} naming the requirement.
    #
    # @return [Boolean]
    def available?
      !engine!.nil?
    rescue TomlUnavailableError
      false
    end

    # Loads the teptris engine binding (lazy; raises a clear error when
    # the gem is not installed).
    #
    # @return [Module] `Teptris::TOML`
    # @raise [TomlUnavailableError] when the teptris gem is not loadable
    def engine!
      require "teptris" unless defined?(Teptris::TOML)
      Teptris::TOML
    rescue LoadError => e
      raise TomlUnavailableError,
            "TOML support requires the teptris gem (the libteptris TOML 1.1 binding): #{e.message}"
    end

    # Translates an engine failure into the canon TOML error hierarchy.
    #
    # @param error [Teptris::Error] the engine error
    # @return [Canon::Error] the canonical error to raise
    def translate_parse_error(error)
      if error.is_a?(Teptris::ParseError) && error.message.include?("nesting too deep")
        return SizeLimitExceededError.new(:toml_depth, MAX_DEPTH + 1, MAX_DEPTH)
      end

      if error.is_a?(Teptris::ParseError)
        return TomlParseError.new(
          "#{error.message} (line #{error.line}, column #{error.column})",
          line: error.line, column: error.column,
        )
      end

      TomlParseError.new(error.message)
    end

    # True when +source+ is a String whose bytes are valid UTF-8 (the
    # native binding reads raw UTF-8 bytes).
    def native_eligible?(source)
      return false unless source.is_a?(String)
      return source.valid_encoding? if source.encoding == Encoding::UTF_8

      source.dup.force_encoding(Encoding::UTF_8).valid_encoding?
    end

    # Runs the native block when the engine option selects it and the
    # input is eligible. Returns `[true, result]` on success; on a
    # native failure returns `[false, nil]` for `:auto` (the caller
    # falls back to the pure-Ruby lane for exact Ruby error semantics)
    # and re-raises for explicit `native: true`.
    def native_attempt(native, eligible)
      enabled = Canon::Native.enabled?(native)
      return [false, nil] unless eligible && enabled

      begin
        [true, yield]
      rescue StandardError
        raise if native == true

        [false, nil]
      end
    end

    def sha256_digest?(digest)
      digest.name.to_s.downcase.delete("-") == "sha256"
    end

    private_class_method :native_eligible?, :native_attempt, :sha256_digest?
  end
end
