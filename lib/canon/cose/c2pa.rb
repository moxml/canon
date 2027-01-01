# frozen_string_literal: true

module Canon
  module Cose
    # C2PA 2.2 claim signature helpers (Section 10.3.2.4 and Section
    # 13.2): the serialized claim CBOR payload, the deterministic
    # `Sig_structure` preimage, detached `COSE_Sign1_Tagged` claim
    # signing and verification.
    #
    # C2PA requires:
    #
    # * `payload` of `Sig_structure` is the serialized CBOR of the claim
    #   document; the COSE structure uses detached content (the COSE
    #   payload field is nil).
    # * `context` is `"Signature1"` and `external_aad` is a zero-length
    #   byte string.
    # * `alg` is present in the protected header as integer label 1 and
    #   is one of ES256, ES384, ES512, PS256, PS384, PS512 or EdDSA.
    # * The signature is a `COSE_Sign1_Tagged` (CBOR tag 18).
    #
    # This module covers the cryptographic envelope and preimage. Signer
    # identity credentials (X.509 `x5chain`/`x5t`), trust chains and
    # timestamps are the caller's responsibility.
    module C2pa
      # Allowed C2PA 2.2 claim signature algorithms (Section 13.2.1).
      ALLOWED_ALGORITHMS = [
        -7,  # ES256
        -35, # ES384
        -36, # ES512
        -37, # PS256
        -38, # PS384
        -39, # PS512
        -8,  # EdDSA (Ed25519 only)
      ].freeze

      # Result of {C2pa.verify_claim}.
      class VerificationResult
        attr_reader :reason, :message, :claim_bytes, :claim

        def initialize(valid:, reason: nil, message: nil, claim_bytes: nil,
                       claim: nil)
          @valid = valid ? true : false
          @reason = reason
          @message = message
          @claim_bytes = claim_bytes
          @claim = claim
          freeze
        end

        def valid?
          @valid
        end

        def invalid?
          !@valid
        end

        def protected_header
          @message&.protected_header
        end

        def unprotected_header
          @message&.unprotected_header
        end

        def alg
          @message&.alg
        end

        def signature
          @message&.signature
        end

        def ==(other)
          other.is_a?(VerificationResult) &&
            valid? == other.valid? &&
            reason == other.reason &&
            message == other.message &&
            claim_bytes == other.claim_bytes
        end
      end

      module_function

      # The deterministic CBOR serialization of a C2PA claim document.
      #
      # @param claim [Hash, Array, Canon::Cbor::Value, String] a claim
      #   object graph, CBOR value, or already serialized claim bytes
      # @return [String] deterministic CBOR bytes (ASCII-8BIT)
      # @raise [Canon::Cose::Error] for non-map or non-deterministic
      #   claims
      def claim_cbor(claim)
        case claim
        when String
          validate_deterministic_claim!(claim)
        else
          bytes = Cose.encode_cbor(claim)
          validate_claim_map!(Cose.parse_cbor(bytes, label: "claim"))
          bytes
        end
      end

      # The C2PA `Sig_structure` preimage:
      # `["Signature1", protected, bstr(empty), claim_cbor]` encoded with
      # deterministic CBOR.
      #
      # @param claim [Hash, Array, Canon::Cbor::Value, String] claim
      #   object or already serialized claim bytes (used verbatim for a
      #   String)
      # @param protected_header [Hash, nil] protected header to serialize
      # @param protected_header_bytes [String, nil] exact protected header
      #   bytes carried in the COSE message
      # @return [String] deterministic CBOR bytes
      def sig_structure(claim, protected_header: nil,
                        protected_header_bytes: nil)
        claim_bytes = claim.is_a?(String) ? claim.b : claim_cbor(claim)
        Sign1.sig_structure(
          protected_header: protected_header,
          protected_header_bytes: protected_header_bytes,
          payload: claim_bytes,
          external_aad: Cose::EMPTY_BYTES,
          context: Cose::CONTEXT_SIGNATURE1,
        )
      end

      # Signs a C2PA claim document in detached `COSE_Sign1_Tagged` form.
      #
      # @param claim [Hash, Array, Canon::Cbor::Value, String] claim
      # @param protected_header [Hash] protected header (must contain
      #   `alg` label 1 with an allowed C2PA algorithm)
      # @param private_key [Object] signing key for the backend
      # @param unprotected_header [Hash] unprotected header
      # @param backend [Object] cryptographic backend
      # @return [String] `COSE_Sign1_Tagged` CBOR bytes
      def sign_claim(claim, protected_header:, private_key:,
                     unprotected_header: {}, backend: Backend)
        claim_bytes = claim_cbor(claim)
        header = normalize_header(protected_header, "protected header")
        unprotected = normalize_header(unprotected_header,
                                       "unprotected header")
        Cose.check_disjoint_headers!(header, unprotected)
        validate_protected_header!(header)
        Sign1.create(
          payload: claim_bytes,
          protected_header: header,
          unprotected_header: unprotected,
          private_key: private_key,
          detached: true,
          external_aad: Cose::EMPTY_BYTES,
          backend: backend,
          tagged: true,
        )
      end

      # Verifies a C2PA claim signature against a claim document.
      #
      # @param claim [Hash, Array, Canon::Cbor::Value, String] claim
      #   document or its serialized CBOR bytes (used verbatim)
      # @param signature [String, Sign1::Message] `COSE_Sign1_Tagged`
      #   bytes or decoded message
      # @param public_key [Object, nil] verification key
      # @param key_resolver [Proc, nil] callable receiving the
      #   {Sign1::Message} and returning a verification key
      # @param backend [Object] cryptographic backend
      # @return [VerificationResult]
      def verify_claim(claim, signature, public_key: nil, key_resolver: nil,
                       backend: Backend)
        claim_bytes = claim_bytes_for_verification(claim)
        claim_map, claim_reason = parse_claim(claim_bytes)
        if claim_reason
          return VerificationResult.new(
            valid: false, reason: claim_reason, claim_bytes: claim_bytes,
          )
        end

        decoded, decode_reason = decode_message(signature)
        if decode_reason
          return VerificationResult.new(
            valid: false, reason: decode_reason, claim_bytes: claim_bytes,
            claim: claim_map
          )
        end

        reason = message_reason(decoded)
        if reason
          return VerificationResult.new(
            valid: false, reason: reason, message: decoded,
            claim_bytes: claim_bytes, claim: claim_map
          )
        end

        structure = sig_structure(
          claim_bytes,
          protected_header_bytes: decoded.protected_bytes,
        )
        key = public_key
        key = key_resolver.call(decoded) if key.nil? && key_resolver
        if key.nil?
          return VerificationResult.new(
            valid: false, reason: :missing_key, message: decoded,
            claim_bytes: claim_bytes, claim: claim_map
          )
        end

        verified = backend.verify(decoded.alg, structure, decoded.signature,
                                  key)
        if verified
          VerificationResult.new(
            valid: true, message: decoded, claim_bytes: claim_bytes,
            claim: claim_map
          )
        else
          VerificationResult.new(
            valid: false, reason: :invalid_signature, message: decoded,
            claim_bytes: claim_bytes, claim: claim_map
          )
        end
      rescue Error => e
        VerificationResult.new(
          valid: false, reason: e.reason,
          claim_bytes: claim_bytes
        )
      end

      def validate_deterministic_claim!(bytes)
        parsed = ::Canon::Cbor.parse_strict(bytes)
        validate_claim_map!(parsed)
        bytes.b
      rescue ::Canon::CborError => e
        raise Error.new("C2PA claim must be deterministic CBOR: #{e.message}",
                        reason: :invalid_claim), cause: e
      end

      def validate_claim_map!(value)
        return if value.is_a?(::Canon::Cbor::MapValue)

        raise Error.new("C2PA claim document must be a CBOR map",
                        reason: :invalid_claim)
      end

      def normalize_header(header, label)
        Cose.decode_header_map(Cose.header_map(header, label: label),
                               label: label)
      end

      def validate_protected_header!(header)
        if header.key?("alg")
          raise Error.new(
            'C2PA alg header must use integer label 1, not the string "alg"',
            reason: :invalid_header_label,
          )
        end

        alg = header[Cose::HEADER_ALG]
        if alg.nil?
          raise Error.new("C2PA protected header must include alg (label 1)",
                          reason: :missing_algorithm)
        end
        unless alg.is_a?(Integer)
          raise Error.new("C2PA alg header must be an integer",
                          reason: :invalid_algorithm)
        end
        unless ALLOWED_ALGORITHMS.include?(alg)
          raise Error.new(
            "C2PA algorithm #{Cose::ALGORITHMS.dig(alg, :name) || alg} is not " \
            "allowed",
            reason: :unsupported_algorithm,
          )
        end

        nil
      end

      def message_reason(message)
        return :untagged unless message.tagged?
        return :attached_payload unless message.detached?

        validate_protected_header!(message.protected_header)
        nil
      rescue Error => e
        e.reason
      end

      def claim_bytes_for_verification(claim)
        claim.is_a?(String) ? claim.b : claim_cbor(claim)
      end

      def parse_claim(bytes)
        parsed = ::Canon::Cbor.parse(bytes)
        unless parsed.is_a?(::Canon::Cbor::MapValue)
          return [nil, :invalid_claim]
        end

        [Cose.from_cbor_value(parsed), nil]
      rescue ::Canon::CborError
        [nil, :malformed_cbor]
      end

      def decode_message(signature)
        return [signature, nil] if signature.is_a?(Sign1::Message)

        [Sign1.decode(signature), nil]
      rescue Error => e
        [nil, e.reason]
      end

      private_class_method :validate_deterministic_claim!,
                           :validate_claim_map!, :normalize_header,
                           :validate_protected_header!, :message_reason,
                           :claim_bytes_for_verification, :parse_claim,
                           :decode_message
    end
  end
end
