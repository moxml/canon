# frozen_string_literal: true

require "openssl"

module Canon
  # Deterministic CBOR (RFC 8949 Section 4.2.1, "Core Deterministic
  # Encoding Requirements"): canonical form, canonical digest, strict
  # deterministic validation and data-model equivalence/diff for the
  # binary CBOR format (moxml/canon#445).
  #
  # CBOR is binary, so it has no formatter-backed format name in
  # {Canon::SUPPORTED_FORMATS}: the surface is this module and the
  # top-level {Canon.cbor_canonical_form}, {Canon.cbor_canonical_digest},
  # {Canon.cbor_equivalent?} and {Canon.cbor_diff} wrappers. Inputs and
  # outputs are Strings of bytes (ASCII-8BIT).
  #
  # * {canonical_form} — parse any well-formed CBOR (definite or
  #   indefinite length, preferred or non-preferred serialization) and
  #   re-encode it deterministically.
  # * {canonical_digest} — lowercase hex digest of the canonical bytes.
  # * {equivalent?} — true when the two documents share one canonical
  #   form: maps compare key-order-insensitively, all NaNs are equal,
  #   `-0.0` and `+0.0` are distinct, integers and floats are different
  #   types.
  # * {diff} — structured {DiffResult} over the data model.
  # * {parse} / {parse_strict} / {encode_deterministic} — the decoder,
  #   the deterministic validator and the encoder.
  #
  # == Deterministic encoding rules (RFC 8949 Section 4.2.1)
  #
  # * *Preferred serialization*: arguments for integers, lengths in
  #   major types 2 through 5, and tags use the shortest form (0..=23 in
  #   the initial byte, then uint8 / uint16 / uint32 / uint64 only when
  #   the value does not fit the shorter form).
  # * *Definite lengths only*: indefinite-length input is accepted by
  #   {parse} and normalized by {canonical_form} (a chunked string is
  #   one definite-length string; an indefinite-length array or map is
  #   re-encoded with its item count). {parse_strict} refuses
  #   indefinite-length input.
  # * *Map key order*: keys are sorted in the bytewise lexicographic
  #   order of their deterministic encodings; duplicate keys (identical
  #   deterministic key bytes) are refused with
  #   {CborDuplicateKeyError}.
  # * *Floating-point*: the shortest of binary16, binary32 and binary64
  #   that preserves the value bit-for-bit (`-0.0` stays negative and is
  #   distinct from `+0.0`; infinities become binary16); every NaN is the
  #   canonical half-precision quiet NaN `0xf9 7e00`.
  # * *Simple values*: `0..=19` in the initial byte (`0xe0..`),
  #   `false`/`true`/`null`/`undefined` as `0xf4..0xf7`, `32..=255` as
  #   `0xf8 <byte>`; the reserved range `24..=31` is refused.
  # * *Text strings* must be valid UTF-8 (each chunk of an
  #   indefinite-length text string is validated on its own).
  # * *Tags* are preserved, with the shortest tag-number argument
  #   encoding.
  #
  # == Hazard limits
  #
  # Nesting deeper than {MAX_DEPTH} (128) and documents with more than
  # {MAX_NODES} (1,000,000) data items are refused with
  # {Canon::SizeLimitExceededError} (limit_type `:cbor_depth` /
  # `:cbor_nodes`), so neither the recursive decoder nor the encoder can
  # be driven into stack exhaustion by hostile input.
  #
  # == Idempotence
  #
  # `canonical_form(canonical_form(x)) == canonical_form(x)` for every
  # valid CBOR `x`: the canonical output is itself deterministic, so
  # {parse_strict} accepts it and {encode_deterministic} reproduces it
  # byte-for-byte.
  module Cbor
    # Default digest algorithm for {canonical_digest} (any OpenSSL
    # digest name is accepted).
    DEFAULT_ALGORITHM = "sha256"

    # Maximum nesting depth of arrays, maps and tags accepted by the
    # decoder and the encoder.
    MAX_DEPTH = 128

    # Maximum number of data items accepted in one document.
    MAX_NODES = 1_000_000

    # Largest unsigned 64-bit argument (integer and tag-number range).
    UINT64_MAX = 0xffff_ffff_ffff_ffff

    autoload :ArrayValue, "canon/cbor/value"
    autoload :BoolValue, "canon/cbor/value"
    autoload :BytesValue, "canon/cbor/value"
    autoload :Comparison, "canon/cbor/comparison"
    autoload :Decoder, "canon/cbor/decoder"
    autoload :Difference, "canon/cbor/comparison"
    autoload :DiffResult, "canon/cbor/comparison"
    autoload :Encoder, "canon/cbor/encoder"
    autoload :FloatValue, "canon/cbor/value"
    autoload :MapValue, "canon/cbor/value"
    autoload :NegativeValue, "canon/cbor/value"
    autoload :NullValue, "canon/cbor/value"
    autoload :SimpleValue, "canon/cbor/value"
    autoload :TagValue, "canon/cbor/value"
    autoload :TextValue, "canon/cbor/value"
    autoload :UndefinedValue, "canon/cbor/value"
    autoload :UnsignedValue, "canon/cbor/value"
    autoload :Value, "canon/cbor/value"

    module_function

    # Parses any well-formed CBOR data item (definite or indefinite
    # length, preferred or non-preferred serialization). Indefinite
    # strings, arrays and maps are normalized into their definite-length
    # data model.
    #
    # @param input [String] the CBOR bytes (any encoding; read as bytes)
    # @return [Value] the decoded data model
    # @raise [CborParseError] for malformed input, invalid UTF-8 in a
    #   text string, reserved additional information, reserved simple
    #   values (24..=31), a break stop code outside an indefinite-length
    #   item, or trailing bytes
    # @raise [CborDuplicateKeyError] for a map whose keys have identical
    #   deterministic encodings
    # @raise [Canon::SizeLimitExceededError] when nesting exceeds
    #   MAX_DEPTH or the node count exceeds MAX_NODES
    def parse(input)
      Decoder.parse(input, strict: false)
    end

    # Parses input that already satisfies the RFC 8949 Section 4.2.1
    # core deterministic encoding requirements. Every input accepted
    # here is byte-identical to its canonical form.
    #
    # @param input [String] the CBOR bytes
    # @return [Value] the decoded data model
    # @raise [CborNotDeterministicError] for valid CBOR that is not
    #   deterministically encoded (indefinite-length item, non-preferred
    #   argument or floating-point encoding, unsorted map keys)
    # @raise [CborParseError, CborDuplicateKeyError, Canon::SizeLimitExceededError]
    #   as {parse}
    def parse_strict(input)
      Decoder.parse(input, strict: true)
    end

    # Encodes +value+ in the RFC 8949 Section 4.2.1 core deterministic
    # encoding: shortest argument encoding, definite lengths only, map
    # keys sorted bytewise-lexicographically on their deterministic
    # encodings, and the shortest floating-point form that preserves the
    # value (NaN is the half-precision quiet NaN `0xf9 7e00`).
    #
    # @param value [Value] the data model to encode
    # @return [String] the canonical bytes (ASCII-8BIT)
    # @raise [CborDuplicateKeyError] for a map with duplicate keys
    # @raise [CborEncodeError] for a reserved simple value (24..=31)
    # @raise [Canon::SizeLimitExceededError] when nesting exceeds MAX_DEPTH
    def encode_deterministic(value)
      Encoder.encode_deterministic(value)
    end

    # Returns the RFC 8949 Section 4.2.1 deterministic encoding of any
    # well-formed CBOR input.
    #
    # The canon-rs native engine ({Canon::Native.cbor_canonical_form})
    # serves as the fast path when the magnus extension is loaded and
    # +input+ is a String; `native: false` forces the pure-Ruby lane,
    # `native: true` forces the native lane, and `native: :auto` (the
    # default) uses native when available. Any native failure falls back
    # to the pure-Ruby lane, so refusals keep this library's exception
    # classes and messages exactly.
    #
    # @param input [String] the CBOR bytes
    # @param native [Symbol, Boolean] :auto, true or false
    # @return [String] the canonical bytes (ASCII-8BIT)
    # @raise [CborParseError, CborDuplicateKeyError, CborEncodeError, Canon::SizeLimitExceededError]
    #   as {parse} and {encode_deterministic}
    def canonical_form(input, native: :auto)
      ok, value = native_attempt(native, input) do
        Canon::Native.cbor_canonical_form(input)
      end
      return value if ok

      pure_canonical_form(input)
    end

    # Lowercase hex digest of the deterministic encoding of +input+
    # (SHA-256 by default).
    #
    # @param input [String] the CBOR bytes
    # @param algorithm [String, Symbol] any OpenSSL digest name
    # @param native [Symbol, Boolean] :auto, true or false
    # @return [String] the hex digest of the canonical bytes
    # @raise [CborParseError, CborDuplicateKeyError, CborEncodeError, Canon::SizeLimitExceededError]
    #   as {canonical_form}
    def canonical_digest(input, algorithm: DEFAULT_ALGORITHM,
                         native: :auto)
      digest = OpenSSL::Digest.new(algorithm.to_s)
      if sha256_digest?(digest)
        ok, value = native_attempt(native, input) do
          Canon::Native.cbor_canonical_digest(input)
        end
        return value if ok
      end
      digest.hexdigest(canonical_form(input, native: native))
    end

    # True when two CBOR documents are equivalent: they have the same
    # decoded data model and therefore the same canonical form.
    #
    # @param first [String] the first CBOR document
    # @param second [String] the second CBOR document
    # @param native [Symbol, Boolean] :auto, true or false
    # @return [Boolean]
    # @raise [CborParseError, CborDuplicateKeyError, Canon::SizeLimitExceededError]
    #   for malformed CBOR input
    def equivalent?(first, second, native: :auto)
      if first.is_a?(String) && second.is_a?(String)
        ok, value = native_attempt(native, first) do
          Canon::Native.cbor_equivalent(first, second)
        end
        return value if ok
      end
      pure_canonical_form(first) == pure_canonical_form(second)
    end

    # Structured comparison of two CBOR documents over the data model.
    #
    # @param first [String] the first CBOR document
    # @param second [String] the second CBOR document
    # @param native [Symbol, Boolean] :auto, true or false
    # @return [DiffResult] the differences in deterministic document order
    # @raise [CborParseError, CborDuplicateKeyError, Canon::SizeLimitExceededError]
    #   for malformed CBOR input
    def diff(first, second, native: :auto)
      if first.is_a?(String) && second.is_a?(String)
        ok, value = native_attempt(native, first) do
          Canon::Native.cbor_diff(first, second)
        end
        return native_diff_result(value) if ok
      end
      Comparison.diff(first, second)
    end

    # The pure-Ruby canonical form, independent of the engine option.
    def pure_canonical_form(input)
      Encoder.encode_deterministic(parse(input))
    end

    # Runs the native block when the engine option selects it and
    # +input+ is a String. Returns `[true, result]` on success; on a
    # native failure returns `[false, nil]` for `:auto` (the caller
    # falls back to the pure-Ruby lane for exact Ruby error semantics)
    # and re-raises for explicit `native: true`.
    def native_attempt(native, input)
      return [false, nil] unless input.is_a?(String)
      return [false, nil] unless Canon::Native.enabled?(native)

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

    # Builds the Ruby {DiffResult} from the native `{ "equivalent",
    # "differences" }` payload.
    def native_diff_result(payload)
      differences = payload.fetch("differences").map do |entry|
        Difference.new(
          path: entry.fetch("path"),
          kind: entry.fetch("kind").to_sym,
          message: entry.fetch("message"),
          value_a: entry["value_a"],
          value_b: entry["value_b"],
        )
      end
      DiffResult.new(differences)
    end

    private_class_method :native_attempt, :sha256_digest?,
                         :native_diff_result
  end
end
