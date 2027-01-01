# frozen_string_literal: true

module Canon
  module Pdf
    # Interprets one page's decoded content streams and extracts
    # positioned text into normalized lines. Supports the text object
    # and text state operators (`BT`, `ET`, `Tf`, `Td`, `TD`, `Tm`,
    # `T*`, `TL`, `Tc`, `Tw`, `Tz`, `Ts`, `Tj`, `TJ`, `'`, `"`),
    # concatenating text strings in content order and normalizing runs
    # of horizontal whitespace. Inline images (`BI ... EI`) are skipped
    # and other operators are ignored.
    class ContentExtractor
      # A `TJ` numeric adjustment at or below this value inserts a word
      # space between the surrounding strings.
      TJ_SPACE_THRESHOLD = -200

      # Content tokenizer: values are strings, names, arrays, dicts and
      # numbers; bare words are operators.
      class ContentScanner < Scanner
        OPERAND_BYTES = [0x28, 0x2F, 0x3C, 0x5B].freeze

        def next_token
          skip_ws_comments
          return nil if eof?

          byte = byte_at
          return [:value, parse_value] if OPERAND_BYTES.include?(byte)

          word = read_bare_word
          return nil if word.nil? || word.empty?

          case word
          when "true" then [:value, true]
          when "false" then [:value, false]
          when "null" then [:value, nil]
          else
            numeric = numeric_word(word)
            numeric ? [:value, numeric] : [:operator, word]
          end
        end

        def skip_inline_image
          while @pos < size
            if WHITESPACE_BYTES.include?(byte_at) &&
                @bytes.byteslice(@pos + 1, 2) == "EI".b
              after = byte_at(@pos + 3)
              if after.nil? || WHITESPACE_BYTES.include?(after) ||
                  DELIMITER_BYTES.include?(after)
                @pos += 3
                return
              end
            end
            @pos += 1
          end
          raise MalformedPdfError, "Unterminated PDF inline image"
        end

        private

        def read_bare_word
          skip_ws_comments
          start = @pos
          while @pos < size
            byte = byte_at
            break if WHITESPACE_BYTES.include?(byte) ||
              DELIMITER_BYTES.include?(byte)

            @pos += 1
          end
          return nil if @pos == start

          @bytes.byteslice(start, @pos - start).to_s
        end

        def numeric_word(word)
          if word.match?(NUMBER_INTEGER)
            return Integer(word, 10)
          end
          return Float(word) if word.match?(NUMBER_FLOAT)

          if word.match?(/\A[+-]?(?:\d|\.\d)/)
            raise MalformedPdfError, "Malformed PDF number token: #{word.inspect}"
          end

          nil
        end
      end

      def initialize(content, fonts:, default_font:)
        @content = content.b
        @fonts = fonts
        @default_font = default_font
        @lines = []
        @current_line = +""
        @pending_break = false
        @pending_space = false
        @line_matrix = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]
        @leading = 0.0
        @current_font = nil
        @font_size = 1.0
        @word_spacing = 0.0
        @char_spacing = 0.0
        @horizontal_scaling = 100.0
        @rise = 0.0
      end

      # @return [Array<String>] normalized extracted text lines
      def extract
        scanner = ContentScanner.new(@content)
        operands = []
        loop do
          token = scanner.next_token
          break if token.nil?

          kind, value = token
          if kind == :value
            operands << value
          elsif value == "BI"
            operands.clear
            scanner.skip_inline_image
          else
            process_operator(value, operands)
            operands.clear
          end
        end
        flush_line unless @current_line.empty?
        @lines
      end

      private

      def process_operator(operator, operands)
        case operator
        when "BT" then begin_text
        when "ET" then nil
        when "Tf" then set_font(operands)
        when "Td" then move_text(operands, false)
        when "TD" then move_text(operands, true)
        when "Tm" then set_text_matrix(operands)
        when "T*" then next_line
        when "TL" then @leading = number_operand(operands.first)
        when "Tc" then @char_spacing = number_operand(operands.first)
        when "Tw" then @word_spacing = number_operand(operands.first)
        when "Tz" then @horizontal_scaling = number_operand(operands.first)
        when "Ts" then @rise = number_operand(operands.first)
        when "'"
          next_line
          show_string(operands.first)
        when '"'
          show_double_quote(operands)
        when "Tj" then show_string(operands.first)
        when "TJ" then show_array(operands.first)
        when "BI" then nil
        end
      end

      def begin_text
        @line_matrix = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]
        mark_line_break
      end

      def set_font(operands)
        name = operands[0]
        size = operands[1]
        unless name.is_a?(Name) && size.is_a?(Numeric)
          raise MalformedPdfError, "Malformed PDF Tf operator"
        end

        font = @fonts[name.value]
        if font.nil?
          raise MalformedPdfError,
                "PDF font resource not found: #{name.value.inspect}"
        end

        @current_font = font
        @font_size = size.to_f
      end

      def move_text(operands, set_leading)
        tx = operands[0]
        ty = operands[1]
        unless tx.is_a?(Numeric) && ty.is_a?(Numeric)
          raise MalformedPdfError, "Malformed PDF text positioning operator"
        end

        translate_line(tx.to_f, ty.to_f)
        @leading = -ty.to_f if set_leading
        mark_line_break if ty.abs > 0.001
      end

      def set_text_matrix(operands)
        unless operands.length == 6 && operands.all?(Numeric)
          raise MalformedPdfError, "Malformed PDF Tm operator"
        end

        @line_matrix = operands.map(&:to_f)
        mark_line_break
      end

      def next_line
        translate_line(0.0, -@leading)
        mark_line_break
      end

      def translate_line(offset_x, offset_y)
        a, b, c, d, e, f = @line_matrix
        @line_matrix = [
          a, b, c, d,
          (a * offset_x) + (c * offset_y) + e,
          (b * offset_x) + (d * offset_y) + f
        ]
      end

      def mark_line_break
        @pending_break = true unless @current_line.empty?
      end

      def show_double_quote(operands)
        unless operands.length == 3
          raise MalformedPdfError, "Malformed PDF double-quote operator"
        end

        @word_spacing = number_operand(operands[0])
        @char_spacing = number_operand(operands[1])
        next_line
        show_string(operands[2])
      end

      def show_string(operand)
        unless operand.is_a?(String)
          raise MalformedPdfError, "PDF text operator requires a string"
        end

        emit(decode_string(operand))
      end

      def show_array(operand)
        unless operand.is_a?(Array)
          raise MalformedPdfError, "PDF TJ operator requires an array"
        end

        operand.each do |item|
          if item.is_a?(String)
            emit(decode_string(item))
          elsif item.is_a?(Numeric)
            @pending_space = true if item <= TJ_SPACE_THRESHOLD
          else
            raise MalformedPdfError, "Malformed PDF TJ array entry"
          end
        end
      end

      def decode_string(bytes)
        font = @current_font || @default_font
        font.decode(bytes)
      end

      def emit(text)
        return if text.empty?

        pieces = text.split(/\r\n|\r|\n/, -1)
        pieces.each_with_index do |piece, index|
          if index.positive? && !@current_line.empty?
            @pending_break = true
          end
          start_text_if_needed
          append_space_if_pending if @pending_space
          @current_line << piece unless piece.empty?
        end
      end

      def start_text_if_needed
        flush_line if @pending_break && !@current_line.empty?
        @pending_break = false
      end

      def append_space_if_pending
        @pending_space = false
        return if @current_line.empty?
        return if @current_line.end_with?(" ", "\t")

        @current_line << " "
      end

      def flush_line
        line = @current_line.gsub(/[ \t]+/, " ").strip
        @lines << line unless line.empty?
        @current_line = +""
        @pending_space = false
        @pending_break = false
      end

      def number_operand(value)
        return value if value.is_a?(Numeric)

        raise MalformedPdfError, "PDF numeric operand expected"
      end
    end
  end
end
