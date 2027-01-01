# frozen_string_literal: true

module Canon
  module Pdf
    # An indirect PDF reference (`N G R`).
    Ref = Struct.new(:num, :gen)

    # A PDF name value (distinct from a PDF string value).
    Name = Struct.new(:value)

    # Minimal PDF tokenizer and value parser over a binary string.
    class Scanner
      WHITESPACE_BYTES = [0x00, 0x09, 0x0A, 0x0C, 0x0D, 0x20].freeze
      DELIMITER_BYTES = [
        0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25
      ].freeze
      NUMBER_INTEGER = /\A[+-]?\d+\z/
      NUMBER_FLOAT = /\A[+-]?(?:\d+\.\d*|\.\d+)\z/

      attr_reader :bytes
      attr_accessor :pos

      def initialize(bytes, pos = 0)
        @bytes = bytes
        @pos = pos
      end

      def size
        @bytes.bytesize
      end

      def eof?
        @pos >= size
      end

      def byte_at(index = @pos)
        @bytes.getbyte(index)
      end

      def skip_ws_comments
        loop do
          byte = byte_at
          break if byte.nil?

          if WHITESPACE_BYTES.include?(byte)
            @pos += 1
          elsif byte == 0x25
            @pos += 1
            @pos += 1 until @pos >= size ||
                byte_at == 0x0A || byte_at == 0x0D
          else
            break
          end
        end
      end

      def read_word
        skip_ws_comments
        start = @pos
        while @pos < size
          byte = byte_at
          break if WHITESPACE_BYTES.include?(byte) ||
            DELIMITER_BYTES.include?(byte)

          @pos += 1
        end
        return nil if @pos == start

        word = @bytes.byteslice(start, @pos - start)
        utf8 = word.dup.force_encoding(Encoding::UTF_8)
        utf8.valid_encoding? ? utf8 : word
      end

      def parse_value
        skip_ws_comments
        if eof?
          raise MalformedPdfError, "Unexpected end of PDF document"
        end

        case byte_at
        when 0x2F then parse_name_value
        when 0x28 then parse_literal_string
        when 0x3C
          if byte_at(@pos + 1) == 0x3C
            @pos += 2
            parse_dict_body
          else
            parse_hex_string
          end
        when 0x5B then parse_array
        else parse_atom
        end
      end

      def parse_name_string
        unless byte_at == 0x2F
          raise MalformedPdfError, "Expected PDF name in object"
        end

        @pos += 1
        out = +"".b
        while @pos < size
          byte = byte_at
          break if WHITESPACE_BYTES.include?(byte) ||
            DELIMITER_BYTES.include?(byte)

          if byte == 0x23 && hex_digit?(byte_at(@pos + 1)) &&
              hex_digit?(byte_at(@pos + 2))
            out << ((hex_nibble(byte_at(@pos + 1)) << 4) |
                    hex_nibble(byte_at(@pos + 2)))
            @pos += 3
          else
            out << byte
            @pos += 1
          end
        end
        utf8 = out.dup.force_encoding(Encoding::UTF_8)
        utf8.valid_encoding? ? utf8 : out
      end

      def parse_name_value
        Name.new(parse_name_string)
      end

      def parse_dict_body
        hash = {}
        loop do
          skip_ws_comments
          if eof?
            raise MalformedPdfError, "Unterminated PDF dictionary"
          end

          if byte_at == 0x3E && byte_at(@pos + 1) == 0x3E
            @pos += 2
            return hash
          end

          key = parse_name_string
          hash[key] = parse_value
        end
      end

      def parse_array
        @pos += 1
        items = []
        loop do
          skip_ws_comments
          if eof?
            raise MalformedPdfError, "Unterminated PDF array"
          end

          if byte_at == 0x5D
            @pos += 1
            return items
          end

          items << parse_value
        end
      end

      def parse_atom
        word = read_word
        if word.nil?
          raise MalformedPdfError, "Unexpected PDF token"
        end

        case word
        when "true" then true
        when "false" then false
        when "null" then nil
        else parse_atom_number(word)
        end
      end

      def parse_atom_number(word)
        if word.match?(NUMBER_INTEGER)
          return Integer(word, 10) if word.start_with?("+", "-")

          return maybe_reference(Integer(word, 10))
        end
        return Float(word) if word.match?(NUMBER_FLOAT)

        raise MalformedPdfError, "Unexpected PDF token: #{word.inspect}"
      end

      # Checks for the `int int R` form after an unsigned integer.
      def maybe_reference(num)
        save = @pos
        second = read_word
        if second&.match?(/\A\d+\z/)
          third = read_word
          if third == "R"
            return Ref.new(num, Integer(second, 10))
          end
        end
        @pos = save
        num
      end

      def parse_literal_string
        @pos += 1
        depth = 1
        out = +"".b
        while @pos < size
          byte = byte_at
          @pos += 1
          case byte
          when 0x5C
            out << parse_string_escape
          when 0x28
            depth += 1
            out << byte
          when 0x29
            depth -= 1
            break if depth.zero?

            out << byte
          else
            out << byte
          end
        end
        unless depth.zero?
          raise MalformedPdfError, "Unterminated PDF string"
        end

        out
      end

      def parse_string_escape
        byte = byte_at
        @pos += 1
        case byte
        when nil then raise MalformedPdfError, "Unterminated PDF escape"
        when 0x6E then "\n".b
        when 0x72 then "\r".b
        when 0x74 then "\t".b
        when 0x62 then "\b".b
        when 0x66 then "\f".b
        when 0x28, 0x29, 0x5C then byte.chr.b
        when 0x0D
          @pos += 1 if byte_at == 0x0A
          "".b
        when 0x0A then "".b
        when 0x30..0x37
          digits = byte.chr
          2.times do
            next_byte = byte_at
            break unless next_byte&.between?(0x30, 0x37)

            digits << next_byte.chr
            @pos += 1
          end
          (digits.to_i(8) & 0xFF).chr.b
        else byte.chr.b
        end
      end

      def parse_hex_string
        @pos += 1
        hex = +""
        loop do
          if eof?
            raise MalformedPdfError, "Unterminated PDF hex string"
          end

          byte = byte_at
          @pos += 1
          break if byte == 0x3E
          next if WHITESPACE_BYTES.include?(byte)
          raise MalformedPdfError, "Invalid PDF hex string" unless
            hex_digit?(byte)

          hex << byte.chr
        end
        hex << "0" if hex.length.odd?
        [hex].pack("H*").b
      end

      def hex_digit?(byte)
        !byte.nil? &&
          (byte.between?(0x30, 0x39) ||
           byte.between?(0x41, 0x46) ||
           byte.between?(0x61, 0x66))
      end

      def hex_nibble(byte)
        return byte - 0x30 if byte <= 0x39
        return byte - 0x41 + 10 if byte <= 0x46

        byte - 0x61 + 10
      end
    end
  end
end
