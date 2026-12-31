# frozen_string_literal: true

module Canon
  module Xmldsig
    # JOSE signing helpers built on JCS: the RFC 7515 JWS signing input
    # over a JCS-canonicalized header and the RFC 7638 JWK thumbprint.
    module Jws
      # Required JWK members per kty, in RFC 7638 §3.2 lexicographic
      # order (RFC 7518 for RSA/EC/oct, RFC 8037 §2 for OKP).
      JWK_REQUIRED_MEMBERS = {
        "RSA" => %w[e kty n].freeze,
        "EC" => %w[crv kty x y].freeze,
        "OKP" => %w[crv kty x].freeze,
        "oct" => %w[k kty].freeze,
      }.freeze

      module_function

      # RFC 7515 §2 BASE64URL(OCTETS): base64url without padding.
      def base64url(bytes)
        unless bytes.is_a?(String)
          raise Canon::Error, "base64url input must be a String"
        end

        [bytes].pack("m0").tr("+/", "-_").delete("=")
      end

      # Decode a base64url value (padding optional, RFC 4648 §5
      # alphabet). Malformed input raises Canon::Error.
      def base64url_decode(value)
        unless value.is_a?(String)
          raise Canon::Error, "base64url value must be a String"
        end

        unless /\A[A-Za-z0-9_-]*={0,2}\z/.match?(value)
          raise Canon::Error, "Invalid base64url value: #{value.inspect}"
        end

        translated = value.tr("-_", "+/")
        case translated.length % 4
        when 0 then translated.unpack1("m0")
        when 1 then raise Canon::Error, "Invalid base64url value: #{value.inspect}"
        else
          "#{translated}#{'=' * (4 - (translated.length % 4))}".unpack1("m0")
        end
      rescue ArgumentError
        raise Canon::Error, "Invalid base64url value: #{value.inspect}"
      end

      # RFC 7515 §5.1 JWS Signing Input:
      # BASE64URL(UTF8(JCS(header))) || '.' || BASE64URL(payload).
      # A Hash/Array payload is JCS-canonicalized (as RFC 8785 canonical
      # JSON); a String payload is the raw payload octets.
      def jcs_signing_input(header, payload)
        header_json = canonical_header(header)
        payload_octets = payload_octets(payload)
        "#{base64url(header_json)}.#{base64url(payload_octets)}"
      end

      # RFC 7638 JWK thumbprint: the unpadded base64url digest, under
      # +digest+ (SHA-256 by default), of the JCS-canonical JSON object
      # holding only the required members for the key's kty.
      def jwk_thumbprint(jwk_hash, digest: DEFAULT_DIGEST_ALGORITHM)
        members = thumbprint_members(jwk_hash)
        json = Canon::Json::JCS.canonicalize(members)
        base64url(Hashing.raw(json, digest))
      end

      def canonical_header(header)
        unless header.is_a?(Hash)
          raise Canon::Error, "JWS header must be a Hash"
        end

        Canon::Json::JCS.canonicalize(stringify_keys(header))
      end

      def payload_octets(payload)
        case payload
        when String then payload
        when Hash, Array
          Canon::Json::JCS.canonicalize(stringify_keys(payload))
        else
          raise Canon::Error,
                "JWS payload must be a Hash, Array, or String of bytes"
        end
      end

      # RFC 7638 §3 step 1: the JSON object holding only the required
      # members of a JWK representation for its kty.
      def thumbprint_members(jwk_hash)
        jwk = normalize_jwk(jwk_hash)
        kty = jwk["kty"]
        raise Canon::Error, "JWK member \"kty\" is required" if kty.nil?
        unless kty.is_a?(String)
          raise Canon::Error, "JWK member \"kty\" must be a String"
        end

        required = JWK_REQUIRED_MEMBERS[kty]
        unless required
          raise Canon::Error, "Unsupported JWK kty: #{kty.inspect}"
        end

        required.each_with_object({}) do |name, members|
          value = jwk[name]
          if value.nil? || (value.is_a?(String) && value.empty?)
            raise Canon::Error,
                  "JWK #{kty} member #{name.inspect} is required"
          end
          unless value.is_a?(String)
            raise Canon::Error,
                  "JWK member #{name.inspect} must be a String"
          end

          members[name] = value
        end
      end

      def normalize_jwk(jwk_hash)
        unless jwk_hash.is_a?(Hash)
          raise Canon::Error, "JWK must be a Hash"
        end

        jwk_hash.each_with_object({}) do |(key, value), normalized|
          name = member_name(key, "JWK member names")
          if normalized.key?(name)
            raise Canon::Error, "Duplicate JWK member: #{name.inspect}"
          end

          normalized[name] = value
        end
      end

      # Convert Symbol keys to Strings recursively; JSON object keys
      # must be Strings (JCS input). Non-String/Symbol keys and
      # duplicate normalized keys raise Canon::Error.
      def stringify_keys(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, child), converted|
            name = member_name(key, "JSON object keys")
            if converted.key?(name)
              raise Canon::Error,
                    "Duplicate JSON object key: #{name.inspect}"
            end

            converted[name] = stringify_keys(child)
          end
        when Array
          value.map { |child| stringify_keys(child) }
        else
          value
        end
      end

      def member_name(key, label)
        case key
        when String then key
        when Symbol then key.to_s
        else
          raise Canon::Error,
                "#{label} must be Strings or Symbols: #{key.inspect}"
        end
      end
    end
  end
end
