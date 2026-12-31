# frozen_string_literal: true

module Canon
  module Cbor
    # Base class for decoded CBOR data items (RFC 8949 Section 3).
    #
    # Each variant is an immutable value object: decoded byte and text
    # strings are frozen, and arrays, map entries and pairs are frozen.
    # Values compare by their canonical data-model semantics: map key
    # order is insignificant, all NaNs are equal, `-0.0` and `+0.0` are
    # distinct, and integers and floating-point numbers are different
    # types.
    #
    # Construct values through the {Value} factories (or the variant
    # classes directly):
    #
    #   Value.unsigned(1)                  # unsigned integer 1
    #   Value.negative(1)                  # negative integer -2
    #   Value.bytes("\x01\x02".b)          # byte string
    #   Value.text("a")                    # text string
    #   Value.array([Value.unsigned(1)])   # array
    #   Value.map([[k, v]])                # map of [key, value] pairs
    #   Value.tag(1, inner)                # tagged item
    #   Value.boolean(true)                # false / true
    #   Value.null                         # null
    #   Value.undefined                    # undefined
    #   Value.simple(16)                   # simple value
    #   Value.float(1.0)                   # floating-point number
    class Value
      class << self
        # @param argument [Integer] an integer in 0..2^64-1
        # @return [UnsignedValue]
        def unsigned(argument)
          UnsignedValue.new(argument)
        end

        # @param argument [Integer] the RFC 8949 argument in 0..2^64-1
        #   (the integer is -1 - argument)
        # @return [NegativeValue]
        def negative(argument)
          NegativeValue.new(argument)
        end

        # @param bytes [String] arbitrary bytes
        # @return [BytesValue]
        def bytes(bytes)
          BytesValue.new(bytes)
        end

        # @param text [String] a valid UTF-8 string
        # @return [TextValue]
        def text(text)
          TextValue.new(text)
        end

        # @param items [Array<Value>] the array items
        # @return [ArrayValue]
        def array(items)
          ArrayValue.new(items)
        end

        # @param entries [Array<Array(Value, Value)>] the [key, value] pairs
        # @return [MapValue]
        def map(entries)
          MapValue.new(entries)
        end

        # @param tag [Integer] a tag number in 0..2^64-1
        # @param content [Value] the tagged item
        # @return [TagValue]
        def tag(tag, content)
          TagValue.new(tag, content)
        end

        # @param value [Boolean] false or true
        # @return [BoolValue]
        def boolean(value)
          BoolValue.new(value)
        end

        # @return [NullValue]
        def null
          NullValue.new
        end

        # @return [UndefinedValue]
        def undefined
          UndefinedValue.new
        end

        # @param value [Integer] a simple value in 0..255 (24..=31 is
        #   reserved and refused by the encoder)
        # @return [SimpleValue]
        def simple(value)
          SimpleValue.new(value)
        end

        # @param value [Float] an IEEE 754 binary64 value
        # @return [FloatValue]
        def float(value)
          FloatValue.new(value)
        end
      end

      # The CBOR data-model type name used in diff messages.
      #
      # @return [String]
      def type_name
        raise NotImplementedError, "#{self.class} must implement #type_name"
      end

      # RFC 8949 Section 8 diagnostic notation.
      #
      # @return [String]
      def to_s
        raise NotImplementedError, "#{self.class} must implement #to_s"
      end

      # Semantic data-model equality. Subclasses inherit this structural
      # comparison over {#state}; {MapValue} and {FloatValue} override it
      # for map key order and NaN/signed-zero semantics.
      #
      # @param other [Object]
      # @return [Boolean]
      def ==(other)
        other.is_a?(self.class) && state == other.state
      end
      alias eql? ==

      def hash
        [self.class, state].hash
      end

      protected

      # The equality state of the value (the subclass's public fields).
      def state
        raise NotImplementedError, "#{self.class} must implement #state"
      end
    end

    # Major type 0: unsigned integer (arg in 0..2^64-1).
    class UnsignedValue < Value
      attr_reader :argument

      def initialize(argument)
        super()
        unless argument.is_a?(Integer) && argument >= 0 && argument <= UINT64_MAX
          raise ArgumentError,
                "unsigned CBOR argument must be an Integer in 0..2^64-1, " \
                "got #{argument.inspect}"
        end

        @argument = argument
        freeze
      end

      def type_name
        "unsigned integer"
      end

      def to_s
        argument.to_s
      end

      protected

      def state
        argument
      end
    end

    # Major type 1: negative integer `-1 - argument` (argument in
    # 0..2^64-1; argument 2^64-1 is -18446744073709551616).
    class NegativeValue < Value
      attr_reader :argument

      def initialize(argument)
        super()
        unless argument.is_a?(Integer) && argument >= 0 && argument <= UINT64_MAX
          raise ArgumentError,
                "negative CBOR argument must be an Integer in 0..2^64-1, " \
                "got #{argument.inspect}"
        end

        @argument = argument
        freeze
      end

      def type_name
        "negative integer"
      end

      def to_s
        (-1 - argument).to_s
      end

      protected

      def state
        argument
      end
    end

    # Major type 2: byte string (arbitrary bytes, ASCII-8BIT when
    # decoded).
    class BytesValue < Value
      attr_reader :bytes

      def initialize(bytes)
        super()
        raise ArgumentError, "byte string must be a String, got #{bytes.class}" unless bytes.is_a?(String)

        @bytes = bytes.b.freeze
        freeze
      end

      def type_name
        "byte string"
      end

      def to_s
        "h'#{bytes.unpack1('H*')}'"
      end

      protected

      def state
        bytes
      end
    end

    # Major type 3: text string (always valid UTF-8).
    class TextValue < Value
      ESCAPES = {
        "\"" => "\\\"",
        "\\" => "\\\\",
        "\n" => "\\n",
        "\r" => "\\r",
        "\t" => "\\t",
      }.freeze

      attr_reader :text

      def initialize(text)
        super()
        raise ArgumentError, "text string must be a String, got #{text.class}" unless text.is_a?(String)

        utf8 = utf8_text(text)
        raise ArgumentError, "text string must be valid UTF-8" unless utf8.valid_encoding?

        @text = utf8.freeze
        freeze
      end

      def type_name
        "text string"
      end

      def to_s
        escaped = +'"'
        text.each_char { |char| escaped << escape_char(char) }
        escaped << '"'
      end

      protected

      def state
        text
      end

      private

      def utf8_text(text)
        case text.encoding
        when Encoding::UTF_8
          text.dup
        when Encoding::BINARY, Encoding::US_ASCII
          text.dup.force_encoding(Encoding::UTF_8)
        else
          text.encode(Encoding::UTF_8)
        end
      rescue Encoding::InvalidByteSequenceError, Encoding::UndefinedConversionError
        raise ArgumentError, "text string must be valid UTF-8"
      end

      def escape_char(char)
        ESCAPES.fetch(char) do
          char.ord < 0x20 ? format("\\u%04x", char.ord) : char
        end
      end
    end

    # Major type 4: array (ordered items).
    class ArrayValue < Value
      attr_reader :items

      def initialize(items)
        super()
        raise ArgumentError, "CBOR array items must be an Array, got #{items.class}" unless items.is_a?(Array)
        unless items.all?(Value)
          raise ArgumentError, "CBOR array items must be Canon::Cbor::Value objects"
        end

        @items = items.dup.freeze
        freeze
      end

      def type_name
        "array"
      end

      def to_s
        "[#{items.join(', ')}]"
      end

      protected

      def state
        items
      end
    end

    # Major type 5: map, as source-ordered [key, value] entries. Map
    # equality and hashing are key-order-insensitive (by the
    # deterministic encoding of each key).
    class MapValue < Value
      attr_reader :entries

      def initialize(entries)
        super()
        raise ArgumentError, "CBOR map entries must be an Array, got #{entries.class}" unless entries.is_a?(Array)

        normalized = entries.map do |entry|
          unless entry.is_a?(Array) && entry.length == 2 &&
              entry[0].is_a?(Value) && entry[1].is_a?(Value)
            raise ArgumentError,
                  "CBOR map entry must be a [key, value] pair of Canon::Cbor::Value objects"
          end

          entry.dup.freeze
        end
        @entries = normalized.freeze
        freeze
      end

      def type_name
        "map"
      end

      def to_s
        pairs = entries.map { |key, value| "#{key}: #{value}" }
        "{#{pairs.join(', ')}}"
      end

      # The map entries keyed by the deterministic encoding of each key,
      # in bytewise-lexicographic key order. Returns nil when a key
      # cannot be deterministically encoded.
      #
      # @return [Hash<String, Array(Value, Value)>, nil]
      def keyed_entries
        keyed = {}
        entries.each do |key, value|
          keyed[Encoder.encode_deterministic(key)] = [key, value]
        rescue Canon::Error
          return nil
        end
        keyed.sort_by { |key_bytes, _| key_bytes }.to_h
      end

      def ==(other)
        return true if equal?(other)
        return false unless other.is_a?(MapValue)

        left = keyed_entries
        right = other.keyed_entries
        if left && right
          keyed_equal?(left, right)
        else
          structural_equal?(other)
        end
      end
      alias eql? ==

      def hash
        keyed = keyed_entries
        if keyed
          [self.class, keyed.map { |_, (key, value)| [key, value] }].hash
        else
          [self.class, entries.map { |key, value| [key, value].hash }.sort].hash
        end
      end

      private

      def keyed_equal?(left, right)
        left.length == right.length &&
          left.all? do |key_bytes, (_, value)|
            pair = right[key_bytes]
            pair && value == pair[1]
          end
      end

      # Fallback equality for hand-built maps with unencodable keys
      # (reserved simple values, duplicate keys) — mirrors canon-rs
      # structural_eq.
      def structural_equal?(other)
        entries.length == other.entries.length &&
          entries.all? do |key, value|
            other.entries.any? do |other_key, other_value|
              key == other_key && value == other_value
            end
          end
      end
    end

    # Major type 6: tagged item (tag number in 0..2^64-1, content).
    class TagValue < Value
      attr_reader :tag, :content

      def initialize(tag, content)
        super()
        unless tag.is_a?(Integer) && tag >= 0 && tag <= UINT64_MAX
          raise ArgumentError,
                "CBOR tag number must be an Integer in 0..2^64-1, " \
                "got #{tag.inspect}"
        end
        raise ArgumentError, "CBOR tag content must be a Canon::Cbor::Value" unless content.is_a?(Value)

        @tag = tag
        @content = content
        freeze
      end

      def type_name
        "tag"
      end

      def to_s
        "#{tag}(#{content})"
      end

      protected

      def state
        [tag, content]
      end
    end

    # Major type 7, simple value 20 / 21: false / true.
    class BoolValue < Value
      attr_reader :value

      def initialize(value)
        super()
        unless value.equal?(true) || value.equal?(false)
          raise ArgumentError, "CBOR boolean must be true or false, got #{value.inspect}"
        end

        @value = value
        freeze
      end

      def type_name
        "boolean"
      end

      def to_s
        value.to_s
      end

      protected

      def state
        value
      end
    end

    # Major type 7, simple value 22: null.
    class NullValue < Value
      def type_name
        "null"
      end

      def to_s
        "null"
      end

      protected

      def state
        nil
      end
    end

    # Major type 7, simple value 23: undefined.
    class UndefinedValue < Value
      def type_name
        "undefined"
      end

      def to_s
        "undefined"
      end

      protected

      def state
        nil
      end
    end

    # Major type 7: any other simple value (0..=19 or 32..=255).
    class SimpleValue < Value
      attr_reader :value

      def initialize(value)
        super()
        unless value.is_a?(Integer) && value >= 0 && value <= 255
          raise ArgumentError, "CBOR simple value must be an Integer in 0..255, got #{value.inspect}"
        end

        @value = value
        freeze
      end

      def type_name
        "simple value"
      end

      def to_s
        "simple(#{value})"
      end

      protected

      def state
        value
      end
    end

    # Major type 7: IEEE 754 floating-point number (binary16, binary32
    # and binary64 decode to one binary64 Float; the deterministic
    # encoder re-selects the shortest exact representation).
    class FloatValue < Value
      attr_reader :value

      class << self
        # NaN equals NaN; other floats compare by bits so -0.0 != +0.0.
        #
        # @param first [Float]
        # @param second [Float]
        # @return [Boolean]
        def same_value?(first, second)
          (first.nan? && second.nan?) || double_bits(first) == double_bits(second)
        end

        # The IEEE 754 binary64 bit pattern of +value+.
        #
        # @param value [Float]
        # @return [Integer]
        def double_bits(value)
          [value].pack("G").unpack1("Q>")
        end
      end

      def initialize(value)
        super()
        raise ArgumentError, "CBOR float value must be a Float, got #{value.class}" unless value.is_a?(Float)

        @value = value
        freeze
      end

      def type_name
        "floating-point number"
      end

      def to_s
        if value.nan?
          "NaN"
        elsif value.infinite?
          value.positive? ? "Infinity" : "-Infinity"
        else
          value.to_s
        end
      end

      def ==(other)
        other.is_a?(FloatValue) && self.class.same_value?(value, other.value)
      end
      alias eql? ==

      def hash
        [self.class, value.nan? ? :nan : self.class.double_bits(value)].hash
      end
    end
  end
end
