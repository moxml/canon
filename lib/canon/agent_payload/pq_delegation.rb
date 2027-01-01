# frozen_string_literal: true

require "openssl"

module Canon
  module AgentPayload
    # PQ hybrid delegation envelope helpers for
    # draft-durga-pquip-pqc-agentic-delegation-02 (moxml/canon#524).
    #
    # The signing transcript is:
    #
    #   PreImage = ASCII("PQ-AGENTIC-DELEGATION-V1") || 0x00
    #              || UTF8(JCS(envelope without "signatures"))
    #
    # Both `signatures.ed25519` (pure Ed25519, 64 bytes) and
    # `signatures.ml_dsa_65` (pure ML-DSA-65, empty ctx, 3,309 bytes)
    # sign the identical PreImage, unpadded base64url. The composite key
    # identifier is
    #
    #   kid = "shake256:" || base64url(SHAKE256(Ed25519_pk_32 ||
    #                                            ML_DSA_65_pk_1952, 32))
    #
    # Verification follows the draft's strict order: MALFORMED →
    # KID_MISMATCH → SIGNATURE_INVALID → EXPIRED → VALID.
    module PqDelegation
      DOMAIN = "PQ-AGENTIC-DELEGATION-V1"
      PREFIX = (DOMAIN.b + "\x00".b).freeze
      SUITE_ID = "HYBRID-ED25519-MLDSA65-SHAKE256"
      ED25519_PUBLIC_SIZE = 32
      ED25519_SIGNATURE_SIZE = 64
      MLDSA65_PUBLIC_SIZE = 1952
      MLDSA65_SIGNATURE_SIZE = 3309
      MAX_SAFE_INTEGER = (2**53) - 1
      CLOCK_SKEW = 60

      REQUIRED_FIELDS = %w[
        pq_profile suite_id policy_epoch policy_manifest_sha256
        invoker_pq_kid hop_chain_digests effective_scope
        clean_context_root iat exp nonce signatures
      ].freeze

      module_function

      # The JCS bytes of +envelope+ with its top-level `signatures`
      # member removed.
      def canonical_bytes(envelope)
        body = body_without_signatures(envelope)
        ::Canon::AgentPayload.jcs_preimage(body)
      end

      # The binary signing preimage:
      # `"PQ-AGENTIC-DELEGATION-V1" || 0x00 || JCS(envelope minus signatures)`.
      def preimage(envelope)
        PREFIX + canonical_bytes(envelope).b
      end

      # The hex form of {preimage}.
      def preimage_hex(envelope)
        preimage(envelope).unpack1("H*")
      end

      # The composite key identifier from the raw or hex Ed25519 and
      # ML-DSA-65 public keys.
      def composite_kid(ed25519_public_key:, ml_dsa_65_public_key:)
        ed = normalize_key(ed25519_public_key, ED25519_PUBLIC_SIZE)
        ml = normalize_key(ml_dsa_65_public_key, MLDSA65_PUBLIC_SIZE)
        digest = Sha3.shake256(ed + ml, 32)
        "shake256:#{::Canon::DataIntegrity::Multibase.base64url_encode(digest)}"
      end

      # Signs an envelope with both hybrid algorithms and returns a new
      # envelope carrying the `signatures` member.
      def sign(envelope, ed25519_private_key:, ml_dsa_65_private_key:)
        body = body_without_signatures(envelope)
        data = PREFIX + ::Canon::AgentPayload.jcs_preimage(body).b
        ed_sig = ::Canon::DataIntegrity::Crypto.sign(
          :ed25519, data, normalize_private_key(ed25519_private_key)
        )
        ml_sig = ::Canon::DataIntegrity::Crypto.sign(
          :mldsa65, data, normalize_private_key(ml_dsa_65_private_key)
        )
        body.merge(
          "signatures" => {
            "ed25519" => base64url(ed_sig),
            "ml_dsa_65" => base64url(ml_sig),
          },
        )
      end

      # Verifies an envelope.
      #
      # @param envelope [Hash, String] the envelope or its JSON text
      # @param ed25519_public_key [String, OpenSSL::PKey::PKey] raw/hex
      #   Ed25519 public key (or a key object)
      # @param ml_dsa_65_public_key [String, OpenSSL::PKey::PKey] raw/hex
      #   ML-DSA-65 public key (or a key object)
      # @param verification_time [Integer, Time] Unix seconds
      # @return [Symbol] :valid, :malformed, :kid_mismatch,
      #   :signature_invalid or :expired
      def verify(envelope, ed25519_public_key:, ml_dsa_65_public_key:,
                 verification_time:)
        parsed = parse_envelope(envelope)
        return :malformed if parsed.nil?

        structure = structure_check(parsed)
        return :malformed if structure.nil?

        ed_key = normalize_key(ed25519_public_key, ED25519_PUBLIC_SIZE)
        ml_key = normalize_key(ml_dsa_65_public_key, MLDSA65_PUBLIC_SIZE)
        expected_kid = composite_kid(
          ed25519_public_key: ed_key, ml_dsa_65_public_key: ml_key,
        )
        return :kid_mismatch unless parsed["invoker_pq_kid"] == expected_kid

        data = preimage(parsed)
        ed_sig, ml_sig = structure
        ed_ok = ::Canon::DataIntegrity::Crypto.verify(
          :ed25519, data, ed_sig, ed_key
        )
        ml_ok = ::Canon::DataIntegrity::Crypto.verify(
          :mldsa65, data, ml_sig, ml_key
        )
        return :signature_invalid unless ed_ok && ml_ok

        time = verification_time.is_a?(Time) ? verification_time.to_i : verification_time
        return :malformed unless time.is_a?(Integer)

        iat = parsed["iat"]
        exp = parsed["exp"]
        return :expired if time < (iat - CLOCK_SKEW) || time > (exp + CLOCK_SKEW)

        :valid
      rescue Error
        :malformed
      end

      def parse_envelope(envelope)
        hash =
          case envelope
          when Hash then envelope
          when String
            ::Canon::JsonParsing.parse(envelope, strict_duplicate_keys: true)
          end
        hash.is_a?(Hash) ? hash : nil
      rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError
        nil
      end

      def body_without_signatures(envelope)
        hash =
          case envelope
          when Hash then envelope
          when String
            parsed = parse_envelope(envelope)
            unless parsed
              raise Error.new("envelope must be a JSON object Hash or JSON text",
                              reason: :invalid_input)
            end

            parsed
          else
            raise Error.new(
              "envelope must be a Hash or JSON text; got #{envelope.class}",
              reason: :invalid_input,
            )
          end
        unless hash.is_a?(Hash)
          raise Error.new("envelope must be a JSON object",
                          reason: :invalid_input)
        end

        hash.except("signatures")
      end

      # Returns [ed_sig_bytes, ml_sig_bytes] when the envelope is
      # structurally valid, nil otherwise.
      def structure_check(envelope)
        return nil if envelope.key?("sig") || envelope.key?("signature")

        REQUIRED_FIELDS.each do |field|
          return nil unless envelope.key?(field)
          return nil if envelope[field].nil?
        end
        return nil unless envelope["pq_profile"].is_a?(String)
        return nil unless envelope["suite_id"].is_a?(String)
        return nil unless envelope["policy_epoch"].is_a?(Integer)
        return nil unless envelope["policy_manifest_sha256"].is_a?(String)
        return nil unless envelope["invoker_pq_kid"].is_a?(String)
        return nil unless envelope["hop_chain_digests"].is_a?(Array)
        return nil unless envelope["effective_scope"].is_a?(Array)
        return nil unless envelope["clean_context_root"].is_a?(String)
        return nil unless envelope["nonce"].is_a?(String)

        iat = envelope["iat"]
        exp = envelope["exp"]
        return nil unless iat.is_a?(Integer) && exp.is_a?(Integer)
        return nil unless iat.between?(0, MAX_SAFE_INTEGER)
        return nil unless exp.between?(0, MAX_SAFE_INTEGER)
        return nil unless exp > iat

        signatures = envelope["signatures"]
        return nil unless signatures.is_a?(Hash)
        return nil unless signatures.keys.sort == %w[ed25519 ml_dsa_65]

        ed_sig = decode_canonical_base64url(
          signatures["ed25519"], ED25519_SIGNATURE_SIZE
        )
        ml_sig = decode_canonical_base64url(
          signatures["ml_dsa_65"], MLDSA65_SIGNATURE_SIZE
        )
        return nil unless ed_sig && ml_sig

        [ed_sig, ml_sig]
      end

      def decode_canonical_base64url(text, expected_bytes)
        return nil unless text.is_a?(String) && !text.empty?
        return nil unless /\A[A-Za-z0-9_-]+\z/.match?(text)
        return nil if (text.length % 4) == 1

        decoded = base64url_decode(text)
        return nil unless decoded
        return nil unless decoded.bytesize == expected_bytes
        return nil unless base64url(decoded) == text

        decoded
      end

      def normalize_key(value, size)
        case value
        when OpenSSL::PKey::PKey
          raw_public_from_pkey(value, size)
        when String
          if value.bytesize == size * 2 && /\A[0-9a-fA-F]+\z/.match?(value)
            [value].pack("H*")
          elsif value.bytesize == size
            value.b
          else
            raise Error.new("public key has wrong size for the suite",
                            reason: :invalid_key)
          end
        else
          raise Error.new(
            "public key must be a hex/raw String or OpenSSL::PKey; " \
            "got #{value.class}",
            reason: :invalid_key,
          )
        end
      end

      def raw_public_from_pkey(key, size)
        algorithm = size == ED25519_PUBLIC_SIZE ? :ed25519 : :mldsa65
        info = ::Canon::DataIntegrity::Crypto::ALGORITHMS.fetch(algorithm)
        der = key.public_to_der
        prefix_size = info[:public_prefix].length / 2
        raw = der.byteslice(prefix_size, info[:public_size])
        unless raw && raw.bytesize == size
          raise Error.new("public key has wrong size for the suite",
                          reason: :invalid_key)
        end

        raw
      end

      def normalize_private_key(value)
        return value if value.is_a?(OpenSSL::PKey::PKey)

        if value.is_a?(String) && value.bytesize == 64 &&
            /\A[0-9a-fA-F]+\z/.match?(value)
          [value].pack("H*")
        else
          value
        end
      end

      def base64url(bytes)
        ::Canon::DataIntegrity::Multibase.base64url_encode(bytes)
      end

      def base64url_decode(text)
        ::Canon::DataIntegrity::Multibase.base64url_decode(text)
      rescue ::Canon::DataIntegrity::Error
        nil
      end

      private_class_method :parse_envelope, :body_without_signatures,
                           :structure_check, :decode_canonical_base64url,
                           :normalize_key, :raw_public_from_pkey,
                           :normalize_private_key, :base64url,
                           :base64url_decode
    end
  end
end
