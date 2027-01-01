# frozen_string_literal: true

require "openssl"

module Canon
  # COSE_Sign1 signing and verification over RFC 8949 Section 4.2.1
  # deterministic CBOR, with SCITT (RFC 9942 / RFC 9943) and C2PA 2.2
  # claim-signature helpers (moxml/canon#525).
  #
  # * {Sign1} — COSE_Sign1 create, decode and verify (RFC 9052 §4.2 and
  #   §4.4), with a pluggable cryptographic backend ({Backend} by
  #   default: EdDSA, ES256/384/512, RS256/384/512 and PS256/384/512
  #   through OpenSSL).
  # * {Scitt} — SCITT Signed Statements, Transparent Statements,
  #   RFC 9162 inclusion and consistency receipts, and their preimage
  #   helpers.
  # * {C2pa} — C2PA 2.2 claim payload, `Sig_structure` preimage, claim
  #   signing and verification (detached `COSE_Sign1_Tagged`, context
  #   `Signature1`, empty `external_aad`).
  #
  # Every structure produced by this module is encoded with
  # {Canon::Cbor.encode_deterministic}. Verification accepts well-formed
  # CBOR (including non-deterministic encodings produced by other
  # implementations) while always computing `Sig_structure` with the
  # deterministic encoding required by RFC 9052 §9; the `protected`
  # header bytes are included verbatim in `Sig_structure`, as the
  # signature covers that exact serialization.
  module Cose
    # CBOR tag for COSE_Sign1_Tagged (RFC 9052 Section 4.2).
    TAG_COSE_SIGN1 = 18

    # COSE header parameter labels.
    HEADER_ALG = 1
    HEADER_CRIT = 2
    HEADER_CONTENT_TYPE = 3
    HEADER_KID = 4
    HEADER_IV = 5
    HEADER_PARTIAL_IV = 6
    HEADER_COUNTER_SIGNATURE = 7
    HEADER_CWT_CLAIMS = 15
    HEADER_X5CHAIN = 33
    HEADER_X5T = 34
    HEADER_RECEIPTS = 394
    HEADER_VDS = 395
    HEADER_VDP = 396

    # CWT Claims labels (RFC 8392).
    CWT_ISS = 1
    CWT_SUB = 2

    # COSE Verifiable Data Structure algorithm identifier RFC9162_SHA256.
    VDS_RFC9162_SHA256 = 1

    # COSE Verifiable Data Structure proof labels (RFC 9942).
    PROOF_INCLUSION = -1
    PROOF_CONSISTENCY = -2

    # COSE_Sign1 `Sig_structure` context text string.
    CONTEXT_SIGNATURE1 = "Signature1"

    # Empty byte string used for absent protected headers and
    # `external_aad`.
    EMPTY_BYTES = "".b.freeze

    # COSE algorithm registry entries supported by the default backend,
    # mapped to their JWS algorithm names and signature families.
    ALGORITHMS = {
      -7 => { name: "ES256", jws: "ES256", kind: :ecdsa }.freeze,
      -8 => { name: "EdDSA", jws: "EdDSA", kind: :eddsa }.freeze,
      -35 => { name: "ES384", jws: "ES384", kind: :ecdsa }.freeze,
      -36 => { name: "ES512", jws: "ES512", kind: :ecdsa }.freeze,
      -37 => { name: "PS256", jws: "PS256", kind: :rsa_pss }.freeze,
      -38 => { name: "PS384", jws: "PS384", kind: :rsa_pss }.freeze,
      -39 => { name: "PS512", jws: "PS512", kind: :rsa_pss }.freeze,
      -257 => { name: "RS256", jws: "RS256", kind: :rsa }.freeze,
      -258 => { name: "RS384", jws: "RS384", kind: :rsa }.freeze,
      -259 => { name: "RS512", jws: "RS512", kind: :rsa }.freeze,
    }.freeze

    # Raised for malformed COSE, SCITT or C2PA structures and invalid
    # input. +reason+ is a Symbol classifying the failure.
    class Error < ::Canon::Error
      attr_reader :reason

      def initialize(message, reason: :invalid_input)
        @reason = reason
        super(message)
      end
    end

    # Wrapper returned by {from_cbor_value} for tagged CBOR values
    # embedded in headers or claims.
    Tagged = Struct.new(:tag, :content)

    autoload :Backend, "canon/cose/backend"
    autoload :C2pa, "canon/cose/c2pa"
    autoload :Key, "canon/cose/key"
    autoload :Scitt, "canon/cose/scitt"
    autoload :Sign1, "canon/cose/sign1"

    module_function

    # The supported COSE algorithm identifiers (integers).
    def supported_algorithms
      ALGORITHMS.keys
    end

    # Registry information for a COSE algorithm identifier.
    #
    # @param alg [Integer] a COSE algorithm identifier (for example -7)
    # @return [Hash] `:name`, `:jws`, `:kind` and `:id`
    # @raise [Error] with reason :unsupported_algorithm
    def algorithm_info(alg)
      unless alg.is_a?(Integer) && ALGORITHMS.key?(alg)
        raise Error.new("unsupported COSE algorithm: #{alg.inspect}",
                        reason: :unsupported_algorithm)
      end

      ALGORITHMS.fetch(alg).merge(id: alg)
    end

    # The canonical COSE algorithm name for an identifier.
    def algorithm_name(alg)
      algorithm_info(alg)[:name]
    end

    # Converts a Ruby object graph into a {Canon::Cbor::Value}.
    #
    # Strings encoded as ASCII-8BIT become CBOR byte strings; other
    # Strings become CBOR text strings. Hashes become CBOR maps; keys
    # must be Integers, UTF-8 Strings or {Canon::Cbor::Value} objects.
    def to_cbor_value(value)
      case value
      when ::Canon::Cbor::Value then value
      when Integer then integer_value(value)
      when String then string_value(value)
      when Array
        ::Canon::Cbor::Value.array(value.map { |item| to_cbor_value(item) })
      when Hash then map_value(value)
      when true then ::Canon::Cbor::Value.boolean(true)
      when false then ::Canon::Cbor::Value.boolean(false)
      when nil then ::Canon::Cbor::Value.null
      when Float then ::Canon::Cbor::Value.float(value)
      else
        raise Error.new(
          "cannot convert #{value.class} to a CBOR value",
          reason: :invalid_input,
        )
      end
    end

    # Converts a decoded {Canon::Cbor::Value} into Ruby objects:
    # integers, byte strings (ASCII-8BIT), text strings (UTF-8), Arrays,
    # Hashes, booleans, nil, Floats and {Tagged} wrappers.
    def from_cbor_value(value)
      case value
      when ::Canon::Cbor::UnsignedValue then value.argument
      when ::Canon::Cbor::NegativeValue then -1 - value.argument
      when ::Canon::Cbor::BytesValue then value.bytes
      when ::Canon::Cbor::TextValue then value.text
      when ::Canon::Cbor::ArrayValue
        value.items.map { |item| from_cbor_value(item) }
      when ::Canon::Cbor::MapValue then map_to_ruby(value)
      when ::Canon::Cbor::TagValue
        Tagged.new(value.tag, from_cbor_value(value.content))
      when ::Canon::Cbor::BoolValue then value.value
      when ::Canon::Cbor::NullValue then nil
      when ::Canon::Cbor::FloatValue then value.value
      else value
      end
    end

    # Deterministically encodes a Ruby object graph or CBOR value.
    def encode_cbor(value)
      ::Canon::Cbor.encode_deterministic(to_cbor_value(value))
    rescue ::Canon::CborError => e
      raise Error.new("cannot encode CBOR: #{e.message}",
                      reason: :invalid_cbor), cause: e
    end

    # Parses CBOR bytes, wrapping engine errors as {Error}.
    def parse_cbor(bytes, label: "CBOR")
      unless bytes.is_a?(String)
        raise Error.new("#{label} must be a String of bytes; got #{bytes.class}",
                        reason: :invalid_input)
      end

      ::Canon::Cbor.parse(bytes)
    rescue ::Canon::CborError => e
      raise Error.new("malformed #{label}: #{e.message}",
                      reason: :malformed_cbor), cause: e
    end

    # True when +value+ is a String usable as raw bytes.
    def bytes?(value)
      value.is_a?(String)
    end

    # Coerces a String argument into binary bytes; raises {Error} for
    # non-Strings.
    def bytes(value, label)
      unless value.is_a?(String)
        raise Error.new("#{label} must be a String of bytes; got #{value.class}",
                        reason: :invalid_input)
      end

      value.b
    end

    # Converts a header Hash into a CBOR map value whose labels are
    # integers or text strings (RFC 9052 Section 1.5).
    def header_map(value, label: "header")
      case value
      when nil then ::Canon::Cbor::Value.map([])
      when Hash
        entries = value.map do |key, child|
          name = header_label(key, label: label)
          [name, to_cbor_value(child)]
        end
        check_duplicate_labels!(entries, label: label)
        ::Canon::Cbor::Value.map(entries)
      when ::Canon::Cbor::MapValue
        validate_header_map(value, label: label)
        value
      else
        raise Error.new("#{label} must be a Hash; got #{value.class}",
                        reason: :invalid_header)
      end
    end

    # Decodes a CBOR header map into a Ruby Hash with integer or String
    # labels and native Ruby values (see {from_cbor_value}).
    def decode_header_map(value, label: "header")
      validate_header_map(value, label: label)
      map_to_ruby(value)
    end

    # Validates that a CBOR map uses only integer or text labels and has
    # no duplicate labels.
    def validate_header_map(value, label: "header")
      unless value.is_a?(::Canon::Cbor::MapValue)
        raise Error.new("#{label} must be a CBOR map", reason: :invalid_header)
      end

      seen = {}
      value.entries.each do |entry|
        key = entry[0]
        validate_header_label!(key, label: label)
        encoded = ::Canon::Cbor.encode_deterministic(key)
        if seen.key?(encoded)
          raise Error.new("duplicate label in #{label}",
                          reason: :duplicate_header_label)
        end
        seen[encoded] = true
      end
      value
    end

    # A deterministic encoding of a header label, used to compare labels
    # across the protected and unprotected buckets.
    def label_key(label)
      ::Canon::Cbor.encode_deterministic(to_cbor_value(label))
    end

    # Checks that no label appears in both header hashes.
    def check_disjoint_headers!(protected_header, unprotected_header)
      overlap = protected_header.keys.map { |key| label_key(key) } &
        unprotected_header.keys.map { |key| label_key(key) }
      return if overlap.empty?

      raise Error.new(
        "header label present in both protected and unprotected buckets",
        reason: :duplicate_header_label,
      )
    end

    def integer_value(value)
      if value >= 0
        unless value <= ::Canon::Cbor::UINT64_MAX
          raise Error.new("integer #{value} exceeds the CBOR uint64 range",
                          reason: :invalid_cbor)
        end

        ::Canon::Cbor::Value.unsigned(value)
      else
        argument = -1 - value
        unless argument <= ::Canon::Cbor::UINT64_MAX
          raise Error.new("integer #{value} is below the CBOR int64 range",
                          reason: :invalid_cbor)
        end

        ::Canon::Cbor::Value.negative(argument)
      end
    end

    def string_value(value)
      if value.encoding == Encoding::ASCII_8BIT
        ::Canon::Cbor::Value.bytes(value)
      else
        ::Canon::Cbor::Value.text(value)
      end
    rescue ArgumentError => e
      raise Error.new("invalid CBOR string: #{e.message}",
                      reason: :invalid_cbor), cause: e
    end

    def map_value(hash)
      entries = hash.map do |key, child|
        [to_cbor_value(key), to_cbor_value(child)]
      end
      ::Canon::Cbor::Value.map(entries)
    end

    def map_to_ruby(map)
      map.entries.each_with_object({}) do |(key, value), out|
        ruby_key = from_cbor_value(key)
        out[ruby_key] = from_cbor_value(value)
      end
    end

    def header_label(key, label:)
      return key if key.is_a?(::Canon::Cbor::Value)
      return integer_value(key) if key.is_a?(Integer)
      return ::Canon::Cbor::Value.text(key) if text_label?(key)

      raise Error.new(
        "#{label} label must be an Integer or UTF-8 String; got #{key.class}",
        reason: :invalid_header_label,
      )
    end

    def text_label?(key)
      key.is_a?(String) && key.encoding != Encoding::ASCII_8BIT
    end

    def validate_header_label!(value, label: "header")
      return if value.is_a?(::Canon::Cbor::UnsignedValue) ||
        value.is_a?(::Canon::Cbor::NegativeValue) ||
        value.is_a?(::Canon::Cbor::TextValue)

      raise Error.new(
        "#{label} label must be an integer or text string",
        reason: :invalid_header_label,
      )
    end

    def check_duplicate_labels!(entries, label:)
      seen = {}
      entries.each do |entry|
        encoded = ::Canon::Cbor.encode_deterministic(entry[0])
        if seen.key?(encoded)
          raise Error.new("duplicate label in #{label}",
                          reason: :duplicate_header_label)
        end
        seen[encoded] = true
      end
    end

    private_class_method :integer_value, :string_value, :map_value,
                         :map_to_ruby, :header_label, :text_label?,
                         :validate_header_label!, :check_duplicate_labels!
  end
end
