# frozen_string_literal: true

require "openssl"

module Canon
  module AgentPayload
    # JWS (RFC 7515) helpers over JCS-canonicalized protected headers and
    # payloads (moxml/canon#524).
    #
    # Extends {Canon::AgentPayload.jws_signing_input} with:
    #
    # * {compact_signing_input} / {detached_signing_input} — the RFC 7515
    #   §5.1 signing input for a Hash or pre-encoded protected header and
    #   a raw or JCS-canonicalized payload. Detached JWS (RFC 7515
    #   Appendix F, the A2A `AgentCardSignature` shape) signs the same
    #   input and transmits only the protected header and signature.
    # * {sign} / {verify} — JWS signature creation and verification for
    #   EdDSA (Ed25519), ES256/384/512, RS256/384/512 and PS256/384/512,
    #   with an optional `key_resolver:` callback.
    #
    # Protected header JSON is canonicalized with RFC 8785 JCS when a
    # Hash is supplied, so header bytes are deterministic. Signature
    # values are unpadded base64url (RFC 4648 §5).
    module Jws
      # Supported JWS algorithms (`alg` header values).
      ALGORITHMS = {
        "EdDSA" => { kind: :eddsa, digest: nil }.freeze,
        "ES256" => { kind: :ecdsa, digest: "SHA256", component_size: 32 }.freeze,
        "ES384" => { kind: :ecdsa, digest: "SHA384", component_size: 48 }.freeze,
        "ES512" => { kind: :ecdsa, digest: "SHA512", component_size: 66 }.freeze,
        "RS256" => { kind: :rsa, digest: "SHA256" }.freeze,
        "RS384" => { kind: :rsa, digest: "SHA384" }.freeze,
        "RS512" => { kind: :rsa, digest: "SHA512" }.freeze,
        "PS256" => { kind: :rsa_pss, digest: "SHA256" }.freeze,
        "PS384" => { kind: :rsa_pss, digest: "SHA384" }.freeze,
        "PS512" => { kind: :rsa_pss, digest: "SHA512" }.freeze,
      }.freeze

      module_function

      # The supported JWS algorithm names.
      def supported_algorithms
        ALGORITHMS.keys
      end

      # Encodes a protected header Hash as base64url(JCS(header)).
      def encode_protected_header(header)
        unless header.is_a?(Hash)
          raise Error.new("JWS protected header must be a Hash",
                          reason: :invalid_input)
        end

        ::Canon::AgentPayload.jcs_preimage(header).then do |json|
          base64url(json)
        end
      rescue Error
        raise
      rescue ::Canon::Error => e
        raise Error.new("invalid JWS protected header: #{e.message}",
                        reason: :invalid_jws_header), cause: e
      end

      # Decodes a base64url-encoded protected header into its Hash.
      def decode_protected_header(encoded)
        bytes = decode_base64url_strict(encoded)
        unless bytes
          raise Error.new("JWS protected header is not canonical base64url",
                          reason: :invalid_jws_header)
        end

        header = ::Canon::JsonParsing.parse(bytes.force_encoding(Encoding::UTF_8),
                                            strict_duplicate_keys: true)
        unless header.is_a?(Hash)
          raise Error.new("JWS protected header must be a JSON object",
                          reason: :invalid_jws_header)
        end

        stringify(header)
      rescue Error
        raise
      rescue ::Canon::Error, ::Yeptris::JSON::ParseError,
             ::Yeptris::ParseError, Encoding::InvalidByteSequenceError => e
        raise Error.new("invalid JWS protected header: #{e.message}",
                        reason: :invalid_jws_header), cause: e
      end

      # RFC 7515 §5.1 JWS Signing Input:
      # BASE64URL(UTF8(protected header)) || '.' || BASE64URL(payload).
      # +protected_header+ is a Hash (JCS-canonicalized) or an already
      # base64url-encoded protected header String. +payload+ is a String
      # of raw octets or a Hash/Array canonicalized with JCS.
      def signing_input(protected_header, payload)
        encoded = encoded_protected_header(protected_header)
        payload_bytes =
          case payload
          when String then payload
          when Hash, Array then ::Canon::AgentPayload.jcs_preimage(payload)
          else
            raise Error.new(
              "JWS payload must be a Hash, Array, or String of bytes; " \
              "got #{payload.class}",
              reason: :invalid_input,
            )
          end
        "#{encoded}.#{base64url(payload_bytes)}"
      end

      # Compact JWS signing input (RFC 7515 §5.1). Same bytes as
      # {signing_input}.
      def compact_signing_input(protected_header, payload)
        signing_input(protected_header, payload)
      end

      # Detached JWS signing input (RFC 7515 Appendix F): the detached
      # serialization omits the payload segment, but the signing input is
      # the same protected-header/payload concatenation.
      def detached_signing_input(protected_header, payload)
        signing_input(protected_header, payload)
      end

      # Signs the JWS signing input.
      #
      # @param protected_header [Hash, String] protected header Hash or
      #   already-encoded protected header
      # @param payload [String, Hash, Array] payload octets or JSON value
      # @param private_key [OpenSSL::PKey::PKey, String] signing key
      # @param alg [String, nil] expected JWS algorithm; defaults to the
      #   protected header's `alg`
      # @return [Hash] `{"protected" => String, "signature" => String}`
      def sign(protected_header, payload, private_key:, alg: nil)
        encoded = encoded_protected_header(protected_header)
        header = header_hash(protected_header)
        header_alg = header["alg"]
        algorithm = resolve_algorithm(alg, header_alg)
        data = signing_input(encoded, payload)
        signature = sign_bytes(algorithm, data, private_key)
        { "protected" => encoded, "signature" => base64url(signature) }
      end

      # Verifies a JWS signature over the signing input.
      #
      # @param protected_header [Hash, String] protected header Hash or
      #   encoded protected header
      # @param payload [String, Hash, Array] payload octets or JSON value
      # @param signature [String] base64url signature value
      # @param public_key [OpenSSL::PKey::PKey, String, nil] verification
      #   key (OpenSSL key, PEM/DER text, or raw Ed25519 key bytes)
      # @param key_resolver [Proc, nil] callable receiving the decoded
      #   protected header Hash and returning a verification key
      # @param alg [String, nil] expected JWS algorithm; defaults to the
      #   protected header's `alg`
      # @return [Boolean]
      def verify(protected_header, payload, signature, public_key: nil,
                 key_resolver: nil, alg: nil)
        encoded = encoded_protected_header(protected_header)
        header = header_hash(protected_header)
        algorithm = resolve_algorithm(alg, header["alg"])
        data = signing_input(encoded, payload)
        sig_bytes = decode_base64url_strict(signature)
        unless sig_bytes
          raise Error.new("JWS signature is not canonical base64url",
                          reason: :invalid_input)
        end

        key = public_key || key_resolver&.call(header)
        if key.nil?
          raise Error.new("no verification key: pass public_key: or " \
                          "key_resolver:", reason: :missing_key)
        end

        verify_bytes(algorithm, data, sig_bytes, key)
      end

      # Signs raw bytes +data+ under the JWS algorithm +alg+.
      def sign_bytes(alg, data, private_key)
        info = algorithm_info(alg)
        case info[:kind]
        when :eddsa
          ::Canon::DataIntegrity::Crypto.sign(:ed25519, data, private_key)
        when :ecdsa
          key = open_openssl_key(private_key)
          der = key.sign(info[:digest], data)
          der_to_raw(der, info[:component_size])
        when :rsa
          open_openssl_key(private_key).sign(info[:digest], data)
        when :rsa_pss
          open_openssl_key(private_key).sign(
            info[:digest], data, rsa_padding_mode: "pss"
          )
        end
      rescue ::Canon::DataIntegrity::Error, OpenSSL::PKey::PKeyError => e
        raise Error.new("JWS signing failed: #{e.message}",
                        reason: :crypto_error), cause: e
      end

      # Verifies raw JWS signature bytes over +data+ under +alg+.
      def verify_bytes(alg, data, signature, public_key)
        info = algorithm_info(alg)
        return false unless signature.is_a?(String)

        case info[:kind]
        when :eddsa
          ::Canon::DataIntegrity::Crypto.verify(
            :ed25519, data, signature, public_key
          )
        when :ecdsa
          der = raw_to_der(signature, info[:component_size])
          return false unless der

          open_openssl_key(public_key).verify(info[:digest], der, data)
        when :rsa
          open_openssl_key(public_key).verify(info[:digest], signature, data)
        when :rsa_pss
          open_openssl_key(public_key).verify(
            info[:digest], signature, data, rsa_padding_mode: "pss"
          )
        end
      rescue ::Canon::DataIntegrity::Error => e
        raise Error.new("JWS verification failed: #{e.message}",
                        reason: :crypto_error), cause: e
      rescue Error => e
        raise if e.reason == :invalid_key

        false
      rescue OpenSSL::PKey::PKeyError, OpenSSL::ASN1::ASN1Error
        false
      end

      def resolve_algorithm(explicit, header_alg)
        if header_alg.nil?
          raise Error.new("JWS protected header has no alg",
                          reason: :invalid_jws_header)
        end
        unless header_alg.is_a?(String)
          raise Error.new("JWS protected header alg must be a String",
                          reason: :invalid_jws_header)
        end
        if explicit && explicit.to_s != header_alg
          raise Error.new(
            "alg #{explicit.inspect} does not match protected header alg " \
            "#{header_alg.inspect}",
            reason: :invalid_jws_header,
          )
        end

        algorithm_info(header_alg)
        header_alg
      end

      def algorithm_info(alg)
        name = alg.to_s
        info = ALGORITHMS[name]
        unless info
          raise Error.new("unsupported JWS algorithm: #{alg.inspect}",
                          reason: :unsupported_jws_algorithm)
        end

        info.merge(alg: name)
      end

      def encoded_protected_header(protected_header)
        case protected_header
        when Hash then encode_protected_header(protected_header)
        when String
          unless decode_base64url_strict(protected_header)
            raise Error.new(
              "JWS protected header is not canonical base64url",
              reason: :invalid_jws_header,
            )
          end

          protected_header
        else
          raise Error.new(
            "JWS protected header must be a Hash or base64url String; " \
            "got #{protected_header.class}",
            reason: :invalid_jws_header,
          )
        end
      end

      def header_hash(protected_header)
        case protected_header
        when Hash
          stringify(protected_header)
        when String
          decode_protected_header(protected_header)
        else
          raise Error.new(
            "JWS protected header must be a Hash or base64url String; " \
            "got #{protected_header.class}",
            reason: :invalid_jws_header,
          )
        end
      end

      def open_openssl_key(key)
        return key if key.is_a?(OpenSSL::PKey::PKey)

        if key.is_a?(String)
          begin
            return OpenSSL::PKey.read(key)
          rescue OpenSSL::PKey::PKeyError => e
            raise Error.new("invalid JWS key: #{e.message}",
                            reason: :invalid_key), cause: e
          end
        end

        raise Error.new(
          "JWS key must be an OpenSSL::PKey or a String; got #{key.class}",
          reason: :invalid_key,
        )
      end

      def raw_to_der(raw, component_size)
        return nil unless raw.bytesize == component_size * 2

        r = OpenSSL::BN.new(raw.byteslice(0, component_size), 2)
        s = OpenSSL::BN.new(raw.byteslice(component_size, component_size), 2)
        OpenSSL::ASN1::Sequence.new([
                                      OpenSSL::ASN1::Integer.new(r),
                                      OpenSSL::ASN1::Integer.new(s),
                                    ]).to_der
      end

      def der_to_raw(der, component_size)
        sequence = OpenSSL::ASN1.decode(der)
        unless sequence.is_a?(OpenSSL::ASN1::Sequence) && sequence.value.length == 2
          raise Error.new("ECDSA signature is not an ASN.1 sequence",
                          reason: :crypto_error)
        end

        r = sequence.value[0].value.to_s(2).b
        s = sequence.value[1].value.to_s(2).b
        pad_integer(r, component_size) + pad_integer(s, component_size)
      end

      def pad_integer(bytes, size)
        if bytes.bytesize >= size
          bytes.byteslice(bytes.bytesize - size, size)
        else
          ("\x00" * (size - bytes.bytesize)).b + bytes
        end
      end

      def base64url(bytes)
        ::Canon::DataIntegrity::Multibase.base64url_encode(bytes)
      end

      def decode_base64url_strict(text)
        return nil unless text.is_a?(String) && !text.empty?
        return nil if /\A[A-Za-z0-9_-]+\z/.match?(text).nil?
        return nil if (text.length % 4) == 1

        bytes = ::Canon::DataIntegrity::Multibase.base64url_decode(text)
        return nil unless ::Canon::DataIntegrity::Multibase.base64url_encode(bytes) ==
          text

        bytes
      rescue ::Canon::DataIntegrity::Error
        nil
      end

      def stringify(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, child), out|
            name =
              case key
              when String then key
              when Symbol then key.to_s
              else
                raise Error.new(
                  "JWS header keys must be Strings or Symbols; got #{key.class}",
                  reason: :invalid_jws_header,
                )
              end
            out[name] = stringify(child)
          end
        when Array
          value.map { |child| stringify(child) }
        else
          value
        end
      end

      private_class_method :encoded_protected_header, :header_hash,
                           :open_openssl_key, :raw_to_der, :der_to_raw,
                           :pad_integer, :base64url, :decode_base64url_strict,
                           :stringify, :resolve_algorithm, :algorithm_info
    end
  end
end
