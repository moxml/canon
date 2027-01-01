# frozen_string_literal: true

module Canon
  module DataIntegrity
    # Multibase encodings used by Data Integrity proofs and Multikeys:
    # base58-btc (`z`, Ed25519 proofValue and did:key keys) and
    # base64-url-nopad (`u`, post-quantum proofValue and Multikey keys).
    module Multibase
      BASE58_ALPHABET =
        "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
      BASE58_INDEX = BASE58_ALPHABET.each_char.with_index.to_h.freeze
      BASE58_PATTERN = /\A[1-9A-HJ-NP-Za-km-z]+\z/
      BASE64URL_PATTERN = /\A[A-Za-z0-9_-]+\z/

      module_function

      # Encodes +bytes+ with the given multibase prefix.
      #
      # @param bytes [String] binary key or signature bytes
      # @param base [Symbol] :base58btc or :base64url
      # @return [String] the multibase-encoded ASCII string
      # @raise [Canon::DataIntegrity::Error] for an unknown base
      def encode(bytes, base)
        unless bytes.is_a?(String)
          raise Error.new("multibase input must be a String of bytes",
                          reason: :invalid_multibase)
        end

        case base
        when :base58btc then "z#{base58_encode(bytes)}"
        when :base64url then "u#{base64url_encode(bytes)}"
        else
          raise Error.new("unsupported multibase: #{base.inspect}",
                          reason: :invalid_multibase)
        end
      end

      # Decodes a multibase-encoded string into binary bytes.
      #
      # @param text [String] the multibase string
      # @return [String] binary bytes
      # @raise [Canon::DataIntegrity::Error] for an unknown prefix or
      #   malformed body
      def decode(text)
        unless text.is_a?(String) && !text.empty?
          raise Error.new("multibase value must be a non-empty String",
                          reason: :invalid_multibase)
        end

        prefix = text[0]
        body = text[1..]
        case prefix
        when "z" then base58_decode(body)
        when "u" then base64url_decode(body)
        when "f" then decode_hex(body)
        else
          raise Error.new(
            "unsupported multibase prefix #{prefix.inspect}",
            reason: :invalid_multibase,
          )
        end
      end

      # The multibase prefix for raw bytes, or nil when the String is not
      # a recognised multibase encoding.
      def prefix?(text)
        return false unless text.is_a?(String) && !text.empty?

        case text[0]
        when "z", "u", "f" then text[0]
        end
      end

      def base58_encode(bytes)
        number = 0
        bytes.each_byte { |byte| number = (number * 256) + byte }
        encoded = +""
        while number.positive?
          number, remainder = number.divmod(58)
          encoded.prepend(BASE58_ALPHABET[remainder])
        end
        leading = bytes.each_byte.take_while(&:zero?).length
        ("1" * leading) + encoded
      end

      def base58_decode(text)
        unless BASE58_PATTERN.match?(text)
          raise Error.new("invalid base58-btc multibase body",
                          reason: :invalid_multibase)
        end

        number = 0
        text.each_char { |char| number = (number * 58) + BASE58_INDEX.fetch(char) }
        bytes = +"".b
        while number.positive?
          number, remainder = number.divmod(256)
          bytes.prepend(remainder.chr(Encoding::BINARY))
        end
        leading = text.each_char.take_while { |char| char == "1" }.length
        ("\x00" * leading).b + bytes
      end

      def base64url_encode(bytes)
        [bytes].pack("m0").tr("+/", "-_").delete("=")
      end

      def base64url_decode(text)
        unless BASE64URL_PATTERN.match?(text) && (text.length % 4) != 1
          raise Error.new("invalid base64-url multibase body",
                          reason: :invalid_multibase)
        end

        padded = text + ("=" * ((4 - (text.length % 4)) % 4))
        padded.tr("-_", "+/").unpack1("m")
      rescue ArgumentError => e
        raise Error.new("invalid base64-url multibase body: #{e.message}",
                        reason: :invalid_multibase), cause: e
      end

      def decode_hex(text)
        unless /\A[0-9a-fA-F]*\z/.match?(text) && text.length.even?
          raise Error.new("invalid hex multibase body",
                          reason: :invalid_multibase)
        end

        [text].pack("H*")
      end

      private_class_method :decode_hex
    end
  end
end
