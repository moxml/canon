# frozen_string_literal: true

require "openssl"

module Canon
  module AgentPayload
    # A2A `signed-receipts/v1` (draft 0.3) receipt helpers
    # (moxml/canon#524).
    #
    # A receipt is a JSON object carrying `content_id` (lowercase hex
    # SHA-256 of the RFC 8785 JCS canonical bytes of the receipt with
    # `content_id` and `signature` removed) and a `signature` member
    # (`alg`, `kid`, `signer_public_key`, `sig`). The signature covers
    # the JCS canonical bytes of the receipt with `signature` removed,
    # so `content_id` is signed as well.
    #
    # Verification returns exactly one of three results, in this order:
    # well-formed → integrity (`content_id` and signature) → key trust
    # (DID `did:web` document or trusted public key list). A failed DID
    # resolution after integrity holds is `UNVERIFIABLE_KEY`, never
    # `VALID`.
    module SignedReceipt
      VALID = :valid
      INVALID = :invalid
      UNVERIFIABLE_KEY = :unverifiable_key

      SCHEMA = "a2a.signed-receipt/0.1"

      # Outcome of {verify}.
      class Result
        CODES = {
          valid: "VALID",
          invalid: "INVALID",
          unverifiable_key: "UNVERIFIABLE_KEY",
        }.freeze

        attr_reader :result, :reason

        def initialize(result, reason = nil)
          @result = result
          @reason = reason
        end

        def valid?
          @result == VALID
        end

        def invalid?
          @result == INVALID
        end

        def unverifiable_key?
          @result == UNVERIFIABLE_KEY
        end

        def code
          CODES.fetch(@result)
        end

        def ==(other)
          other.is_a?(Result) && other.result == @result &&
            other.reason == @reason
        end
        alias eql? ==

        def hash
          [self.class, @result, @reason].hash
        end
      end

      ED25519_ALG = "Ed25519"
      MLDSA65_ALG = "ML-DSA-65"

      module_function

      # Lowercase hex SHA-256 of the canonical receipt bytes with
      # `content_id` and `signature` removed.
      def content_id(receipt)
        body = normalize_receipt(receipt)
          .except("content_id", "signature")
        sha256_hex(::Canon::AgentPayload.jcs_preimage(body))
      end

      # The JCS canonical bytes covered by `signature.sig`: the receipt
      # with `signature` removed (so `content_id` is covered).
      def signature_preimage(receipt)
        body = normalize_receipt(receipt).except("signature")
        ::Canon::AgentPayload.jcs_preimage(body)
      end

      # Signs a receipt, returning a new receipt Hash carrying
      # `content_id` and `signature`.
      #
      # @param receipt [Hash, String] receipt body (without or with a
      #   previous signature)
      # @param private_key [OpenSSL::PKey::PKey, String] signing key
      # @param kid [String] the DID URL key identifier
      # @param signer_public_key [String, nil] explicit key encoding;
      #   derived from the private key when omitted
      # @param alg [String] "Ed25519" (default) or "ML-DSA-65"
      # @return [Hash] the sealed receipt
      def sign(receipt, private_key:, kid:, signer_public_key: nil,
               alg: ED25519_ALG)
        body = normalize_receipt(receipt)
          .except("content_id", "signature")
        cid = sha256_hex(::Canon::AgentPayload.jcs_preimage(body))
        unsigned = body.merge("content_id" => cid)
        preimage = ::Canon::AgentPayload.jcs_preimage(unsigned)
        crypto_alg, encoding = algorithm_info(alg)
        public_bytes = if signer_public_key
                         decode_public_key(signer_public_key, encoding, crypto_alg)
                       else
                         derived_public_bytes(crypto_alg, private_key)
                       end
        signature = ::Canon::DataIntegrity::Crypto.sign(
          crypto_alg, preimage, private_key
        )
        unsigned.merge(
          "signature" => {
            "alg" => alg,
            "kid" => kid,
            "signer_public_key" => encode_key(public_bytes, encoding),
            "sig" => encode_key(signature, encoding),
          },
        )
      end

      # Verifies a receipt.
      #
      # @param receipt [Hash, String] the receipt object or JSON text
      # @param did_documents [Hash{String => Hash, String}] offline DID
      #   document map for `did:web` resolution
      # @param resolver [Proc, nil] explicit DID resolver taking the DID
      #   string; returns a DID document Hash/JSON text or nil
      # @param trusted_public_keys [Array<String>, nil] trust list for
      #   the ML-DSA-65 interop profile (base64 public keys); an empty
      #   or nil list is unresolvable
      # @return [Result]
      def verify(receipt, did_documents: {}, resolver: nil,
                 trusted_public_keys: nil)
        parsed = parse_receipt(receipt)
        return invalid(:malformed) if parsed.nil?

        structure = well_formed(parsed)
        return invalid(:malformed) if structure.nil?

        alg, signer_key_bytes, sig_bytes, signature = structure

        expected_cid = content_id(parsed)
        unless parsed["content_id"] == expected_cid
          return invalid(:content_id_mismatch)
        end

        preimage = ::Canon::AgentPayload.jcs_preimage(
          parsed.except("signature"),
        )
        crypto_alg, = algorithm_info(alg)
        unless ::Canon::DataIntegrity::Crypto.verify(
          crypto_alg, preimage, sig_bytes, signer_key_bytes
        )
          return invalid(:bad_signature)
        end

        if alg == MLDSA65_ALG
          return verify_mldsa65_trust(
            signature, signer_key_bytes, trusted_public_keys
          )
        end

        verify_ed25519_key(parsed, signature, signer_key_bytes,
                           did_documents, resolver)
      rescue Error
        invalid(:malformed)
      end

      # Parses a receipt Hash or strict JSON text; returns Hash or nil.
      def parse_receipt(receipt)
        hash =
          case receipt
          when Hash then receipt
          when String
            ::Canon::JsonParsing.parse(receipt, strict_duplicate_keys: true)
          end
        hash.is_a?(Hash) ? hash : nil
      rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError
        nil
      end

      def normalize_receipt(receipt)
        parsed = parse_receipt(receipt)
        unless parsed
          raise Error.new("receipt must be a JSON object Hash or JSON text",
                          reason: :invalid_input)
        end

        parsed
      end

      def well_formed(receipt)
        return nil unless receipt["schema"] == SCHEMA
        return nil unless receipt["content_id"].is_a?(String)
        return nil unless receipt["content_id"].match?(/\A[0-9a-f]{64}\z/)

        signature = receipt["signature"]
        return nil unless signature.is_a?(Hash)

        alg = signature["alg"]
        kid = signature["kid"]
        public_key = signature["signer_public_key"]
        sig = signature["sig"]
        return nil unless kid.is_a?(String) && !kid.empty?
        return nil unless public_key.is_a?(String) && sig.is_a?(String)

        case alg
        when ED25519_ALG
          return nil unless /\A[0-9a-f]{64}\z/.match?(public_key)
          return nil unless /\A[0-9a-f]{128}\z/.match?(sig)

          [alg, [public_key].pack("H*"), [sig].pack("H*"), signature]
        when MLDSA65_ALG
          pub_bytes = decode_base64(public_key)
          sig_bytes = decode_base64(sig)
          return nil unless pub_bytes && pub_bytes.bytesize == 1952
          return nil unless sig_bytes && sig_bytes.bytesize == 3309

          [alg, pub_bytes, sig_bytes, signature]
        end
      end

      def verify_mldsa65_trust(_signature, signer_key_bytes, trusted_keys)
        if trusted_keys.nil? || trusted_keys.empty?
          return Result.new(UNVERIFIABLE_KEY, :did_unresolvable)
        end

        trusted = trusted_keys.any? do |encoded|
          bytes = decode_base64(encoded)
          bytes && bytes == signer_key_bytes
        end
        return Result.new(VALID, :key_resolved) if trusted

        Result.new(INVALID, :key_not_in_did_document)
      end

      def verify_ed25519_key(_receipt, signature, signer_key_bytes,
                             did_documents, resolver)
        kid = signature["kid"]
        did, fragment = kid.split("#", 2)
        return invalid(:malformed) if fragment.nil? || fragment.empty?

        document = resolve_did(did, did_documents, resolver)
        return Result.new(UNVERIFIABLE_KEY, :did_unresolvable) if document.nil?

        method = find_verification_method(document, kid)
        return invalid(:key_not_in_did_document) if method.nil?
        return invalid(:key_revoked) if method["revoked"] == true

        key_bytes = verification_method_bytes(method)
        if key_bytes && key_bytes == signer_key_bytes
          Result.new(VALID, :key_resolved)
        else
          invalid(:key_not_in_did_document)
        end
      end

      def resolve_did(did, did_documents, resolver)
        if resolver
          begin
            document = resolver.call(did)
          rescue StandardError
            return nil
          end
          return document if document.is_a?(Hash)

          if document.is_a?(String)
            begin
              parsed = ::Canon::JsonParsing.parse(
                document, strict_duplicate_keys: true
              )
            rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError
              return nil
            end
            return parsed if parsed.is_a?(Hash)
          end
          return nil
        end

        return nil unless did.is_a?(String) && did.start_with?("did:web:")

        document = did_documents.is_a?(Hash) ? did_documents[did] : nil
        if document.is_a?(String)
          begin
            document = ::Canon::JsonParsing.parse(
              document, strict_duplicate_keys: true
            )
          rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError
            return nil
          end
        end
        document.is_a?(Hash) ? document : nil
      end

      def find_verification_method(document, kid)
        methods = document["verificationMethod"]
        return nil unless methods.is_a?(Array)

        methods.find do |entry|
          entry.is_a?(Hash) && entry["id"] == kid
        end
      end

      def verification_method_bytes(method)
        if method["publicKeyHex"].is_a?(String) &&
            /\A[0-9a-fA-F]+\z/.match?(method["publicKeyHex"]) &&
            method["publicKeyHex"].length.even?
          return [method["publicKeyHex"]].pack("H*")
        end

        if method["publicKeyMultibase"].is_a?(String)
          begin
            return ::Canon::DataIntegrity::Multibase.decode(
              method["publicKeyMultibase"],
            )
          rescue ::Canon::DataIntegrity::Error
            return nil
          end
        end

        jwk = method["publicKeyJwk"]
        if jwk.is_a?(Hash) && jwk["kty"] == "OKP" &&
            jwk["crv"] == "Ed25519" && jwk["x"].is_a?(String)
          return decode_base64url(jwk["x"])
        end

        nil
      end

      def algorithm_info(alg)
        case alg
        when ED25519_ALG then %i[ed25519 hex]
        when MLDSA65_ALG then %i[mldsa65 base64]
        else
          raise Error.new("unsupported receipt signature alg: #{alg.inspect}",
                          reason: :invalid_input)
        end
      end

      def derived_public_bytes(crypto_alg, private_key)
        key = ::Canon::DataIntegrity::Crypto.load_private_key(
          crypto_alg, private_key
        )
        der = key.public_to_der
        info = ::Canon::DataIntegrity::Crypto::ALGORITHMS.fetch(crypto_alg)
        prefix_size = info[:public_prefix].length / 2
        der.byteslice(prefix_size, info[:public_size])
      end

      def decode_public_key(encoded, encoding, crypto_alg)
        bytes = encode_decode(encoded, encoding)
        unless bytes
          raise Error.new("invalid signer_public_key",
                          reason: :invalid_input)
        end

        info = ::Canon::DataIntegrity::Crypto::ALGORITHMS.fetch(crypto_alg)
        unless bytes.bytesize == info[:public_size]
          raise Error.new("signer_public_key has wrong length",
                          reason: :invalid_input)
        end

        bytes
      end

      def encode_key(bytes, encoding)
        case encoding
        when :hex then bytes.unpack1("H*")
        when :base64 then [bytes].pack("m0")
        end
      end

      def encode_decode(encoded, encoding)
        case encoding
        when :hex
          return nil unless /\A[0-9a-fA-F]+\z/.match?(encoded) &&
            encoded.length.even?

          [encoded].pack("H*")
        when :base64
          decode_base64(encoded)
        end
      end

      def decode_base64(text)
        return nil unless text.is_a?(String)
        return nil unless /\A[A-Za-z0-9+\/]+={0,2}\z/.match?(text)

        decoded = text.unpack1("m0")
        return nil unless decoded

        padded = [decoded].pack("m0")
        return nil unless padded.delete("=") == text.delete("=")

        decoded
      rescue ArgumentError
        nil
      end

      def decode_base64url(text)
        return nil unless text.is_a?(String) && !text.empty?
        return nil unless /\A[A-Za-z0-9_-]+\z/.match?(text)
        return nil if (text.length % 4) == 1

        ::Canon::DataIntegrity::Multibase.base64url_decode(text)
      rescue ::Canon::DataIntegrity::Error
        nil
      end

      def sha256_hex(bytes)
        OpenSSL::Digest.new("SHA256").hexdigest(bytes)
      end

      def invalid(reason)
        Result.new(INVALID, reason)
      end

      private_class_method :parse_receipt, :normalize_receipt, :well_formed,
                           :verify_mldsa65_trust, :verify_ed25519_key,
                           :resolve_did, :find_verification_method,
                           :verification_method_bytes, :algorithm_info,
                           :derived_public_bytes, :decode_public_key,
                           :encode_key, :encode_decode, :decode_base64,
                           :decode_base64url, :sha256_hex, :invalid
    end
  end
end
