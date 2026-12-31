# frozen_string_literal: true

module Canon
  module Toml
    # One difference between two TOML documents, over the parsed data
    # model. The shape mirrors canon-rs's TOML diff (`ComparisonResult`
    # with `Difference` entries): the `kind` is the generic canon diff
    # code, the `path` is the data-model path (`outer.inner`,
    # `items[1]`, `(key order)`), and `value_a` / `value_b` are the
    # canonical TOML spellings of the values on each side.
    class Difference
      # @return [String] path to the difference
      attr_reader :path

      # @return [Symbol] :missing_hash_key, :unequal_hash_key_order,
      #   :unequal_array_lengths, :unequal_types or :unequal_primitives
      attr_reader :kind

      # @return [String] human-readable explanation
      attr_reader :message

      # @return [String, nil] canonical TOML spelling of the value in
      #   the first document, when present
      attr_reader :value_a

      # @return [String, nil] canonical TOML spelling of the value in
      #   the second document, when present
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

    # Result of comparing two TOML documents over the data model.
    class DiffResult
      # @return [Array<Difference>] differences, in deterministic
      #   document order
      attr_reader :differences

      def initialize(differences)
        @differences = differences.dup.freeze
        freeze
      end

      # @return [Boolean] true when the two documents are equivalent
      def equivalent?
        differences.empty?
      end
    end

    # Data-model comparison and structured diff for TOML documents.
    #
    # Tables compare key-order-insensitively (keys by exact string);
    # arrays compare positionally; integers and floats are different
    # types (`1` vs `1.0`); all NaNs are equal and `-0.0` equals `0.0`
    # (both canonicalize to `0.0`); date-times compare structurally by
    # kind and fields (so `Z` and `+00:00` are equal, while an instant
    # expressed in two different offsets is not — the offset is part of
    # the value's canonical spelling).
    module Comparison
      module_function

      # Compares two TOML documents over the data model.
      #
      # @param first [String] the first TOML document
      # @param second [String] the second TOML document
      # @param strict_key_order [Boolean] when true, table key order is
      #   significant at every level
      # @return [DiffResult]
      def diff(first, second, strict_key_order: false)
        diff_trees(Toml.parse(first), Toml.parse(second),
                   strict_key_order: strict_key_order)
      end

      # Compares two parsed TOML value trees (the engine-free half of
      # {.diff}).
      #
      # @param first [Object] the first parsed TOML value tree
      # @param second [Object] the second parsed TOML value tree
      # @param strict_key_order [Boolean] when true, table key order is
      #   significant at every level
      # @return [DiffResult]
      def diff_trees(first, second, strict_key_order: false)
        differences = []
        compare_values(first, second, "", strict_key_order, differences)
        DiffResult.new(differences)
      end

      def compare_values(left, right, path, strict, out)
        unless same_type?(left, right)
          out << Difference.new(
            path: path,
            kind: :unequal_types,
            message: "types differ: #{type_name(left)} vs #{type_name(right)}",
            value_a: Emitter.value_text(left),
            value_b: Emitter.value_text(right),
          )
          return false
        end

        case left
        when Hash then compare_tables(left, right, path, strict, out)
        when Array then compare_arrays(left, right, path, strict, out)
        when Float
          equal = left.nan? ? right.nan? : left == right
          record_primitive_difference(left, right, path, out) unless equal
          equal
        else
          equal = left == right
          record_primitive_difference(left, right, path, out) unless equal
          equal
        end
      end

      def compare_tables(left, right, path, strict, out)
        keys_a = left.keys
        keys_b = right.keys
        if strict
          if keys_a != keys_b && keys_a.sort == keys_b.sort
            order_path = path.empty? ? "(key order)" : "#{path}.(key order)"
            out << Difference.new(
              path: order_path,
              kind: :unequal_hash_key_order,
              message: "hash key order differs: #{keys_a.join(',')} vs #{keys_b.join(',')}",
              value_a: Emitter.value_text(keys_a),
              value_b: Emitter.value_text(keys_b),
            )
            return false
          end
        else
          keys_a = keys_a.sort
          keys_b = keys_b.sort
        end

        missing_in_second = keys_a.reject { |key| keys_b.include?(key) }
        missing_in_first = keys_b.reject { |key| keys_a.include?(key) }
        missing_in_second.each do |key|
          out << Difference.new(
            path: child_path(path, key),
            kind: :missing_hash_key,
            message: "missing hash key: #{key}",
            value_a: Emitter.value_text(left[key]),
          )
        end
        missing_in_first.each do |key|
          out << Difference.new(
            path: child_path(path, key),
            kind: :missing_hash_key,
            message: "missing hash key: #{key}",
            value_b: Emitter.value_text(right[key]),
          )
        end

        all_equivalent = true
        common_keys = keys_a.select { |key| keys_b.include?(key) }
        common_keys.each do |key|
          value_a = left[key]
          value_b = right[key]
          next if deep_equal?(value_a, value_b)

          unless compare_values(value_a, value_b, child_path(path, key), strict, out)
            all_equivalent = false
          end
        end
        return false unless missing_in_second.empty? && missing_in_first.empty?

        all_equivalent
      end

      def compare_arrays(left, right, path, strict, out)
        if left.length != right.length
          out << Difference.new(
            path: path,
            kind: :unequal_array_lengths,
            message: "array lengths differ: #{left.length} vs #{right.length}",
            value_a: Emitter.value_text(left),
            value_b: Emitter.value_text(right),
          )
          return false
        end

        all_equivalent = true
        left.each_index do |index|
          value_a = left[index]
          value_b = right[index]
          next if deep_equal?(value_a, value_b)

          unless compare_values(value_a, value_b, "#{path}[#{index}]", strict, out)
            all_equivalent = false
          end
        end
        all_equivalent
      end

      def record_primitive_difference(left, right, path, out)
        out << Difference.new(
          path: path,
          kind: :unequal_primitives,
          message: "primitives differ: #{Emitter.value_text(left)} vs #{Emitter.value_text(right)}",
          value_a: Emitter.value_text(left),
          value_b: Emitter.value_text(right),
        )
        nil
      end

      def child_path(path, key)
        path.empty? ? key.to_s : "#{path}.#{key}"
      end

      # Value equality over the data model: tables unordered with exact
      # String keys, arrays positional, integers and floats distinct
      # types, NaNs equal, -0.0 equal to 0.0, date-times structural.
      def ruby_eq?(left, right)
        case left
        when Hash
          right.is_a?(Hash) && left.size == right.size &&
            left.all? { |key, value| right.key?(key) && ruby_eq?(value, right[key]) }
        when Array
          right.is_a?(Array) && left.size == right.size &&
            left.each_index.all? { |index| ruby_eq?(left[index], right[index]) }
        when Float
          right.is_a?(Float) && (left.nan? ? right.nan? : left == right)
        when Integer
          right.is_a?(Integer) && left == right
        when String
          right.is_a?(String) && left == right
        when true
          right.equal?(true)
        when false
          right.equal?(false)
        when Datetime
          right.is_a?(Datetime) && left == right
        else
          false
        end
      end

      # Ruby value equality plus identical table key order at this
      # level.
      def deep_equal?(left, right)
        return false unless ruby_eq?(left, right)

        if left.is_a?(Hash) && right.is_a?(Hash)
          left.keys == right.keys
        else
          true
        end
      end

      def same_type?(left, right)
        type_name(left) == type_name(right)
      end

      def type_name(value)
        case value
        when Hash then "table"
        when Array then "array"
        when String then "string"
        when Integer then "integer"
        when Float then "float"
        when true, false then "boolean"
        when Datetime
          case value.kind
          when :offset then "offset datetime"
          when :local then "local datetime"
          when :date then "date"
          when :time then "time"
          else "datetime"
          end
        else value.class.name
        end
      end
    end
  end
end
