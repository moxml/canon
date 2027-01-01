# frozen_string_literal: true

require "openssl"

module Canon
  module DataIntegrity
    # Default cryptography backend for Data Integrity proofs: OpenSSL
    # 3.5+ through the Ruby openssl gem, covering Ed25519 (RFC 8032),
    # ML-DSA (FIPS 204) and SLH-DSA (FIPS 205). The module is also the
    # contract for a pluggable backend: any object providing `sign`
    # and `verify` with these signatures can be passed as `crypto:`.
    module Crypto
      # Per-algorithm key sizes, SPKI prefixes (DER SubjectPublicKeyInfo
      # header verified against OpenSSL 3.5.5) and PKCS#8 construction
      # metadata. Key sizes are raw key bytes.
      ALGORITHMS = {
        ed25519: {
          openssl_name: "ED25519",
          public_prefix: "302a300506032b6570032100",
          public_size: 32,
          private_size: 32,
          signature_size: 64,
          oid: "1.3.101.112",
          private_wrap: :nested,
        }.freeze,
        mldsa44: {
          openssl_name: "ML-DSA-44",
          public_prefix: "30820532300b06096086480165030403110382052100",
          public_size: 1312,
          private_size: 32,
          signature_size: 2420,
          oid: "2.16.840.1.101.3.4.3.17",
          private_wrap: :raw,
        }.freeze,
        mldsa65: {
          openssl_name: "ML-DSA-65",
          public_prefix: "308207b2300b0609608648016503040312038207a100",
          public_size: 1952,
          private_size: 32,
          signature_size: 3309,
          oid: "2.16.840.1.101.3.4.3.18",
          private_wrap: :raw,
        }.freeze,
        mldsa87: {
          openssl_name: "ML-DSA-87",
          public_prefix: "30820a32300b060960864801650304031303820a2100",
          public_size: 2592,
          private_size: 32,
          signature_size: 4627,
          oid: "2.16.840.1.101.3.4.3.19",
          private_wrap: :raw,
        }.freeze,
        slhdsa128: {
          openssl_name: "SLH-DSA-SHA2-128s",
          public_prefix: "3030300b0609608648016503040314032100",
          public_size: 32,
          private_size: 64,
          signature_size: 7856,
          oid: "2.16.840.1.101.3.4.3.20",
          private_wrap: :raw,
        }.freeze,
        slhdsa192: {
          openssl_name: "SLH-DSA-SHA2-192s",
          public_prefix: "3040300b0609608648016503040316033100",
          public_size: 48,
          private_size: 96,
          signature_size: 16_224,
          oid: "2.16.840.1.101.3.4.3.22",
          private_wrap: :raw,
        }.freeze,
        slhdsa256: {
          openssl_name: "SLH-DSA-SHA2-256s",
          public_prefix: "3050300b0609608648016503040318034100",
          public_size: 64,
          private_size: 128,
          signature_size: 29_792,
          oid: "2.16.840.1.101.3.4.3.24",
          private_wrap: :raw,
        }.freeze,
      }.freeze

      # Multicodec public-key prefixes (hex) and the algorithm each
      # prefix identifies, with the raw public key size.
      PUBLIC_PREFIXES = {
        "ed01" => { algorithm: :ed25519, raw_size: 32 }.freeze,
        "9024" => { algorithm: :mldsa44, raw_size: 1312 }.freeze,
        "9124" => { algorithm: :mldsa65, raw_size: 1952 }.freeze,
        "9224" => { algorithm: :mldsa87, raw_size: 2592 }.freeze,
        "a024" => { algorithm: :slhdsa128, raw_size: 32 }.freeze,
        "a424" => { algorithm: :slhdsa192, raw_size: 48 }.freeze,
        "a824" => { algorithm: :slhdsa256, raw_size: 64 }.freeze,
      }.freeze

      module_function

      # Signs +data+ with +private_key+ under +algorithm+.
      #
      # @param algorithm [Symbol] key of {ALGORITHMS}
      # @param data [String] bytes to sign
      # @param private_key [OpenSSL::PKey::PKey, String] key object,
      #   multibase private key, or raw private key bytes
      # @return [String] signature bytes
      def sign(algorithm, data, private_key)
        key = load_private_key(algorithm, private_key)
        key.sign(nil, data)
      rescue OpenSSL::PKey::PKeyError => e
        raise Error.new("signing failed: #{e.message}",
                        reason: :crypto_error), cause: e
      end

      # Verifies +signature+ over +data+ under +algorithm+.
      #
      # @param algorithm [Symbol] key of {ALGORITHMS}
      # @param data [String] signed bytes
      # @param signature [String] signature bytes
      # @param public_key [OpenSSL::PKey::PKey, String] key object,
      #   multibase public key, or raw public key bytes
      # @return [Boolean] true when the signature verifies
      def verify(algorithm, data, signature, public_key)
        info = ALGORITHMS.fetch(algorithm)
        return false unless signature.is_a?(String)
        return false unless signature.bytesize == info[:signature_size]

        key = load_public_key(algorithm, public_key)
        key.verify(nil, signature, data)
      rescue OpenSSL::PKey::PKeyError
        false
      end

      # Loads an OpenSSL public key from a key object, multibase
      # Multikey string, or raw bytes.
      def load_public_key(algorithm, public_key)
        return public_key if public_key.is_a?(OpenSSL::PKey::PKey)

        bytes = normalize_public_bytes(algorithm, public_key)
        info = ALGORITHMS.fetch(algorithm)
        der = [info[:public_prefix]].pack("H*") + bytes
        OpenSSL::PKey.read(der)
      rescue OpenSSL::PKey::PKeyError => e
        raise Error.new("invalid public key for #{algorithm}: #{e.message}",
                        reason: :invalid_key), cause: e
      end

      # Loads an OpenSSL private key from a key object, multibase
      # private key, or raw seed/private key bytes.
      def load_private_key(algorithm, private_key)
        return private_key if private_key.is_a?(OpenSSL::PKey::PKey)

        bytes = normalize_private_bytes(algorithm, private_key)
        der = build_private_der(algorithm, bytes)
        OpenSSL::PKey.read(der)
      rescue OpenSSL::PKey::PKeyError => e
        raise Error.new("invalid private key for #{algorithm}: #{e.message}",
                        reason: :invalid_key), cause: e
      end

      # Splits a Multikey byte string into `[algorithm, raw_key_bytes]`;
      # nil when the prefix is unknown or the length does not match.
      def multikey_public_bytes(decoded)
        return nil unless decoded.is_a?(String) && decoded.bytesize > 2

        prefix = decoded.byteslice(0, 2).unpack1("H*")
        entry = PUBLIC_PREFIXES[prefix]
        return nil unless entry
        return nil unless decoded.bytesize - 2 == entry[:raw_size]

        [entry[:algorithm], decoded.byteslice(2, entry[:raw_size])]
      end

      def normalize_public_bytes(algorithm, key)
        info = info_for(algorithm)
        unless key.is_a?(String)
          raise Error.new(
            "public key must be an OpenSSL::PKey or a String; got #{key.class}",
            reason: :invalid_key,
          )
        end

        if Multibase.prefix?(key)
          decoded = decode_multibase_soft(key)
          if decoded
            split = multikey_public_bytes(decoded)
            if split
              unless split[0] == algorithm
                raise Error.new(
                  "multikey algorithm #{split[0]} does not match #{algorithm}",
                  reason: :invalid_key,
                )
              end

              return split[1]
            end
            return decoded if decoded.bytesize == info[:public_size]
          end
        end

        return key.b if key.bytesize == info[:public_size]

        raise Error.new(
          "invalid public key size for #{algorithm}: #{key.bytesize} bytes",
          reason: :invalid_key,
        )
      end

      def normalize_private_bytes(algorithm, key)
        info = info_for(algorithm)
        unless key.is_a?(String)
          raise Error.new(
            "private key must be an OpenSSL::PKey or a String; got #{key.class}",
            reason: :invalid_key,
          )
        end

        if Multibase.prefix?(key)
          decoded = decode_multibase_soft(key)
          if decoded
            return decoded if decoded.bytesize == info[:private_size]
            if decoded.bytesize == info[:private_size] + 2
              return decoded.byteslice(2, info[:private_size])
            end
          end
        end

        return key.b if key.bytesize == info[:private_size]

        raise Error.new(
          "invalid private key size for #{algorithm}: #{key.bytesize} bytes",
          reason: :invalid_key,
        )
      end

      def decode_multibase_soft(text)
        Multibase.decode(text)
      rescue Error
        nil
      end

      def build_private_der(algorithm, bytes)
        info = info_for(algorithm)
        octet =
          if info[:private_wrap] == :nested
            OpenSSL::ASN1::OctetString.new(
              OpenSSL::ASN1::OctetString.new(bytes).to_der,
            )
          else
            OpenSSL::ASN1::OctetString.new(bytes)
          end
        OpenSSL::ASN1::Sequence.new([
                                      OpenSSL::ASN1::Integer.new(0),
                                      OpenSSL::ASN1::Sequence.new([
                                                                    OpenSSL::ASN1::ObjectId.new(info[:oid]),
                                                                  ]),
                                      octet,
                                    ]).to_der
      end

      def info_for(algorithm)
        ALGORITHMS.fetch(algorithm)
      rescue KeyError
        raise Error.new("unsupported signature algorithm: #{algorithm.inspect}",
                        reason: :unsupported_algorithm)
      end

      private_class_method :normalize_public_bytes, :normalize_private_bytes,
                           :decode_multibase_soft, :build_private_der, :info_for
    end
  end
end
