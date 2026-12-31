# frozen_string_literal: true

module Canon
  module Digest
    # Streaming canonical JSON writer: parses JSON from an io in
    # chunks and writes the canonical form `Canon.format_json`
    # produces — object keys sorted (Ruby String order), two-space
    # indent for containers, yeptris' number shapes — straight into
    # the sink.
    #
    # Memory is bounded by the largest single container that must be
    # held: an object buffers its members until its keys can be
    # sorted, arrays and scalars stream element by element. The
    # parsing rules follow the strict JSON engine (RFC 8259 plus the
    # duplicate-key refusal, the lone-surrogate refusal and the
    # nesting guard the in-memory formatter inherits from yeptris).
    class JsonStream
      NON_WHITESPACE = /[^ \t\r\n]/
      STRING_SPECIAL = /["\\]/
      TOKEN_DELIMITER = /[ \t\r\n,\]}:\[]/
      NUMBER_PATTERN = /\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z/
      CONTROLS = /[\x00-\x1f]/
      # The JSON engine's nesting guard: a value enclosed by this many
      # containers is refused (the in-memory lane's limit).
      MAX_DEPTH = 1000
      EMPTY_BINARY = "".b.freeze
      HEX_DIGITS = {}.tap do |table|
        (0..9).each { |digit| table[digit + 48] = digit }
        (10..15).each do |value|
          table[value + 55] = value
          table[value + 87] = value
        end
      end.freeze
      SHORT_ESCAPES = {
        0x22 => 0x22, 0x2F => 0x2F, 0x5C => 0x5C, 0x62 => 0x08,
        0x66 => 0x0C, 0x6E => 0x0A, 0x72 => 0x0D, 0x74 => 0x09
      }.freeze
      LITERALS = { 0x74 => "true", 0x66 => "false", 0x6E => "null" }.freeze
      INDENT = "  "

      def self.digest(io, sink, chunk:)
        write(io, sink, chunk: chunk)
        sink.hexdigest
      end

      # Stream the canonical JSON bytes into `sink` without hashing —
      # the canonicalize lane's entry point ({Canon::Digest.canonicalize_io}).
      def self.write(io, sink, chunk:)
        new(io, sink, chunk: chunk).run
        sink
      end

      def initialize(io, sink, chunk:)
        @io = io
        @sink = sink
        @chunk_size = chunk
        @buffer = +"".b
        @position = 0
        @eof = false
      end

      # rubocop:disable-next Metrics/MethodLength, Metrics/CyclomaticComplexity
      def run
        frames = []
        target = @sink
        depth = 0
        loop do
          # Parse one value into (target, depth).
          byte = next_nonspace_byte
          raise_syntax("unexpected end of input") if byte.nil?
          raise_syntax if depth >= MAX_DEPTH

          case byte
          when 0x7B # '{'
            consume_byte
            frame = { kind: :object, out: target, depth: depth, members: {} }
            if next_nonspace_byte == 0x7D
              consume_byte
              target << "{}"
            else
              frames.push(frame)
              read_object_key(frame)
              target = +""
              depth = frame[:depth] + 1
              next
            end
          when 0x5B # '['
            consume_byte
            if next_nonspace_byte == 0x5D
              consume_byte
              target << "[]"
            else
              frame = { kind: :array, out: target, depth: depth }
              frames.push(frame)
              target << "[\n" << indent(depth + 1)
              depth += 1
              next
            end
          when 0x22 # '"'
            target << '"'
            scan_string(target, false)
            target << '"'
          else
            read_scalar(target, byte)
          end

          # A value completed into (target, depth): unwind containers.
          loop do
            frame = frames.last
            if frame.nil?
              check_trailing_content
              return
            end

            if frame[:kind] == :array
              byte = next_nonspace_byte
              case byte
              when 0x2C # ','
                consume_byte
                frame[:out] << ",\n" << indent(frame[:depth] + 1)
                target = frame[:out]
                depth = frame[:depth] + 1
                break
              when 0x5D # ']'
                consume_byte
                frame[:out] << "\n" << indent(frame[:depth]) << "]"
                frames.pop
                target = frame[:out]
                depth = frame[:depth]
              else
                raise_syntax("expected ',' or ']' in array")
              end
            else
              key = frame[:key]
              if frame[:members].key?(key)
                raise Canon::ValidationError.new(
                  %(duplicate key "#{key}" in JSON object), format: :json
                )
              end
              frame[:members][key] = target
              byte = next_nonspace_byte
              case byte
              when 0x2C # ','
                consume_byte
                read_object_key(frame)
                target = +""
                depth = frame[:depth] + 1
                break
              when 0x7D # '}'
                consume_byte
                write_object(frame)
                frames.pop
                target = frame[:out]
                depth = frame[:depth]
              else
                raise_syntax("expected ',' or '}' in object")
              end
            end
          end
        end
      end

      private

      def write_object(frame)
        members = frame[:members]
        out = frame[:out]
        pad = indent(frame[:depth] + 1)
        out << "{\n"
        members.keys.sort.each_with_index do |key, index|
          out << ",\n" if index.positive?
          out << pad << Canon::Json::JCS.escape_string(key) <<
            ": " << members[key]
        end
        out << "\n" << indent(frame[:depth]) << "}"
      end

      def indent(level)
        INDENT * level
      end

      def raise_syntax(message = "not strict JSON")
        raise Canon::ValidationError.new(message, format: :json)
      end

      def check_trailing_content
        return if next_nonspace_byte.nil?

        raise_syntax("trailing content after JSON value")
      end

      # --- io cursor ---

      # Read the next chunk and drop the consumed buffer prefix. Returns
      # nil at end of input, the stream itself otherwise.
      def fill
        return nil if @eof

        chunk = @io.read(@chunk_size)
        if chunk.nil?
          @eof = true
          return nil
        end
        if @position.positive?
          @buffer = @buffer.byteslice(@position..) || +"".b
          @position = 0
        end
        @buffer << chunk.b unless chunk.empty?
        self
      end

      def next_nonspace_byte
        loop do
          found = @buffer.index(NON_WHITESPACE, @position)
          if found
            @position = found
            return @buffer.getbyte(found)
          end
          @position = @buffer.bytesize
          return nil unless fill
        end
      end

      def peek_byte
        if @position < @buffer.bytesize
          @buffer.getbyte(@position)
        elsif @eof || !fill || @position >= @buffer.bytesize
          nil
        else
          @buffer.getbyte(@position)
        end
      end

      def consume_byte
        @position += 1
      end

      def take_byte
        byte = peek_byte
        @position += 1 if byte
        byte
      end

      # --- tokens ---

      def read_token
        start = @position
        loop do
          found = @buffer.index(TOKEN_DELIMITER, start)
          return slice_token(start, found) if found
          return slice_token(start, @buffer.bytesize) if @eof

          chunk = @io.read(@chunk_size)
          if chunk.nil?
            @eof = true
            next
          end
          start = compact_to(start)
          @buffer << chunk.b unless chunk.empty?
        end
      end

      def slice_token(start, finish)
        token = @buffer.byteslice(start, finish - start)
        @position = finish
        token
      end

      def compact_to(start)
        return start unless start.positive?

        @buffer = @buffer.byteslice(start..) || +"".b
        @position = 0
        0
      end

      def read_scalar(target, byte)
        token = read_token
        literal = LITERALS[byte]
        if literal
          raise_syntax unless token == literal

          target << literal
        else
          target << canonical_number(token)
        end
      end

      def canonical_number(token)
        raise_syntax unless NUMBER_PATTERN.match?(token)

        if token.include?(".") || token.include?("e") || token.include?("E")
          value = Float(token)
          unless value.finite?
            raise Canon::ValidationError.new(
              "JSON cannot represent #{value}: number out of range",
              format: :json,
            )
          end
          format_float(value)
        else
          token.to_i.to_s
        end
      end

      # yeptris' canonical float spelling: shortest round-trip digits;
      # fixed notation for scientific exponents -9..14 (integral values
      # keep a ".0"), exponential with an unpadded signed exponent
      # outside; mantissa drops ".0" in exponential form.
      def format_float(value)
        return value.to_s if value.zero?

        sign = value.negative? ? "-" : ""
        match = /\A(\d+)(?:\.(\d+))?(?:e([+-]?\d+))?\z/.match(value.abs.to_s)
        int_part = match[1]
        frac_part = match[2] || ""
        exponent = match[3] ? match[3].to_i : 0
        digits = int_part + frac_part
        first = digits.index(/[1-9]/)
        digits = digits[first..].sub(/0+\z/, "")
        e = (int_part.length - 1) - first + exponent
        sign + format_digits(digits, e)
      end

      def format_digits(digits, exponent)
        return exponential(digits, exponent) if exponent >= 15 || exponent <= -10

        return "0.#{'0' * (-exponent - 1)}#{digits}" if exponent.negative?

        if digits.length <= exponent + 1
          return "#{digits}#{'0' * (exponent + 1 - digits.length)}.0"
        end

        "#{digits[0..exponent]}.#{digits[(exponent + 1)..]}"
      end

      def exponential(digits, exponent)
        mantissa = digits.length == 1 ? digits : "#{digits[0]}.#{digits[1..]}"
        separator = exponent.positive? ? "+" : "-"
        "#{mantissa}e#{separator}#{exponent.abs}"
      end

      # --- strings ---

      def read_object_key(frame)
        next_nonspace_byte
        raise_syntax("expected string key in object") unless peek_byte == 0x22

        key = +""
        scan_string(key, true)
        frame[:key] = key
        next_nonspace_byte
        raise_syntax("expected ':' after object key") unless peek_byte == 0x3A

        consume_byte
      end

      # Scan a JSON string token. `decoded: true` appends the decoded
      # text (keys); `decoded: false` appends the canonical escaped
      # body (values, streaming into their target).
      def scan_string(out, decoded)
        consume_byte # opening quote
        tail = EMPTY_BINARY
        high = nil
        loop do
          found = @buffer.index(STRING_SPECIAL, @position)
          if found.nil?
            tail = flush_string_tail(tail, out)
            raise_syntax("unterminated string") unless fill

            next
          end
          if found > @position
            chunk = @buffer.byteslice(@position, found - @position)
            @position = found
            tail = emit_raw_chunk(chunk, tail, out)
          end
          byte = @buffer.getbyte(@position)
          @position += 1
          return finish_string(tail, high, out) if byte == 0x22

          escape = take_byte
          raise_syntax("unterminated string") if escape.nil?

          high = handle_escape(escape, high, out, decoded)
        end
      end

      def flush_string_tail(tail, out)
        return tail if @position >= @buffer.bytesize

        chunk = @buffer.byteslice(@position, @buffer.bytesize - @position)
        @position = @buffer.bytesize
        emit_raw_chunk(chunk, tail, out)
      end

      def finish_string(tail, high, out)
        raise_syntax("invalid UTF-8 in string") unless tail.empty?
        raise_syntax("unpaired surrogate in string") if high

        out
      end

      def emit_raw_chunk(chunk, tail, out)
        data = tail.empty? ? chunk : tail + chunk
        data.force_encoding(Encoding::UTF_8)
        return emit_complete(data, out) if data.valid_encoding?

        if data.bytesize <= 3 && incomplete_utf8_prefix?(data)
          return data.dup.force_encoding(Encoding::BINARY)
        end

        split_incomplete_tail(data, out)
      end

      def emit_complete(data, out)
        raise_syntax if CONTROLS.match?(data)

        out << data
        EMPTY_BINARY
      end

      def split_incomplete_tail(data, out)
        (1..3).each do |cut|
          next if data.bytesize <= cut

          prefix = data.byteslice(0, data.bytesize - cut)
          next unless prefix.valid_encoding?

          remainder = data.byteslice(data.bytesize - cut, cut)
          return emit_split(prefix, remainder, out) if
            incomplete_utf8_prefix?(remainder)
        end
        raise_syntax("invalid UTF-8 in string")
      end

      def emit_split(prefix, remainder, out)
        raise_syntax if CONTROLS.match?(prefix)

        out << prefix
        remainder.force_encoding(Encoding::BINARY)
      end

      def incomplete_utf8_prefix?(bytes)
        expected = utf8_sequence_length(bytes.getbyte(0))
        return false if expected.nil? || bytes.bytesize >= expected

        bytes.each_byte.with_index.all? do |byte, index|
          index.zero? || byte.between?(0x80, 0xBF)
        end
      end

      def utf8_sequence_length(first)
        return 2 if first.between?(0xC2, 0xDF)
        return 3 if first.between?(0xE0, 0xEF)
        return 4 if first.between?(0xF0, 0xF4)

        nil
      end

      def handle_escape(escape, high, out, decoded)
        return handle_unicode_escape(high, out, decoded) if escape == 0x75

        raise_syntax("unpaired surrogate in string") if high

        codepoint = SHORT_ESCAPES[escape]
        raise_syntax if codepoint.nil?

        emit_codepoint(codepoint, out, decoded)
        nil
      end

      def handle_unicode_escape(high, out, decoded)
        codepoint = read_hex4
        return combine_surrogates(high, codepoint, out, decoded) if high
        return codepoint if codepoint.between?(0xD800, 0xDBFF)

        if codepoint.between?(0xDC00, 0xDFFF)
          raise_syntax("unpaired surrogate in string")
        end

        emit_codepoint(codepoint, out, decoded)
        nil
      end

      def combine_surrogates(high, low, out, decoded)
        unless low.between?(0xDC00, 0xDFFF)
          raise_syntax("unpaired surrogate in string")
        end

        codepoint = 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
        emit_codepoint(codepoint, out, decoded)
        nil
      end

      def read_hex4
        value = 0
        4.times do
          byte = take_byte
          digit = byte && HEX_DIGITS[byte]
          raise_syntax if digit.nil?

          value = (value << 4) | digit
        end
        value
      end

      def emit_codepoint(codepoint, out, decoded)
        char = codepoint.chr(Encoding::UTF_8)
        if decoded
          out << char
        else
          escaped = Canon::Json::JCS.escape_string(char)
          out << escaped.byteslice(1, escaped.bytesize - 2)
        end
      end
    end
  end
end
