# frozen_string_literal: true

module Canon
  module Cborld
    module Codecs
      # The Multibase Codec (`https://w3id.org/security#multibase`):
      # converts a multibase-encoded string into a raw byte string whose
      # first byte is the multibase prefix byte. Supported prefixes:
      # `z` (0x7a, base58btc), `u` (0x75, base64url without padding) and
      # `M` (0x4d, base64pad).
      module Multibase
        PREFIX_BYTES = {
          "z" => 0x7a,
          "u" => 0x75,
          "M" => 0x4d,
        }.freeze

        BYTE_PREFIXES = {
          0x7a => "z",
          0x75 => "u",
          0x4d => "M",
        }.freeze

        module_function

        # Encode Multibase algorithm.
        #
        # @param state [State]
        # @param term_info [Hash]
        # @param value [Object]
        # @return [ByteString, Symbol] the byte string, or
        #   {Cborld::NO_VALUE}
        # @raise [Canon::CborLdUnknownValueError] invalid multibase body
        def encode(_state, _term_info, value)
          return Cborld::NO_VALUE unless value.is_a?(String)
          return Cborld::NO_VALUE if value.empty?

          prefix_char = value[0]
          prefix_byte = PREFIX_BYTES[prefix_char]
          return Cborld::NO_VALUE unless prefix_byte

          content = value[1..]
          suffix =
            case prefix_char
            when "z"
              Base58.decode(content) ||
              raise(CborLdUnknownValueError.new(
                      "invalid base58btc multibase value #{value.inspect}",
                      code: "ERR_INVALID_MULTIBASE",
                    ))
            when "u"
              decode_base64url(value, content)
            when "M"
              decode_base64pad(value, content)
            end
          ByteString.new([prefix_byte].pack("C") + suffix)
        end

        # Decode Multibase algorithm (create decoder + decode value).
        #
        # @param state [State]
        # @param term_info [Hash]
        # @param value [Object]
        # @return [String, Symbol] the multibase string, or
        #   {Cborld::NO_VALUE}
        def decode(_state, _term_info, value)
          return Cborld::NO_VALUE unless value.is_a?(ByteString)

          bytes = value.bytes
          return Cborld::NO_VALUE if bytes.empty?

          prefix_byte = bytes.getbyte(0)
          prefix_char = BYTE_PREFIXES[prefix_byte]
          return Cborld::NO_VALUE unless prefix_char

          suffix = bytes.byteslice(1, bytes.bytesize - 1)
          decoded =
            case prefix_char
            when "z"
              Base58.encode(suffix)
            when "u"
              Base64Codec.encode_urlsafe_nopad(suffix)
            when "M"
              Base64Codec.encode(suffix)
            end
          prefix_char + decoded
        end

        # @api private
        def decode_base64url(original, content)
          decoded = Base64Codec.decode_urlsafe_nopad(content)
          if decoded.nil? ||
              Base64Codec.encode_urlsafe_nopad(decoded) != content
            raise CborLdUnknownValueError.new(
              "invalid base64url multibase value #{original.inspect}",
              code: "ERR_INVALID_MULTIBASE",
            )
          end
          decoded
        end

        # @api private
        def decode_base64pad(original, content)
          decoded = Base64Codec.decode(content)
          if decoded.nil? || Base64Codec.encode(decoded) != content
            raise CborLdUnknownValueError.new(
              "invalid base64pad multibase value #{original.inspect}",
              code: "ERR_INVALID_MULTIBASE",
            )
          end
          decoded
        end
      end
    end
  end
end
