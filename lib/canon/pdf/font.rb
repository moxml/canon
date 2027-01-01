# frozen_string_literal: true

module Canon
  module Pdf
    # Decodes PDF text strings for one font resource: simple fonts use
    # their `/Encoding` (`WinAnsiEncoding`, `MacRomanEncoding`,
    # `StandardEncoding`, base plus `/Differences` glyph names) and an
    # optional `/ToUnicode` CMap; composite (`Type0`) fonts require a
    # `/ToUnicode` CMap (`bfchar`/`bfrange`).
    class Font
      WINANSI_HIGH = {
        0x80 => "\u20AC", 0x82 => "\u201A", 0x83 => "\u0192",
        0x84 => "\u201E", 0x85 => "\u2026", 0x86 => "\u2020",
        0x87 => "\u2021", 0x88 => "\u02C6", 0x89 => "\u2030",
        0x8A => "\u0160", 0x8B => "\u2039", 0x8C => "\u0152",
        0x8E => "\u017D", 0x91 => "\u2018", 0x92 => "\u2019",
        0x93 => "\u201C", 0x94 => "\u201D", 0x95 => "\u2022",
        0x96 => "\u2013", 0x97 => "\u2014", 0x98 => "\u02DC",
        0x99 => "\u2122", 0x9A => "\u0161", 0x9B => "\u203A",
        0x9C => "\u0153", 0x9E => "\u017E", 0x9F => "\u0178"
      }.freeze

      ASCII_GLYPH_NAMES = {
        "space" => " ", "exclam" => "!", "quotedbl" => '"',
        "numbersign" => "#", "dollar" => "$", "percent" => "%",
        "ampersand" => "&", "quotesingle" => "'", "parenleft" => "(",
        "parenright" => ")", "asterisk" => "*", "plus" => "+",
        "comma" => ",", "hyphen" => "-", "period" => ".",
        "slash" => "/", "zero" => "0", "one" => "1", "two" => "2",
        "three" => "3", "four" => "4", "five" => "5", "six" => "6",
        "seven" => "7", "eight" => "8", "nine" => "9", "colon" => ":",
        "semicolon" => ";", "less" => "<", "equal" => "=",
        "greater" => ">", "question" => "?", "at" => "@",
        "bracketleft" => "[", "backslash" => "\\",
        "bracketright" => "]", "asciicircum" => "^",
        "underscore" => "_", "grave" => "`", "braceleft" => "{",
        "bar" => "|", "braceright" => "}", "asciitilde" => "~",
        "bullet" => "\u2022", "endash" => "\u2013", "emdash" => "\u2014",
        "quoteleft" => "\u2018", "quoteright" => "\u2019",
        "quotedblleft" => "\u201C", "quotedblright" => "\u201D",
        "ellipsis" => "\u2026", "Euro" => "\u20AC",
        "trademark" => "\u2122", "copyright" => "\u00A9",
        "registered" => "\u00AE", "degree" => "\u00B0",
        "plusminus" => "\u00B1", "multiply" => "\u00D7",
        "divide" => "\u00F7", "nbspace" => "\u00A0"
      }.freeze

      GLYPH_NAMES = begin
        names = ASCII_GLYPH_NAMES.dup
        ("A".."Z").each { |letter| names[letter] = letter }
        ("a".."z").each { |letter| names[letter] = letter }
        names.freeze
      end

      attr_reader :subtype, :composite

      # @param dict [Hash] resolved font dictionary
      # @param parser [Parser] parser used to resolve references/streams
      # @param max_stream_bytes [Integer] decoded stream limit
      def initialize(dict, parser, max_stream_bytes:)
        @dict = dict
        @parser = parser
        @max_stream_bytes = max_stream_bytes
        @subtype = name_value(dict["Subtype"])
        @composite = @subtype == "Type0"
        @to_unicode = parse_to_unicode
        @encoding = parse_encoding
      end

      # Decode raw PDF string bytes through this font.
      #
      # @param bytes [String] raw PDF string bytes
      # @return [String] UTF-8 text
      def decode(bytes)
        data = bytes.to_s.b
        return "" if data.empty?

        if @to_unicode
          decode_to_unicode(data)
        elsif @composite
          raise UnsupportedPdfError,
                "Type0 font without a ToUnicode CMap"
        else
          decode_simple(data)
        end
      end

      private

      def name_value(value)
        resolved = @parser.resolve(value)
        case resolved
        when Name then resolved.value
        when String then resolved
        end
      end

      def parse_to_unicode
        stream = @parser.resolve(@dict["ToUnicode"])
        return nil unless stream.is_a?(PdfStream)

        CMap.parse(stream.decode(@max_stream_bytes))
      end

      def parse_encoding
        value = @parser.resolve(@dict["Encoding"])
        base = nil
        differences = nil
        case value
        when Name then base = value.value
        when String then base = value
        when Hash
          base = name_value(value["BaseEncoding"])
          differences = @parser.resolve(value["Differences"])
        end
        if @composite && (base.nil? || base.start_with?("Identity"))
          return base_map("WinAnsiEncoding")
        end

        map = base_map(base)
        apply_differences(map, differences) if differences
        map
      end

      def base_map(name)
        case name
        when "MacRomanEncoding" then mac_roman_map
        when "StandardEncoding" then standard_map
        when nil, "WinAnsiEncoding", "PDFDocEncoding" then winansi_map
        else
          if @composite
            raise UnsupportedPdfError,
                  "Unsupported PDF font encoding: #{name}"
          end

          raise UnsupportedPdfError,
                "Unsupported PDF font encoding: #{name}"
        end
      end

      def winansi_map
        map = basic_ascii_map
        (0xA0..0xFF).each do |byte|
          map[byte] = [byte].pack("C")
            .force_encoding(Encoding::ISO_8859_1)
            .encode(Encoding::UTF_8)
        end
        WINANSI_HIGH.each { |byte, char| map[byte] = char }
        map
      end

      def standard_map
        map = basic_ascii_map
        (0xA0..0xFF).each do |byte|
          map[byte] = [byte].pack("C")
            .force_encoding(Encoding::ISO_8859_1)
            .encode(Encoding::UTF_8)
        end
        map
      end

      def mac_roman_map
        map = basic_ascii_map
        (0x80..0xFF).each do |byte|
          map[byte] = [byte].pack("C")
            .force_encoding(Encoding::MacRoman)
            .encode(Encoding::UTF_8)
        rescue EncodingError
          map[byte] = ""
        end
        map
      end

      def basic_ascii_map
        map = {}
        (0x20..0x7E).each { |byte| map[byte] = byte.chr(Encoding::UTF_8) }
        map[0x09] = " "
        map[0x0A] = " "
        map[0x0D] = " "
        map
      end

      def apply_differences(map, differences)
        unless differences.is_a?(Array)
          raise MalformedPdfError, "Malformed PDF font Differences array"
        end

        code = nil
        differences.each do |entry|
          if entry.is_a?(Integer)
            code = entry
          else
            name = entry.is_a?(Name) ? entry.value : entry.to_s
            char = glyph_name(name)
            if code.nil? || code.negative? || code > 255 || char.nil?
              raise UnsupportedPdfError,
                    "Unsupported PDF glyph name: #{name.inspect}"
            end

            map[code] = char
            code += 1
          end
        end
      end

      def glyph_name(name)
        GLYPH_NAMES[name]
      end

      def decode_simple(data)
        data.each_byte.map { |byte| @encoding[byte] }.join
      end

      def decode_to_unicode(data)
        width = code_width
        out = +""
        offset = 0
        while offset < data.bytesize
          chunk = data.byteslice(offset, width)
          offset += chunk.bytesize
          out << decode_chunk(chunk, @to_unicode.lookup(chunk))
        end
        out
      end

      def decode_chunk(chunk, mapped)
        return mapped if mapped
        return "\uFFFD" if @composite || chunk.bytesize != 1

        @encoding[chunk.getbyte(0)] || ""
      end

      def code_width
        return @to_unicode.code_width if @to_unicode.code_width

        @composite ? 2 : 1
      end

      # A parsed ToUnicode CMap: maps source code bytes to UTF-8 text.
      class CMap
        BFRANGE_PATTERN =
          /<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*
           (?:<([0-9A-Fa-f]+)>|\[(.*?)\])/mx

        attr_reader :map

        def self.parse(data)
          text = data.to_s.dup.force_encoding(Encoding::UTF_8)
          unless text.valid_encoding?
            raise MalformedPdfError, "Malformed ToUnicode CMap"
          end

          mapping = {}
          parse_bfchar(text, mapping)
          parse_bfrange(text, mapping)
          new(mapping)
        end

        def self.parse_bfchar(text, mapping)
          text.scan(/beginbfchar(.*?)endbfchar/m) do |block|
            block.first.scan(/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>/) do |src, dst|
              mapping[hex_bytes(src)] = hex_utf16(dst)
            end
          end
        end

        def self.parse_bfrange(text, mapping)
          text.scan(/beginbfrange(.*?)endbfrange/m) do |block|
            block.first.scan(BFRANGE_PATTERN) do |lo_hex, hi_hex, dst_hex, array_text|
              apply_bfrange(mapping, lo_hex, hi_hex, dst_hex, array_text)
            end
          end
        end

        def self.apply_bfrange(mapping, lo_hex, hi_hex, dst_hex, array_text)
          lo = lo_hex.to_i(16)
          hi = hi_hex.to_i(16)
          if hi < lo || (hi - lo) > 65_535
            raise MalformedPdfError, "Malformed ToUnicode CMap range"
          end

          width = (lo_hex.length / 2.0).ceil
          if array_text
            targets = array_text.scan(/<([0-9A-Fa-f]+)>/).flatten
            raise MalformedPdfError, "Malformed ToUnicode CMap range" if
              targets.length < (hi - lo + 1)

            targets.each_with_index do |target, index|
              mapping[int_bytes(lo + index, width)] = hex_utf16(target)
            end
          else
            base = dst_hex.to_i(16)
            dst_width = (dst_hex.length / 2.0).ceil
            (lo..hi).each do |code|
              target = int_bytes(base + (code - lo), dst_width)
              mapping[int_bytes(code, width)] = utf16_bytes(target)
            end
          end
        end

        def self.hex_bytes(hex)
          hex = "0#{hex}" if hex.length.odd?
          [hex].pack("H*").b
        end

        def self.hex_utf16(hex)
          utf16_bytes(hex_bytes(hex))
        end

        def self.utf16_bytes(bytes)
          bytes.force_encoding(Encoding::UTF_16BE).encode(Encoding::UTF_8)
        rescue EncodingError => e
          raise MalformedPdfError,
                "Invalid ToUnicode CMap target: #{e.message}"
        end

        def self.int_bytes(value, width)
          out = +"".b
          (width - 1).downto(0) do |shift|
            out << ((value >> (shift * 8)) & 0xFF).chr
          end
          out
        end

        def initialize(map)
          @map = map.freeze
          @widths = map.keys.map(&:bytesize).uniq.sort
          freeze
        end

        def code_width
          return nil if @widths.empty?

          @widths.include?(2) ? 2 : @widths.first
        end

        def lookup(bytes)
          @map[bytes.to_s.b]
        end
      end
    end
  end
end
