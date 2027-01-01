# frozen_string_literal: true

module Canon
  module Cborld
    # The Value Codec: registry-dictionary lookup, typed-value encoding
    # and decoding, and the integer <-> byte-sequence conversion used by
    # the tables encoded as bytes.
    #
    # The integer byte-sequence width selection mirrors the reference
    # implementation (1, 2, 4 or 8 bytes, big-endian; signed values use
    # two's complement); decoders accept any of those widths.
    module ValueCodec
      MAX_SAFE = Cborld::MAX_SAFE_INTEGER

      module_function

      # The table type for a term and its JSON-LD type (the URL binding
      # takes precedence over the declared type).
      #
      # @param term_info [Hash] `{ term:, def:, term_id:, plural: }`
      # @param term_type [String, nil]
      # @return [String]
      def table_type(term_info, term_type)
        definition = term_info[:def] || {}
        is_url =
          ["@id", "@type"].include?(term_info[:term]) ||
          ["@id", "@type"].include?(definition["@id"]) ||
          ["@id", "@vocab"].include?(term_type)
        return "url" if is_url
        return term_type unless term_type.nil?

        "none"
      end

      # True when +value+ is an integer number in the CBOR-LD / ECMAScript
      # sense (an Integer, or a finite integral Float).
      #
      # @param value [Object]
      # @return [Boolean]
      def integer_value?(value)
        return true if value.is_a?(Integer)

        value.is_a?(Float) && value.finite? && value == value.truncate
      end

      # Encode Value algorithm.
      #
      # @param state [State]
      # @param term_info [Hash]
      # @param term_type [String, nil]
      # @param value [Object] a scalar value
      # @return [Object] the encoded value (possibly the original value)
      def encode_value(state, term_info, term_type, value)
        table_type = table_type(term_info, term_type)
        if table_type == "url" && !value.is_a?(String)
          raise CborLdUnknownValueError.new(
            "invalid value type #{value.class} for URL; expected String",
            code: "ERR_UNSUPPORTED_JSON_TYPE",
          )
        end

        encoded = encode_from_table(state, table_type, value)
        return encoded unless encoded == NO_VALUE

        codec = state.type_encoder(table_type)
        if codec
          encoded_data = codec.encode(state, term_info, value)
          unless encoded_data == NO_VALUE
            if !state.semantic_compression &&
                term_info[:plural] == false &&
                encoded_data.is_a?(Array)
              return value
            end

            return encoded_data
          end
        end

        value
      end

      # Registry-dictionary lookup (the first part of Encode Value).
      #
      # @api private
      def encode_from_table(state, table_type, value)
        return NO_VALUE unless state.type_table.key?(table_type)

        sub_table = state.type_table[table_type]
        lookup = table_lookup_key(value)
        if sub_table.key?(lookup)
          int_value = sub_table[lookup]
          convert_to_bytes = state.types_encoded_as_bytes.key?(table_type)
          return convert_to_bytes ? bytes_from_integer(int_value, signed: false) : int_value
        end
        if table_type != "none" && integer_value?(value)
          int_value = value.to_i
          return bytes_from_integer(int_value, signed: true)
        end
        NO_VALUE
      end

      # Table lookups treat integral Floats and Integers as the same
      # ECMAScript number.
      #
      # @api private
      def table_lookup_key(value)
        if value.is_a?(Float) && integer_value?(value)
          value.to_i
        else
          value
        end
      end

      # Create Value Decoder + Decode Value algorithms.
      #
      # @param state [State]
      # @param term_info [Hash]
      # @param term_type [String, nil]
      # @param value [Object]
      # @return [Object] the decoded value, or {Cborld::NO_DECODER} when
      #   the value is an unhandled array requiring structural conversion
      def create_value_decoder(state, term_info, value, term_type)
        table_type = table_type(term_info, term_type)

        if state.reverse_type_table.key?(table_type)
          result = decode_from_table(state, table_type, value)
          return result unless result == NO_VALUE
        end

        codec = state.type_decoder(table_type)
        if codec
          decoded = codec.decode(state, term_info, value)
          return decoded unless decoded == NO_VALUE
        end

        return value unless value.is_a?(Array)

        NO_DECODER
      end

      # Registry-dictionary decoding (steps 8.1-8.8 of Create Value
      # Decoder).
      #
      # @api private
      def decode_from_table(state, table_type, value)
        sub_table = state.reverse_type_table[table_type]
        encoded_as_bytes = state.types_encoded_as_bytes.key?(table_type)
        use_table = false
        int_value = nil

        if value.is_a?(ByteString) && encoded_as_bytes
          use_table = true
          int_value = unsigned_from_bytes(value.bytes)
        elsif integer_value?(value) && !encoded_as_bytes
          use_table = true
          int_value = value.to_i
        end

        if use_table
          unless sub_table.key?(int_value)
            raise CborLdUnknownValueError.new(
              "unknown compressed value #{int_value.inspect} for table " \
              "#{table_type.inspect}",
              code: "ERR_UNKNOWN_COMPRESSED_VALUE",
            )
          end
          return sub_table[int_value]
        end

        if value.is_a?(ByteString) && table_type != "none"
          return signed_from_bytes(value.bytes)
        end

        NO_VALUE
      end

      # Converts an integer to big-endian bytes (width 1/2/4/8).
      #
      # @param int_value [Integer]
      # @param signed [Boolean] true for two's-complement signed
      # @return [ByteString]
      # @raise [Canon::CborLdUnknownValueError] value too large
      def bytes_from_integer(int_value, signed:)
        unless int_value.is_a?(Integer)
          raise CborLdUnknownValueError.new(
            "cannot convert #{int_value.inspect} to bytes",
            code: "ERR_UNSUPPORTED_JSON_TYPE",
          )
        end
        raw = signed ? signed_bytes(int_value) : unsigned_bytes(int_value)
        ByteString.new(raw)
      end

      # @api private
      def unsigned_bytes(value)
        if value.negative?
          raise CborLdUnknownValueError.new(
            "negative value #{value} cannot be encoded as unsigned bytes",
            code: "ERR_COMPRESSION_VALUE_TOO_LARGE",
          )
        elsif value < 0xFF
          [value].pack("C")
        elsif value < 0xFFFF
          [value].pack("n")
        elsif value < 0xFFFFFFFF
          [value].pack("N")
        elsif value < MAX_SAFE
          [value].pack("Q>")
        else
          raise CborLdUnknownValueError.new(
            "compression value #{value} is too large for bytes",
            code: "ERR_COMPRESSION_VALUE_TOO_LARGE",
          )
        end
      end

      # @api private
      def signed_bytes(value)
        if value >= -0x80 && value < 0x7F
          [value].pack("c")
        elsif value >= -0x8000 && value < 0x7FFF
          [value].pack("s>")
        elsif value >= -0x80000000 && value < 0x7FFFFFFF
          [value].pack("l>")
        elsif value >= -0x8000000000000000 && value < MAX_SAFE
          [value].pack("q>")
        else
          raise CborLdUnknownValueError.new(
            "compression value #{value} is too large for bytes",
            code: "ERR_COMPRESSION_VALUE_TOO_LARGE",
          )
        end
      end

      # Unsigned big-endian integer conversion of a byte sequence.
      #
      # @param bytes [String]
      # @return [Integer]
      # @raise [Canon::CborLdUnknownValueError] unsupported byte length
      def unsigned_from_bytes(bytes)
        raw = bytes.b
        case raw.bytesize
        when 1 then raw.getbyte(0)
        when 2 then raw.unpack1("n")
        when 4 then raw.unpack1("N")
        when 8 then raw.unpack1("Q>")
        else
          raise CborLdUnknownValueError.new(
            "improperly formatted compressed integer bytes (#{raw.bytesize} " \
            "bytes)",
            code: "ERR_UNKNOWN_COMPRESSED_VALUE",
          )
        end
      end

      # Signed two's-complement big-endian integer conversion of a byte
      # sequence.
      #
      # @param bytes [String]
      # @return [Integer]
      # @raise [Canon::CborLdUnknownValueError] unsupported byte length
      def signed_from_bytes(bytes)
        raw = bytes.b
        case raw.bytesize
        when 1 then raw.unpack1("c")
        when 2 then raw.unpack1("s>")
        when 4 then raw.unpack1("l>")
        when 8 then raw.unpack1("q>")
        else
          raise CborLdUnknownValueError.new(
            "improperly formatted compressed integer bytes (#{raw.bytesize} " \
            "bytes)",
            code: "ERR_UNKNOWN_COMPRESSED_VALUE",
          )
        end
      end
    end
  end
end
