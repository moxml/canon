# frozen_string_literal: true

module Canon
  module Cose
    # Key import helpers for COSE signing and verification.
    #
    # {from_jwk} builds OpenSSL keys from the JWK members used by COSE
    # Working Group examples and RFC 7517 / RFC 8037 keys: OKP Ed25519
    # (`x`, optional `d`) and EC P-256 / P-384 / P-521 (`x`, `y`, optional
    # `d`). Members may be base64url (`x`, `y`, `d`) or hexadecimal
    # (`x_hex`, `y_hex`, `d_hex`).
    module Key
      # Supported EC curves: JWK `crv` name, named-curve OID and the
      # fixed coordinate size in bytes.
      EC_CURVES = {
        "P-256" => {
          oid: "1.2.840.10045.3.1.7",
          size: 32,
        }.freeze,
        "P-384" => {
          oid: "1.3.132.0.34",
          size: 48,
        }.freeze,
        "P-521" => {
          oid: "1.3.132.0.35",
          size: 66,
        }.freeze,
      }.freeze

      ID_EC_PUBLIC_KEY = "1.2.840.10045.2.1"

      # Ed25519 SPKI and PKCS#8 prefixes (RFC 8410).
      ED25519_SPKI_PREFIX = "302a300506032b6570032100"
      ED25519_PKCS8_PREFIX = "302e020100300506032b657004220420"

      module_function

      # Imports a JWK as an OpenSSL key object.
      #
      # @param jwk [Hash] JWK members (String or Symbol keys)
      # @return [OpenSSL::PKey::PKey]
      # @raise [Canon::Cose::Error] for malformed or unsupported keys
      def from_jwk(jwk)
        hash = stringify_keys(jwk)
        case hash["kty"]
        when "OKP" then okp_key(hash)
        when "EC" then ec_key(hash)
        else
          raise Error.new("unsupported JWK kty: #{hash['kty'].inspect}",
                          reason: :unsupported_key)
        end
      end

      # The public OpenSSL key corresponding to +key+.
      #
      # @param key [OpenSSL::PKey::PKey] a private or public key
      # @return [OpenSSL::PKey::PKey] the public key
      def public_key(key)
        unless key.is_a?(OpenSSL::PKey::PKey)
          raise Error.new("key must be an OpenSSL::PKey::PKey; got #{key.class}",
                          reason: :invalid_key)
        end

        OpenSSL::PKey.read(key.public_to_der)
      rescue OpenSSL::PKey::PKeyError, OpenSSL::ASN1::ASN1Error => e
        raise Error.new("cannot derive public key: #{e.message}",
                        reason: :invalid_key), cause: e
      end

      def okp_key(jwk)
        unless jwk["crv"] == "Ed25519"
          raise Error.new("unsupported OKP curve: #{jwk['crv'].inspect}",
                          reason: :unsupported_key)
        end

        if private_member?(jwk, "d")
          seed = decode_member(jwk, "d")
          check_size!(seed, 32, "Ed25519 private key")
          der = [ED25519_PKCS8_PREFIX].pack("H*") + seed
        else
          public_bytes = decode_member(jwk, "x")
          check_size!(public_bytes, 32, "Ed25519 public key")
          der = [ED25519_SPKI_PREFIX].pack("H*") + public_bytes
        end
        OpenSSL::PKey.read(der)
      rescue OpenSSL::PKey::PKeyError => e
        raise Error.new("invalid Ed25519 JWK: #{e.message}",
                        reason: :invalid_key), cause: e
      end

      def ec_key(jwk)
        curve = EC_CURVES[jwk["crv"]]
        unless curve
          raise Error.new("unsupported EC curve: #{jwk['crv'].inspect}",
                          reason: :unsupported_key)
        end

        x = decode_ec_coordinate(jwk, "x", curve[:size])
        y = decode_ec_coordinate(jwk, "y", curve[:size])
        point = "\x04".b + x + y
        alg = ec_algorithm_identifier(curve[:oid])
        if private_member?(jwk, "d")
          d = decode_ec_coordinate(jwk, "d", curve[:size])
          der = ec_private_der(alg, curve[:oid], d, point)
        else
          der = OpenSSL::ASN1::Sequence.new([
                                              alg,
                                              OpenSSL::ASN1::BitString.new(point),
                                            ]).to_der
        end
        OpenSSL::PKey.read(der)
      rescue OpenSSL::PKey::PKeyError, OpenSSL::ASN1::ASN1Error => e
        raise Error.new("invalid EC JWK: #{e.message}",
                        reason: :invalid_key), cause: e
      end

      def ec_algorithm_identifier(curve_oid)
        OpenSSL::ASN1::Sequence.new([
                                      OpenSSL::ASN1::ObjectId.new(ID_EC_PUBLIC_KEY),
                                      OpenSSL::ASN1::ObjectId.new(curve_oid),
                                    ])
      end

      def ec_private_der(alg, curve_oid, d_bytes, point)
        sec1 = OpenSSL::ASN1::Sequence.new([
                                             OpenSSL::ASN1::Integer.new(1),
                                             OpenSSL::ASN1::OctetString.new(d_bytes),
                                             OpenSSL::ASN1::ASN1Data.new(
                                               [OpenSSL::ASN1::ObjectId.new(curve_oid)],
                                               0, :CONTEXT_SPECIFIC
                                             ),
                                             OpenSSL::ASN1::ASN1Data.new(
                                               [OpenSSL::ASN1::BitString.new(point)],
                                               1, :CONTEXT_SPECIFIC
                                             ),
                                           ]).to_der
        OpenSSL::ASN1::Sequence.new([
                                      OpenSSL::ASN1::Integer.new(0),
                                      alg,
                                      OpenSSL::ASN1::OctetString.new(sec1),
                                    ]).to_der
      end

      def decode_ec_coordinate(jwk, name, size)
        bytes = decode_member(jwk, name)
        unless bytes.bytesize <= size
          raise Error.new("EC JWK member #{name.inspect} is #{bytes.bytesize} " \
                          "bytes, expected at most #{size}",
                          reason: :invalid_key)
        end

        ("\x00".b * (size - bytes.bytesize)) + bytes
      end

      def private_member?(jwk, name)
        jwk.key?(name) || jwk.key?("#{name}_hex")
      end

      def decode_member(jwk, name)
        hex = jwk["#{name}_hex"]
        return decode_hex(hex, name) if hex

        text = jwk[name]
        unless text.is_a?(String) && !text.empty?
          raise Error.new("JWK member #{name.inspect} is required",
                          reason: :invalid_key)
        end

        ::Canon::DataIntegrity::Multibase.base64url_decode(text)
      rescue ::Canon::DataIntegrity::Error => e
        raise Error.new("invalid JWK member #{name.inspect}: #{e.message}",
                        reason: :invalid_key), cause: e
      end

      def decode_hex(hex, name)
        unless hex.is_a?(String) && /\A[0-9a-fA-F]*\z/.match?(hex) &&
            hex.length.even?
          raise Error.new("JWK member #{name.inspect} must be hexadecimal",
                          reason: :invalid_key)
        end

        [hex].pack("H*")
      end

      def check_size!(bytes, size, label)
        return if bytes.bytesize == size

        raise Error.new("#{label} must be #{size} bytes, got #{bytes.bytesize}",
                        reason: :invalid_key)
      end

      def stringify_keys(value)
        unless value.is_a?(Hash)
          raise Error.new("JWK must be a Hash; got #{value.class}",
                          reason: :invalid_input)
        end

        value.each_with_object({}) do |(key, child), out|
          name = key.is_a?(Symbol) ? key.to_s : key
          unless name.is_a?(String)
            raise Error.new("JWK keys must be Strings or Symbols",
                            reason: :invalid_key)
          end

          out[name] = child
        end
      end

      private_class_method :okp_key, :ec_key, :ec_algorithm_identifier,
                           :ec_private_der, :decode_ec_coordinate,
                           :private_member?, :decode_member, :decode_hex,
                           :check_size!, :stringify_keys
    end
  end
end
