# frozen_string_literal: true

module Canon
  module Cbor
    # One difference between two CBOR documents.
    class Difference
      # @return [String] path to the differing item: "" for the root, /0
      #   for array index 0, /key for a text map key (RFC 6901 escaping),
      #   and /<diagnostic> for a map key of any other type
      attr_reader :path

      # @return [Symbol] :missing_node (present only in the first
      #   document), :extra_node (present only in the second),
      #   :type_mismatch (different CBOR data-model types) or
      #   :value_mismatch (same type, different value)
      attr_reader :kind

      # @return [String] human-readable explanation
      attr_reader :message

      # @return [String, nil] diagnostic notation of the item in the first
      #   document, when present
      attr_reader :value_a

      # @return [String, nil] diagnostic notation of the item in the
      #   second document, when present
      attr_reader :value_b

      def initialize(path:, kind:, message:, value_a: nil, value_b: nil)
        @path = path.to_s.dup.freeze
        @kind = kind
        @message = message.to_s.dup.freeze
        @value_a = value_a && value_a.to_s.dup.freeze
        @value_b = value_b && value_b.to_s.dup.freeze
        freeze
      end
    end

    # Result of comparing two CBOR documents over the data model.
    class DiffResult
      # @return [Array<Difference>] differences, in deterministic document
      #   order
      attr_reader :differences

      def initialize(differences)
        @differences = differences.dup.freeze
        freeze
      end

      # @return [Boolean] true when the two documents have the same
      #   canonical form
      def equivalent?
        differences.empty?
      end
    end

    # Data-model comparison and structured diff for CBOR documents.
    module Comparison
      module_function

      # True when two CBOR documents have the same canonical form.
      #
      # @param first [String] the first CBOR document
      # @param second [String] the second CBOR document
      # @return [Boolean]
      def equivalent?(first, second)
        Cbor.canonical_form(first) == Cbor.canonical_form(second)
      end

      # Compares two CBOR documents over the data model: maps compare
      # order-insensitively by canonical key, all NaNs are equal, -0.0 and
      # +0.0 are distinct, integers and floats are different types.
      #
      # @param first [String] the first CBOR document
      # @param second [String] the second CBOR document
      # @return [DiffResult]
      def diff(first, second)
        differences = []
        compare_values(Cbor.parse(first), Cbor.parse(second), "", differences)
        DiffResult.new(differences)
      end

      def compare_values(left, right, path, out)
        return if left == right

        if left.type_name == right.type_name
          compare_same_type(left, right, path, out)
        else
          out << Difference.new(
            path: path,
            kind: :type_mismatch,
            message: "type mismatch: #{left.type_name} vs #{right.type_name}",
            value_a: left.to_s,
            value_b: right.to_s,
          )
        end
      end

      def compare_same_type(left, right, path, out)
        case left
        when UnsignedValue then push_value_mismatch(left, right, path, "unsigned integers differ", out)
        when NegativeValue then push_value_mismatch(left, right, path, "negative integers differ", out)
        when BytesValue then push_value_mismatch(left, right, path, "byte strings differ", out)
        when TextValue then push_value_mismatch(left, right, path, "text strings differ", out)
        when FloatValue then push_value_mismatch(left, right, path, "floating-point values differ", out)
        when SimpleValue then push_value_mismatch(left, right, path, "simple values differ", out)
        when BoolValue then push_value_mismatch(left, right, path, "boolean values differ", out)
        when NullValue, UndefinedValue then nil
        when TagValue then compare_tags(left, right, path, out)
        when ArrayValue then compare_arrays(left, right, path, out)
        when MapValue then compare_maps(left, right, path, out)
        else push_value_mismatch(left, right, path, "values differ", out)
        end
      end

      def compare_tags(left, right, path, out)
        if left.tag == right.tag
          compare_values(left.content, right.content, path, out)
        else
          push_value_mismatch(left, right, path, "tag numbers differ: #{left.tag} vs #{right.tag}", out)
        end
      end

      def compare_arrays(left, right, path, out)
        length = [left.items.length, right.items.length].max
        length.times do |index|
          child = "#{path}/#{index}"
          x = left.items[index]
          y = right.items[index]
          if x && y
            compare_values(x, y, child, out)
          elsif x
            out << Difference.new(
              path: child, kind: :missing_node,
              message: "item present only in the first document",
              value_a: x.to_s, value_b: nil
            )
          elsif y
            out << Difference.new(
              path: child, kind: :extra_node,
              message: "item present only in the second document",
              value_a: nil, value_b: y.to_s
            )
          end
        end
      end

      def compare_maps(left, right, path, out)
        left_map = left.keyed_entries
        right_map = right.keyed_entries
        if left_map.nil? || right_map.nil?
          push_value_mismatch(left, right, path, "maps differ", out)
          return
        end

        left_map.each do |key_bytes, (key, value)|
          child = map_child_path(path, key)
          pair = right_map[key_bytes]
          if pair
            compare_values(value, pair[1], child, out)
          else
            out << Difference.new(
              path: child, kind: :missing_node,
              message: "map key #{key} present only in the first document",
              value_a: value.to_s, value_b: nil
            )
          end
        end
        right_map.each do |key_bytes, (key, value)|
          next if left_map.key?(key_bytes)

          out << Difference.new(
            path: map_child_path(path, key), kind: :extra_node,
            message: "map key #{key} present only in the second document",
            value_a: nil, value_b: value.to_s
          )
        end
      end

      def push_value_mismatch(left, right, path, message, out)
        out << Difference.new(
          path: path, kind: :value_mismatch, message: message,
          value_a: left.to_s, value_b: right.to_s
        )
      end

      def map_child_path(path, key)
        case key
        when TextValue
          escaped = key.text.gsub("~", "~0").gsub("/", "~1")
          "#{path}/#{escaped}"
        else
          "#{path}/#{key}"
        end
      end
    end
  end
end
