# frozen_string_literal: true

require "openssl"

module Canon
  # Agent-payload canonicalization helpers (moxml/canon#480).
  #
  # The 2026 agent-interop protocols sign RFC 8785 JCS preimages or
  # deterministic CBOR claims: A2A Agent Cards, MCP/VERNOT signed
  # messages, SCITT payload bindings, x402 payment receipts and C2PA
  # claims. This module is the single entry point for the bytes those
  # signatures cover:
  #
  # * {jcs_preimage} — the strict RFC 8785 JCS preimage of a JSON
  #   payload, refusing non-I-JSON input: non-finite numbers, lone
  #   surrogates, duplicate object keys, invalid UTF-8 and integers
  #   beyond the IEEE 754 exact-integer range. `-0.0` serializes as
  #   `0`; object keys sort by UTF-16 code units.
  # * {digest} — the lowercase hex digest of {jcs_preimage}.
  # * {cbor_canonical_form} / {cbor_digest} — RFC 8949 Section 4.2.1
  #   deterministic CBOR bytes and their digest, delegating to
  #   {Canon::Cbor}.
  # * {jws_signing_input} — the RFC 7515 Section 5.1 signing input over
  #   a JCS-canonicalized header and payload.
  # * {jwk_thumbprint} / {jwk_thumbprint_preimage} — the RFC 7638 JWK
  #   thumbprint and its canonical JSON preimage.
  #
  # The JWS/JWK helpers delegate to {Canon::Xmldsig} when that toolkit
  # is present and otherwise run the same JCS + base64url recipe
  # locally, so this module works without it. The proof/agent receipt
  # layers live in submodules added for moxml/canon#524:
  #
  # * {Jws} — RFC 7515 compact/detached signing inputs and signature
  #   verification over JCS (EdDSA, ES256/384/512, RS256/384/512,
  #   PS256/384/512).
  # * {AgentCard} — A2A v1.0 §8.4 Agent Card signing and verification.
  # * {SignedReceipt} — A2A `signed-receipts/v1` receipts with the
  #   three-result verification (VALID / INVALID / UNVERIFIABLE_KEY).
  # * {PqDelegation} — draft-durga-pquip-pqc-agentic-delegation-02 hybrid
  #   Ed25519 + ML-DSA-65 envelope preimage, composite kid and
  #   verification. The JCS/JWK helpers above perform no cryptography
  #   beyond digesting; the submodules use {Canon::DataIntegrity::Crypto}
  #   (OpenSSL 3.5+).
  module AgentPayload
    autoload :AgentCard, "canon/agent_payload/agent_card"
    autoload :Jws, "canon/agent_payload/jws"
    autoload :PqDelegation, "canon/agent_payload/pq_delegation"
    autoload :Sha3, "canon/agent_payload/sha3"
    autoload :SignedReceipt, "canon/agent_payload/signed_receipt"

    # Raised for non-I-JSON payloads and invalid helper input.
    class Error < ::Canon::Error
      # One of :non_finite, :lone_surrogate, :duplicate_key,
      # :invalid_utf8, :integer_out_of_range, :malformed_json or
      # :invalid_input.
      attr_reader :reason

      def initialize(message, reason: :invalid_input)
        @reason = reason
        super(message)
      end
    end

    # Default digest algorithm for {digest} and {jwk_thumbprint}.
    DEFAULT_DIGEST_ALGORITHM = :sha256

    # Required JWK members per kty, in RFC 7638 Section 3.2 lexicographic
    # order (RFC 7518 for RSA/EC/oct, RFC 8037 Section 2 for OKP).
    JWK_REQUIRED_MEMBERS = {
      "RSA" => %w[e kty n].freeze,
      "EC" => %w[crv kty x y].freeze,
      "OKP" => %w[crv kty x].freeze,
      "oct" => %w[k kty].freeze,
    }.freeze

    module_function

    # The strict RFC 8785 JCS canonical preimage of an agent payload.
    #
    # @param payload [String, Hash, Array, Integer, Float, true, false, nil]
    #   a JSON document as text (String) or an already-parsed Ruby
    #   object graph. Hash keys may be Strings or Symbols.
    # @return [String] the canonical JSON text (UTF-8)
    # @raise [Error] for non-I-JSON input (see the reason table on
    #   {Error})
    def jcs_preimage(payload)
      case payload
      when String
        canonicalize_json_text(utf8_text(payload, "JSON text"))
      when Hash, Array, Integer, Float, true, false, nil
        canonicalize_value(normalize_value(payload))
      else
        raise Error.new(
          "agent payload must be JSON data or JSON text; got #{payload.class}",
          reason: :invalid_input,
        )
      end
    end

    # The lowercase hex digest of {jcs_preimage}.
    #
    # @param payload [String, Hash, Array, Integer, Float, true, false, nil]
    #   the payload (see {jcs_preimage})
    # @param algorithm [String, Symbol] any OpenSSL digest name
    # @return [String] the hex digest of the JCS preimage bytes
    def digest(payload, algorithm: DEFAULT_DIGEST_ALGORITHM)
      hex_digest(jcs_preimage(payload), algorithm)
    end

    # The RFC 8949 Section 4.2.1 deterministic encoding of a CBOR
    # claim (delegates to {Canon::Cbor.canonical_form}).
    #
    # @param cbor_bytes [String] any well-formed CBOR as bytes
    # @return [String] the canonical CBOR bytes (ASCII-8BIT)
    # @raise [Canon::CborError] for malformed or non-encodable CBOR
    def cbor_canonical_form(cbor_bytes)
      ensure_cbor_bytes!(cbor_bytes)
      Canon::Cbor.canonical_form(cbor_bytes)
    end

    # The lowercase hex digest of {cbor_canonical_form}
    # (delegates to {Canon::Cbor.canonical_digest}).
    #
    # @param cbor_bytes [String] any well-formed CBOR as bytes
    # @param algorithm [String, Symbol] any OpenSSL digest name
    # @return [String] the hex digest of the canonical CBOR bytes
    # @raise [Canon::CborError] for malformed or non-encodable CBOR
    def cbor_digest(cbor_bytes, algorithm: Canon::Cbor::DEFAULT_ALGORITHM)
      ensure_cbor_bytes!(cbor_bytes)
      Canon::Cbor.canonical_digest(cbor_bytes, algorithm: algorithm)
    end

    # The RFC 7515 Section 5.1 JWS signing input:
    # BASE64URL(UTF8(JCS(header))) || '.' || BASE64URL(payload).
    # A Hash/Array payload is JCS-canonicalized; a String payload is
    # raw payload octets. Delegates to {Canon::Xmldsig.jcs_signing_input}
    # when that toolkit is loaded.
    #
    # @param header [Hash] the JWS protected header (String or Symbol
    #   keys)
    # @param payload [Hash, Array, String] the payload object or raw
    #   octets
    # @return [String] the ASCII signing input
    # @raise [Error] for non-I-JSON headers or payloads
    def jws_signing_input(header, payload)
      unless header.is_a?(Hash)
        raise Error.new("JWS header must be a Hash", reason: :invalid_input)
      end

      normalized_header = normalize_value(header)
      normalized_payload =
        case payload
        when String then payload
        when Hash, Array then normalize_value(payload)
        else
          raise Error.new(
            "JWS payload must be a Hash, Array, or String of bytes; " \
            "got #{payload.class}",
            reason: :invalid_input,
          )
        end

      if defined?(::Canon::Xmldsig)
        translate_errors do
          ::Canon::Xmldsig.jcs_signing_input(normalized_header,
                                             normalized_payload)
        end
      else
        jws_signing_input_local(normalized_header, normalized_payload)
      end
    end

    # The RFC 7638 Section 3 step-1 canonical JSON preimage of a JWK
    # thumbprint: the JCS object holding only the required members for
    # the key's kty.
    #
    # @param jwk [Hash] the JWK (String or Symbol keys)
    # @return [String] the canonical JSON text of the required members
    # @raise [Error] for a malformed JWK or unsupported kty
    def jwk_thumbprint_preimage(jwk)
      canonicalize_value(thumbprint_members(jwk))
    end

    # The RFC 7638 JWK thumbprint: the unpadded base64url digest, under
    # +digest+ (SHA-256 by default), of {jwk_thumbprint_preimage}.
    # Delegates to {Canon::Xmldsig.jwk_thumbprint} when that toolkit is
    # loaded.
    #
    # @param jwk [Hash] the JWK (String or Symbol keys)
    # @param digest [String, Symbol] any OpenSSL digest name
    # @return [String] the base64url thumbprint
    # @raise [Error] for a malformed JWK, unsupported kty, or invalid
    #   digest algorithm
    def jwk_thumbprint(jwk, digest: DEFAULT_DIGEST_ALGORITHM)
      members = thumbprint_members(jwk)
      if defined?(::Canon::Xmldsig)
        translate_errors do
          ::Canon::Xmldsig.jwk_thumbprint(members, digest: digest)
        end
      else
        base64url(raw_digest(canonicalize_value(members), digest))
      end
    end

    def ensure_cbor_bytes!(cbor_bytes)
      return if cbor_bytes.is_a?(String)

      raise Error.new(
        "CBOR payload must be a String of bytes; got #{cbor_bytes.class}",
        reason: :invalid_input,
      )
    end

    # Inputs arrive normalized: header is a String-keyed Hash,
    # payload is a String of raw octets or a normalized JSON graph.
    def jws_signing_input_local(header, payload)
      header_json = canonicalize_value(header)
      payload_bytes = payload.is_a?(String) ? payload : canonicalize_value(payload)
      "#{base64url(header_json)}.#{base64url(payload_bytes)}"
    end

    def canonicalize_json_text(json)
      if lone_surrogate_escape?(json)
        raise Error.new(
          "JSON text contains an unpaired surrogate escape",
          reason: :lone_surrogate,
        )
      end

      ::Canon::Json::JCS.canonicalize(json)
    rescue Error
      raise
    rescue ::Canon::Json::JCS::Error => e
      raise error_for_jcs(e), cause: e
    rescue ::Yeptris::Error => e
      raise Error.new("malformed JSON: #{e.message}",
                      reason: :malformed_json), cause: e
    end

    def canonicalize_value(value)
      ::Canon::Json::JCS.serialize(value)
    rescue ::Canon::Json::JCS::Error => e
      raise error_for_jcs(e), cause: e
    end

    def normalize_value(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, child), converted|
          name = normalize_key(key)
          if converted.key?(name)
            raise Error.new(
              %(duplicate key "#{name}" in JSON object),
              reason: :duplicate_key,
            )
          end

          converted[name] = normalize_value(child)
        end
      when Array
        value.map { |child| normalize_value(child) }
      when String
        utf8_text(value, "JSON string")
      when Integer, Float, true, false, nil
        value
      else
        raise Error.new(
          "JSON values must be String, Number, Boolean, null, Array, or " \
          "Hash; got #{value.class}",
          reason: :invalid_input,
        )
      end
    end

    def normalize_key(key)
      case key
      when String then utf8_text(key, "JSON object key")
      when Symbol then utf8_text(key.to_s, "JSON object key")
      else
        raise Error.new(
          "JSON object keys must be Strings or Symbols; got #{key.class}",
          reason: :invalid_input,
        )
      end
    end

    # Every String entering JCS must be UTF-8; binary Strings are
    # reinterpreted as UTF-8 bytes so an invalid byte sequence is
    # refused instead of being read as Latin-1 code points.
    def utf8_text(value, label)
      text = value
      case text.encoding
      when Encoding::UTF_8
        # validated below
      when Encoding::US_ASCII
        return text.encode(Encoding::UTF_8)
      when Encoding::ASCII_8BIT
        text = text.dup.force_encoding(Encoding::UTF_8)
      else
        raise Error.new(
          "#{label} must be UTF-8 encoded; got #{text.encoding}",
          reason: :invalid_utf8,
        )
      end
      unless text.valid_encoding?
        raise Error.new(
          "#{label} must be valid UTF-8 without lone surrogates",
          reason: :invalid_utf8,
        )
      end

      text.encoding == Encoding::UTF_8 ? text : text.encode(Encoding::UTF_8)
    end

    # RFC 8785 Section 3.2.2.2: unpaired surrogate escapes MUST cause a
    # compliant implementation to fail. Scan JSON strings for `\uXXXX`
    # surrogate escapes without a partner; a valid high+low pair is
    # skipped whole. Only ASCII escapes are inspected, so this runs on
    # the raw JSON text before the engine parse.
    def lone_surrogate_escape?(json)
      index = 0
      in_string = false
      while index < json.length
        char = json[index]
        if !in_string
          in_string = char == '"'
          index += 1
        elsif char == '"'
          in_string = false
          index += 1
        elsif char != "\\"
          index += 1
        else
          width = escape_width(json, index)
          return true if width.zero?

          index += width
        end
      end
      false
    end

    # The length in characters of the escape starting at +index+, or 0
    # for an unpaired surrogate escape: a lone low surrogate, or a high
    # surrogate not immediately followed by a low surrogate.
    def escape_width(json, index)
      return 2 unless json[index + 1] == "u"

      unit = unicode_unit(json, index + 2)
      return 6 unless unit
      return 6 unless unit.between?(0xD800, 0xDFFF)
      return 0 if unit >= 0xDC00

      low = json[index + 6, 2] == "\\u" ? unicode_unit(json, index + 8) : nil
      return 0 unless low&.between?(0xDC00, 0xDFFF)

      12
    end

    def unicode_unit(json, start)
      hex = json[start, 4]
      return nil unless hex && /\A[0-9a-fA-F]{4}\z/.match?(hex)

      hex.to_i(16)
    end

    def translate_errors
      yield
    rescue Error
      raise
    rescue ::Canon::Json::JCS::Error => e
      raise error_for_jcs(e), cause: e
    rescue ::Canon::Error => e
      raise Error.new(e.message, reason: reason_from_message(e.message)), cause: e
    end

    def error_for_jcs(error)
      reason = reason_from_message(error.message)
      if reason == :invalid_input &&
          error.cause.is_a?(::Yeptris::JSON::ParseError)
        reason = :malformed_json
      end
      Error.new(error.message, reason: reason)
    end

    def reason_from_message(message)
      case message
      when /duplicate/i then :duplicate_key
      when /finite/i then :non_finite
      when /I-JSON/ then :integer_out_of_range
      when /surrogate/i then :lone_surrogate
      when /UTF-8|UTF-16|UTF8|UTF16/i then :invalid_utf8
      else :invalid_input
      end
    end

    def thumbprint_members(jwk)
      normalized = normalize_value(jwk)
      unless normalized.is_a?(Hash)
        raise Error.new("JWK must be a Hash", reason: :invalid_input)
      end

      kty = normalized["kty"]
      unless kty.is_a?(String)
        raise Error.new(
          "JWK member \"kty\" is required and must be a String",
          reason: :invalid_input,
        )
      end

      required = JWK_REQUIRED_MEMBERS[kty]
      unless required
        raise Error.new("Unsupported JWK kty: #{kty.inspect}",
                        reason: :invalid_input)
      end

      required.each_with_object({}) do |name, members|
        value = normalized[name]
        unless value.is_a?(String) && !value.empty?
          raise Error.new(
            "JWK #{kty} member #{name.inspect} is required and must be a " \
            "non-empty String",
            reason: :invalid_input,
          )
        end

        members[name] = value
      end
    end

    def hex_digest(bytes, algorithm)
      ::OpenSSL::Digest.new(algorithm.to_s).hexdigest(bytes)
    rescue ::RuntimeError => e
      raise Error.new("Unsupported digest algorithm: #{algorithm.inspect}",
                      reason: :invalid_input), cause: e
    end

    def raw_digest(bytes, algorithm)
      ::OpenSSL::Digest.digest(algorithm.to_s, bytes)
    rescue ::RuntimeError => e
      raise Error.new("Unsupported digest algorithm: #{algorithm.inspect}",
                      reason: :invalid_input), cause: e
    end

    # RFC 7515 Section 2 BASE64URL: base64url without padding.
    def base64url(bytes)
      [bytes].pack("m0").tr("+/", "-_").delete("=")
    end

    private_class_method :ensure_cbor_bytes!, :jws_signing_input_local,
                         :canonicalize_json_text, :canonicalize_value,
                         :normalize_value, :normalize_key, :utf8_text,
                         :lone_surrogate_escape?, :escape_width, :unicode_unit,
                         :translate_errors, :error_for_jcs,
                         :reason_from_message, :thumbprint_members,
                         :hex_digest, :raw_digest, :base64url
  end
end
