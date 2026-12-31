# frozen_string_literal: true

module Canon
  module Comparison
    # Ruby Object Comparison Utilities
    #
    # Provides public comparison methods for Ruby objects (Hash, Array, primitives).
    # This module extracts shared comparison logic that was previously
    # accessed via send() from YamlComparator.
    module RubyObjectComparator
      # Compare Ruby objects (Hash, Array, primitives) for JSON/YAML
      #
      # @param obj1 [Object] First object
      # @param obj2 [Object] Second object
      # @param opts [Hash] Comparison options
      # @param differences [Array] Array to append differences to
      # @param path [String] Current path in the object structure
      # @return [Symbol] Comparison result constant
      def self.compare_objects(obj1, obj2, opts, differences, path)
        # Opt-in depth rules (Unicode normalization, numeric tolerance,
        # semantic type equivalence) run before the type-mismatch check:
        # integers and floats are different Ruby classes but may compare
        # numerically equivalent.
        match_opts = opts[:match_opts]
        if match_opts &&
            MatchOptions::ValueRules.depth_options_active?(match_opts)
          scalar = MatchOptions::ValueRules.scalar_equivalence(
            obj1, obj2, match_opts
          )
          case scalar
          when :equivalent
            return Comparison::EQUIVALENT
          when :different
            add_difference(path, obj1, obj2, Comparison::UNEQUAL_PRIMITIVES,
                           opts, differences)
            return Comparison::UNEQUAL_PRIMITIVES
          end
        end

        # Check for type mismatch
        unless obj1.instance_of?(obj2.class)
          add_difference(path, obj1, obj2, Comparison::UNEQUAL_TYPES,
                         opts, differences)
          return Comparison::UNEQUAL_TYPES
        end

        # FAST PATH: deep-equal objects in identical key order — every
        # nested comparison is trivially equivalent and no key-order
        # difference exists (strict key_order compares insertion
        # order, which keys == keys preserves). Most object pairs in
        # similar documents hit this and skip the path-building walk.
        return Comparison::EQUIVALENT if deep_equal?(obj1, obj2)

        case obj1
        when Hash
          compare_hashes(obj1, obj2, opts, differences, path)
        when Array
          compare_arrays(obj1, obj2, opts, differences, path)
        when NilClass, TrueClass, FalseClass, Numeric, String, Symbol
          compare_primitives(obj1, obj2, opts, differences, path)
        else
          # Fallback to equality comparison
          if obj1 == obj2
            Comparison::EQUIVALENT
          else
            add_difference(path, obj1, obj2,
                           Comparison::UNEQUAL_PRIMITIVES, opts,
                           differences)
            Comparison::UNEQUAL_PRIMITIVES
          end
        end
      end

      # Compare two hashes
      #
      # @param hash1 [Hash] First hash
      # @param hash2 [Hash] Second hash
      # @param opts [Hash] Comparison options
      # @param differences [Array] Array to append differences to
      # @param path [String] Current path in the object structure
      # @return [Symbol] Comparison result constant
      def self.compare_hashes(hash1, hash2, opts, differences, path)
        keys1 = hash1.keys
        keys2 = hash2.keys

        # Sort keys if order should be ignored (based on match options)
        match_opts = opts[:match_opts]
        if match_opts && match_opts[:key_order] != :strict
          # Identical key arrays: one sort replaces two (the sorted
          # forms are trivially equal, and the set algebra below
          # degenerates — missing/extra empty, common = the sorted
          # keys themselves).
          if keys1 == keys2
            keys1 = keys2 = keys1.sort_by(&:to_s)
          else
            keys1 = keys1.sort_by(&:to_s)
            keys2 = keys2.sort_by(&:to_s)
          end
        elsif match_opts && match_opts[:key_order] == :strict
          # Strict mode: key order matters
          # Check if keys are in same order
          # Keys are different or in different order
          # First check if it's just ordering (same keys, different order)
          if (keys1 != keys2) && (keys1.sort_by(&:to_s) == keys2.sort_by(&:to_s))
            # Same keys, different order - this is a key_order difference
            key_path = path.empty? ? "(key order)" : "#{path}.(key order)"
            add_difference(key_path, keys1, keys2,
                           Comparison::UNEQUAL_HASH_KEY_ORDER, opts, differences)
            return Comparison::UNEQUAL_HASH_KEY_ORDER
          end
        end

        # Check for missing keys
        missing_in_second = keys1 == keys2 ? EMPTY_KEYS : keys1 - keys2
        missing_in_first = keys1 == keys2 ? EMPTY_KEYS : keys2 - keys1

        missing_in_second.each do |key|
          key_path = path.empty? ? key.to_s : "#{path}.#{key}"
          add_difference(key_path, hash1[key], nil,
                         Comparison::MISSING_HASH_KEY, opts, differences)
        end

        missing_in_first.each do |key|
          key_path = path.empty? ? key.to_s : "#{path}.#{key}"
          add_difference(key_path, nil, hash2[key],
                         Comparison::MISSING_HASH_KEY, opts, differences)
        end

        has_missing_keys = !missing_in_first.empty? || !missing_in_second.empty?

        # Compare common keys. The path string is built lazily: deep-equal
        # pairs (the overwhelming majority in similar documents) answer
        # equivalent without ever needing it.
        common_keys = keys1 == keys2 ? keys1 : keys1 & keys2
        all_equivalent = true
        common_keys.each do |key|
          value1 = hash1[key]
          value2 = hash2[key]
          next if deep_equal?(value1, value2)

          key_path = path.empty? ? key.to_s : "#{path}.#{key}"
          result = compare_objects(value1, value2, opts, differences,
                                   key_path)
          all_equivalent = false unless result == Comparison::EQUIVALENT
        end

        # Return appropriate status
        return Comparison::MISSING_HASH_KEY if has_missing_keys && all_equivalent
        return Comparison::UNEQUAL_HASH_VALUES unless all_equivalent

        has_missing_keys ? Comparison::MISSING_HASH_KEY : Comparison::EQUIVALENT
      end

      # Compare two arrays
      #
      # @param arr1 [Array] First array
      # @param arr2 [Array] Second array
      # @param opts [Hash] Comparison options
      # @param differences [Array] Array to append differences to
      # @param path [String] Current path in the object structure
      # @return [Symbol] Comparison result constant
      def self.compare_arrays(arr1, arr2, opts, differences, path)
        match_by = MatchOptions::MatchBy.spec(opts[:match_opts])
        if match_by&.key?
          return compare_keyed_arrays(arr1, arr2, opts, differences, path,
                                      match_by)
        end

        compare_arrays_positional(arr1, arr2, opts, differences, path)
      end

      # Positional array comparison (the default when match_by is unset or
      # no candidate alignment exists).
      def self.compare_arrays_positional(arr1, arr2, opts, differences, path)
        unless arr1.length == arr2.length
          add_difference(path, arr1, arr2,
                         Comparison::UNEQUAL_ARRAY_LENGTHS, opts,
                         differences)
          return Comparison::UNEQUAL_ARRAY_LENGTHS
        end

        all_equivalent = true
        arr1.each_with_index do |elem1, index|
          elem2 = arr2[index]
          next if deep_equal?(elem1, elem2)

          elem_path = "#{path}[#{index}]"
          result = compare_objects(elem1, elem2, opts, differences,
                                   elem_path)
          all_equivalent = false unless result == Comparison::EQUIVALENT
        end

        all_equivalent ? Comparison::EQUIVALENT : Comparison::UNEQUAL_ARRAY_ELEMENTS
      end

      # Identity-keyed array comparison (match_by active for JSON/YAML):
      # align keyed object items by identity key when both sides carry
      # keyed objects; otherwise align by canonical element equality
      # (LCS-compatible FIFO pairing); positional fallback when neither
      # produces a pair. Out-of-order matched items report moves.
      def self.compare_keyed_arrays(arr1, arr2, opts, differences, path,
                                    match_by)
        left_keys = arr1.map do |item|
          MatchOptions::MatchBy.object_identity(item, match_by)&.first
        end
        right_keys = arr2.map do |item|
          MatchOptions::MatchBy.object_identity(item, match_by)&.first
        end
        keyed_mode = left_keys.any? && right_keys.any?

        pairs = []
        used_left = {}
        used_right = {}
        if keyed_mode
          pairs = KeyedAlignment.pair_by_keys(left_keys, right_keys)
          pairs.each do |left, right|
            used_left[left] = true
            used_right[right] = true
          end
        end
        pair_remaining(arr1, arr2, left_keys, right_keys, keyed_mode,
                       pairs, used_left, used_right)

        if pairs.empty?
          return compare_arrays_positional(arr1, arr2, opts, differences, path)
        end

        pairs.sort_by!(&:first)
        moved = move_indices(pairs, match_by)

        all_equivalent = compare_matched_items(
          pairs, moved, arr1, arr2, opts, differences, path, match_by
        )
        all_equivalent = false unless compare_unmatched_items(
          arr1, arr2, used_left, used_right, opts, differences, path, match_by
        )
        all_equivalent ? Comparison::EQUIVALENT : Comparison::UNEQUAL_ARRAY_ELEMENTS
      end

      # Pair the items not yet matched: canonical-equality pairing first,
      # then positional pairing of whatever remains on both sides. In keyed
      # mode, unmatched keyed items are genuine insert/delete and are never
      # re-paired here.
      def self.pair_remaining(arr1, arr2, left_keys, right_keys, keyed_mode,
                              pairs, used_left, used_right)
        left_candidates = arr1.each_index.select do |index|
          !used_left[index] && !(keyed_mode && !left_keys[index].nil?)
        end
        right_candidates = arr2.each_index.select do |index|
          !used_right[index] && !(keyed_mode && !right_keys[index].nil?)
        end
        return if left_candidates.empty? || right_candidates.empty?

        canonical = KeyedAlignment.pair_by_canonical(
          left_candidates.map { |index| arr1[index] },
          right_candidates.map { |index| arr2[index] },
        )
        canonical_pairs = canonical.map do |left_pos, right_pos|
          [left_candidates[left_pos], right_candidates[right_pos]]
        end
        pair_canonical(canonical_pairs, left_candidates, right_candidates,
                       pairs, used_left, used_right)
      end

      def self.pair_canonical(canonical_pairs, left_candidates,
                              right_candidates, pairs, used_left, used_right)
        leftover_left = left_candidates.dup
        leftover_right = right_candidates.dup
        canonical_pairs.each do |left, right|
          pairs << [left, right]
          used_left[left] = true
          used_right[right] = true
          leftover_left.delete(left)
          leftover_right.delete(right)
        end
        leftover_left.zip(leftover_right).each do |left, right|
          next if left.nil? || right.nil?

          pairs << [left, right]
          used_left[left] = true
          used_right[right] = true
        end
      end

      def self.move_indices(pairs, match_by)
        return [] if match_by.unordered

        KeyedAlignment.moved_pair_indices(pairs)
      end

      def self.compare_matched_items(pairs, moved, arr1, arr2, opts,
                                     differences, path, match_by)
        moved_lookup = {}
        moved.each { |index| moved_lookup[index] = true }

        all_equivalent = true
        pairs.each_with_index do |(left, right), pair_index|
          item1 = arr1[left]
          item2 = arr2[right]
          item_path = MatchOptions::MatchBy.array_item_path(
            path, item1, left, match_by
          )
          if moved_lookup[pair_index]
            add_difference(item_path, item1, item2, Comparison::MOVED_NODE,
                           opts, differences,
                           moved_from: left, moved_to: right)
            all_equivalent = false
          end
          next if deep_equal?(item1, item2)

          result = compare_objects(item1, item2, opts, differences, item_path)
          all_equivalent = false unless result == Comparison::EQUIVALENT
        end
        all_equivalent
      end

      def self.compare_unmatched_items(arr1, arr2, used_left, used_right,
                                       opts, differences, path, match_by)
        all_equivalent = true
        arr1.each_index do |left|
          next if used_left[left]

          item_path = MatchOptions::MatchBy.array_item_path(
            path, arr1[left], left, match_by
          )
          add_difference(item_path, arr1[left], nil,
                         Comparison::MISSING_NODE, opts, differences)
          all_equivalent = false
        end
        arr2.each_index do |right|
          next if used_right[right]

          item_path = MatchOptions::MatchBy.array_item_path(
            path, arr2[right], right, match_by
          )
          add_difference(item_path, nil, arr2[right],
                         Comparison::MISSING_NODE, opts, differences)
          all_equivalent = false
        end
        all_equivalent
      end

      # Compare primitive values
      #
      # @param val1 [Object] First value
      # @param val2 [Object] Second value
      # @param opts [Hash] Comparison options
      # @param differences [Array] Array to append differences to
      # @param path [String] Current path in the object structure
      # @return [Symbol] Comparison result constant
      def self.compare_primitives(val1, val2, opts, differences, path)
        if val1 == val2
          Comparison::EQUIVALENT
        else
          add_difference(path, val1, val2,
                         Comparison::UNEQUAL_PRIMITIVES, opts,
                         differences)
          Comparison::UNEQUAL_PRIMITIVES
        end
      end

      # Deep-equal with identical key order — compare_objects returns
      # EQUIVALENT without consulting the path for such pairs, which
      # is what makes lazy path construction in the hash/array walks
      # behavior-identical.
      def self.deep_equal?(obj1, obj2)
        obj1 == obj2 && (!obj1.is_a?(Hash) || obj1.keys == obj2.keys)
      end

      EMPTY_KEYS = [].freeze

      # Add a Ruby object difference
      #
      # @param path [String] Path to the difference
      # @param obj1 [Object] First object
      # @param obj2 [Object] Second object
      # @param diff_code [Symbol] Difference code
      # @param opts [Hash] Comparison options
      # @param differences [Array] Array to append difference to
      # @param extra [Hash] Additional metadata for keyed move entries
      def self.add_difference(path, obj1, obj2, diff_code, opts, differences,
                              **extra)
        return unless opts[:verbose]

        entry = {
          path: path,
          value1: obj1,
          value2: obj2,
          diff_code: diff_code,
        }
        entry.merge!(extra) unless extra.empty?
        differences << entry
      end
    end
  end
end
