# frozen_string_literal: true

module Canon
  module Cborld
    # base58btc (the Bitcoin base58 alphabet, multibase prefix `z`),
    # shared by the Multibase Codec and the Base58 DID URL Codec.
    module Base58
      # The base58btc alphabet.
      ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

      # Reverse table: character => index.
      INDEX = ALPHABET.each_char.with_index.to_h.freeze

      module_function

      # Encodes raw bytes as base58btc. Leading zero bytes encode as
      # leading `1` characters.
      #
      # @param bytes [String] the raw bytes
      # @return [String] the base58btc text
      def encode(bytes)
        raw = bytes.b
        return "" if raw.empty?

        leading = 0
        leading += 1 while leading < raw.bytesize && raw.getbyte(leading).zero?

        number = 0
        raw.each_byte { |byte| number = (number << 8) | byte }

        encoded = +""
        while number.positive?
          number, remainder = number.divmod(58)
          encoded << ALPHABET[remainder]
        end
        encoded = encoded.reverse
        ("1" * leading) + encoded
      end

      # Decodes base58btc text into raw bytes. Leading `1` characters
      # decode as leading zero bytes.
      #
      # @param text [String] the base58btc text
      # @return [String, nil] the decoded bytes (ASCII-8BIT), or nil when
      #   +text+ contains a character outside the base58btc alphabet
      def decode(text)
        return nil unless text.is_a?(String)

        raw = text.b
        return "".b if raw.empty?

        leading = 0
        leading += 1 while leading < raw.bytesize && raw.getbyte(leading) == 0x31 # "1"

        number = 0
        raw.each_byte do |byte|
          index = INDEX[byte.chr]
          return nil if index.nil?

          number = (number * 58) + index
        end

        body =
          if number.zero?
            "".b
          else
            hex = number.to_s(16)
            hex = "0#{hex}" if hex.length.odd?
            [hex].pack("H*")
          end
        ("\x00".b * leading) + body
      end
    end
  end
end
