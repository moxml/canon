# frozen_string_literal: true

module Canon
  module Cbor
    # Strict CBOR decoder (RFC 8949 Section 3): every well-formed data
    # item is accepted, indefinite lengths included; the +strict+ mode
    # enforces the Section 4.2.1 deterministic encoding on the input.
    class Decoder
      class << self
        # @param input [String] the CBOR bytes
        # @param strict [Boolean] when true, refuse input that is not
        #   deterministically encoded
        # @return [Value] the decoded data model
        def parse(input, strict: false)
          new(input, strict: strict).parse
        end
      end

      def initialize(input, strict:)
        unless input.is_a?(String)
          raise ArgumentError, "CBOR input must be a String of bytes, got #{input.class}"
        end

        @input = input.b
        @strict = strict
        @pos = 0
        @depth = 0
        @nodes = 0
      end

      # Parses the single CBOR data item at the start of the input and
      # refuses trailing bytes.
      #
      # @return [Value]
      def parse
        value = parse_item
        if @pos != @input.bytesize
          raise_parse("trailing bytes after CBOR data item (#{@input.bytesize - @pos} left)")
        end
        value
      end

      private

      def raise_parse(message)
        raise Canon::CborParseError, "#{message} at byte #{@pos}"
      end

      def raise_not_deterministic(message, at)
        raise Canon::CborNotDeterministicError, "#{message} at byte #{at}"
      end

      def peek
        @input.getbyte(@pos)
      end

      def read_u8
        byte = peek
        raise_parse("unexpected end of input") if byte.nil?

        @pos += 1
        byte
      end

      def read_be(count)
        raise_parse("unexpected end of input") if @input.bytesize - @pos < count

        value = 0
        count.times do
          value = (value << 8) | @input.getbyte(@pos)
          @pos += 1
        end
        value
      end

      def count_node
        @nodes += 1
        return if @nodes <= MAX_NODES

        raise Canon::SizeLimitExceededError.new(:cbor_nodes, @nodes, MAX_NODES)
      end

      def enter_depth
        if @depth >= MAX_DEPTH
          raise Canon::SizeLimitExceededError.new(:cbor_depth, @depth + 1, MAX_DEPTH)
        end

        @depth += 1
      end

      # Reads an unsigned argument for the additional-information value
      # in 0..=27; 28..=30 are reserved and 31 never reaches this method
      # (callers treat it as indefinite length or break).
      def read_argument(additional, start, what)
        value = case additional
                when 0..23
                  additional
                when 24
                  read_u8
                when 25
                  read_be(2)
                when 26
                  read_be(4)
                when 27
                  read_be(8)
                when 28..30
                  raise Canon::CborParseError,
                        "reserved additional information #{additional} for #{what} at byte #{start}"
                else
                  raise Canon::CborParseError,
                        "invalid additional information #{additional} for #{what} at byte #{start}"
                end
        check_preferred_argument(additional, value, start, what) if @strict
        value
      end

      def check_preferred_argument(additional, value, start, what)
        minimal = minimal_additional_info(value)
        return if additional == minimal

        raise_not_deterministic(
          "non-preferred argument encoding for #{what}: additional " \
          "information #{additional} used for value #{value}, which needs #{minimal}",
          start,
        )
      end

      def parse_item
        start = @pos
        initial = read_u8
        major = initial >> 5
        additional = initial & 0x1f
        case major
        when 0, 1 then parse_integer(major, additional, start)
        when 2 then parse_bytes(additional, start)
        when 3 then parse_text(additional, start)
        when 4 then parse_array(additional, start)
        when 5 then parse_map(additional, start)
        when 6 then parse_tag(additional, start)
        else parse_simple_or_float(additional, start)
        end
      end

      def parse_integer(major, additional, start)
        if additional == 31
          raise_parse("indefinite length is not valid for major type #{major}")
        end

        argument = read_argument(additional, start, "integer")
        count_node
        major.zero? ? UnsignedValue.new(argument) : NegativeValue.new(argument)
      end

      def take_bytes(length, what)
        remaining = @input.bytesize - @pos
        if length > remaining
          raise_parse("truncated #{what}: #{length} bytes declared, #{remaining} available")
        end

        bytes = @input.byteslice(@pos, length)
        @pos += length
        bytes
      end

      def parse_bytes(additional, start)
        count_node
        return parse_indefinite_bytes(start) if additional == 31

        length = read_argument(additional, start, "byte string length")
        BytesValue.new(take_bytes(length, "byte string"))
      end

      def parse_indefinite_bytes(start)
        if @strict
          raise_not_deterministic(
            "indefinite-length byte string is not allowed in deterministic encoding",
            start,
          )
        end

        out = +"".b
        loop do
          current = peek
          raise_parse("unterminated indefinite-length byte string") if current.nil?

          if current == 0xff
            @pos += 1
            return BytesValue.new(out)
          end

          chunk_start = @pos
          initial = read_u8
          major = initial >> 5
          chunk_ai = initial & 0x1f
          if major != 2
            raise Canon::CborParseError,
                  "indefinite-length byte string chunk must be a definite-length " \
                  "byte string, found major type #{major} at byte #{chunk_start}"
          end
          if chunk_ai == 31
            raise Canon::CborParseError,
                  "chunk of an indefinite-length byte string must be " \
                  "definite-length at byte #{chunk_start}"
          end

          length = read_argument(chunk_ai, chunk_start, "byte string chunk")
          out << take_bytes(length, "byte string chunk")
        end
      end

      def parse_text(additional, start)
        count_node
        return parse_indefinite_text(start) if additional == 31

        length = read_argument(additional, start, "text string length")
        text_start = @pos
        bytes = take_bytes(length, "text string")
        TextValue.new(decode_utf8(bytes, "invalid UTF-8 in text string at byte #{text_start}"))
      end

      def parse_indefinite_text(start)
        if @strict
          raise_not_deterministic(
            "indefinite-length text string is not allowed in deterministic encoding",
            start,
          )
        end

        out = +""
        loop do
          current = peek
          raise_parse("unterminated indefinite-length text string") if current.nil?

          if current == 0xff
            @pos += 1
            return TextValue.new(out)
          end

          chunk_start = @pos
          initial = read_u8
          major = initial >> 5
          chunk_ai = initial & 0x1f
          if major != 3
            raise Canon::CborParseError,
                  "indefinite-length text string chunk must be a definite-length " \
                  "text string, found major type #{major} at byte #{chunk_start}"
          end
          if chunk_ai == 31
            raise Canon::CborParseError,
                  "chunk of an indefinite-length text string must be " \
                  "definite-length at byte #{chunk_start}"
          end

          length = read_argument(chunk_ai, chunk_start, "text string chunk")
          text_start = @pos
          bytes = take_bytes(length, "text string chunk")
          out << decode_utf8(bytes, "invalid UTF-8 in text string chunk at byte #{text_start}")
        end
      end

      def decode_utf8(bytes, message)
        text = bytes.dup.force_encoding(Encoding::UTF_8)
        raise Canon::CborParseError, message unless text.valid_encoding?

        text
      end

      def parse_array(additional, start)
        count_node
        enter_depth
        begin
          if additional == 31
            parse_indefinite_array(start)
          else
            length = read_argument(additional, start, "array length")
            items = []
            length.times { items << parse_item }
            ArrayValue.new(items)
          end
        ensure
          @depth -= 1
        end
      end

      def parse_indefinite_array(start)
        if @strict
          raise_not_deterministic(
            "indefinite-length array is not allowed in deterministic encoding",
            start,
          )
        end

        items = []
        loop do
          current = peek
          raise_parse("unterminated indefinite-length array") if current.nil?

          if current == 0xff
            @pos += 1
            break
          end
          items << parse_item
        end
        ArrayValue.new(items)
      end

      def parse_map(additional, start)
        count_node
        enter_depth
        begin
          parse_map_body(additional, start)
        ensure
          @depth -= 1
        end
      end

      def parse_map_body(additional, start)
        indefinite = additional == 31
        length = if indefinite
                   check_strict_map(start)
                   0
                 else
                   read_argument(additional, start, "map length")
                 end
        entries = []
        seen = {}
        last_key = nil
        index = 0
        loop do
          break if map_finished?(indefinite, index, length)

          key_start = @pos
          key = parse_item
          check_indefinite_map_after_key if indefinite
          value = parse_item
          last_key = check_map_key(key, key_start, seen, last_key)
          entries << [key, value]
          index += 1
        end
        MapValue.new(entries)
      end

      def check_strict_map(start)
        return unless @strict

        raise_not_deterministic(
          "indefinite-length map is not allowed in deterministic encoding",
          start,
        )
      end

      def map_finished?(indefinite, index, length)
        return index == length unless indefinite

        current = peek
        raise_parse("unterminated indefinite-length map") if current.nil?

        if current == 0xff
          @pos += 1
          return true
        end
        false
      end

      def check_indefinite_map_after_key
        current = peek
        raise_parse("unterminated indefinite-length map") if current.nil?
        return unless current == 0xff

        raise_parse("indefinite-length map terminated after a key without a value")
      end

      def check_map_key(key, key_start, seen, last_key)
        key_bytes = Encoder.encode_deterministic(key)
        if @strict && last_key
          if key_bytes == last_key
            raise Canon::CborDuplicateKeyError, "duplicate map key #{key} at byte #{key_start}"
          end

          if (key_bytes <=> last_key).negative?
            raise_not_deterministic(
              "map keys are not in bytewise-lexicographic order: #{key} at " \
              "byte #{key_start} sorts before the previous key",
              key_start,
            )
          end
        end
        if seen.key?(key_bytes)
          raise Canon::CborDuplicateKeyError, "duplicate map key #{key} at byte #{key_start}"
        end

        seen[key_bytes] = true
        key_bytes
      end

      def parse_tag(additional, start)
        raise_parse("indefinite length is not valid for a tag") if additional == 31

        tag = read_argument(additional, start, "tag")
        count_node
        enter_depth
        begin
          TagValue.new(tag, parse_item)
        ensure
          @depth -= 1
        end
      end

      def parse_simple_or_float(additional, start)
        case additional
        when 0..19
          count_node
          SimpleValue.new(additional)
        when 20
          count_node
          BoolValue.new(false)
        when 21
          count_node
          BoolValue.new(true)
        when 22
          count_node
          NullValue.new
        when 23
          count_node
          UndefinedValue.new
        when 24
          parse_simple_byte
        when 25, 26, 27
          parse_float(additional, start)
        when 28..30
          raise Canon::CborParseError,
                "reserved additional information #{additional} in major type 7 at byte #{@pos}"
        else
          raise Canon::CborParseError, "unexpected break stop code (0xff) at byte #{@pos}"
        end
      end

      def parse_simple_byte
        value = read_u8
        if value < 32
          raise Canon::CborParseError,
                "invalid simple value #{value}: simple values 24..=31 are reserved " \
                "and 0..=23 are encoded in the initial byte at byte #{@pos}"
        end

        count_node
        SimpleValue.new(value)
      end

      def parse_float(additional, start)
        value = case additional
                when 25 then Encoder.f16_to_f64(read_be(2))
                when 26 then [read_be(4)].pack("N").unpack1("g")
                else [read_be(8)].pack("Q>").unpack1("G")
                end
        check_float(value, start)
        count_node
        FloatValue.new(value)
      end

      def check_float(value, start)
        return unless @strict

        canonical = Encoder.encode_float(value)
        return if @input.byteslice(start, @pos - start) == canonical

        raise_not_deterministic(
          "non-preferred floating-point encoding for #{FloatValue.new(value)}: " \
          "must be encoded as #{canonical.unpack1('H*')}",
          start,
        )
      end

      def minimal_additional_info(value)
        if value < 24
          value
        elsif value <= 0xff
          24
        elsif value <= 0xffff
          25
        elsif value <= 0xffff_ffff
          26
        else
          27
        end
      end
    end
  end
end
