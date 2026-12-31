# frozen_string_literal: true

module Canon
  module Comparison
    # Shared identity-keyed alignment primitives.
    #
    # The DOM comparators (XML/HTML child lists and JSON/YAML array items)
    # pair keyed entries by identity value, then derive a minimal move set
    # from the paired positions: entries outside the longest increasing
    # subsequence of right-side positions are the moved ones. An insertion
    # shifts later positions uniformly and keeps the order increasing, so it
    # yields no spurious moves (the same rule canon-rs uses).
    module KeyedAlignment
      class << self
        # Pair left and right keys by value. Duplicate keys pair FIFO in
        # each side's order; unkeyed entries (nil keys) are never paired.
        #
        # @param left_keys [Array<Object, nil>] left identity keys
        # @param right_keys [Array<Object, nil>] right identity keys
        # @return [Array<Array(Integer, Integer)>] [left_index, right_index]
        #   sorted by left index
        def pair_by_keys(left_keys, right_keys)
          queues = {}
          right_keys.each_with_index do |key, index|
            next if key.nil?

            queue = queues[key]
            if queue
              queue << index
            else
              queues[key] = [index]
            end
          end

          pairs = []
          left_keys.each_with_index do |key, index|
            next if key.nil?

            queue = queues[key]
            next if queue.nil? || queue.empty?

            pairs << [index, queue.shift]
          end
          pairs
        end

        # Pair left and right items by canonical element equality (FIFO).
        #
        # @param left_items [Array<Object>] left items
        # @param right_items [Array<Object>] right items
        # @return [Array<Array(Integer, Integer)>] [left_index, right_index]
        def pair_by_canonical(left_items, right_items)
          pair_by_keys(left_items.map { |item| canonical_key(item) },
                       right_items.map { |item| canonical_key(item) })
        end

        # Indices into +pairs+ (sorted by left index) whose right positions
        # are outside the longest increasing subsequence — the minimal move
        # set.
        #
        # @param pairs [Array<Array(Integer, Integer)>] sorted [left, right]
        # @return [Array<Integer>] moving pair indices
        def moved_pair_indices(pairs)
          return [] if pairs.length < 2

          keep = lis_flags(pairs.map(&:last))
          pairs.each_index.reject { |index| keep[index] }
        end

        # Patience-style longest increasing subsequence flags: true for
        # indices kept in the LIS (deterministic, earliest-ending).
        #
        # @param sequence [Array<Integer>] positions
        # @return [Array<Boolean>] keep flags
        def lis_flags(sequence)
          length = sequence.length
          keep = Array.new(length, false)
          return keep if length.zero?

          tails = []
          predecessor = Array.new(length)
          sequence.each_with_index do |value, index|
            position = tails.bsearch_index do |tail_index|
              sequence[tail_index] >= value
            end || tails.length
            predecessor[index] = tails[position - 1] if position.positive?
            if position == tails.length
              tails << index
            else
              tails[position] = index
            end
          end
          trace_lis(tails.last, predecessor, keep)
          keep
        end

        # Collision-resistant canonical key for a parsed JSON/YAML value.
        # Type-tagged and length-prefixed so `1` and `"1"` differ and no
        # delimiter concatenation can collide.
        #
        # @param value [Object] parsed JSON/YAML value
        # @return [String] canonical key
        def canonical_key(value)
          case value
          when Hash
            keys = value.keys.sort_by { |key| canonical_key(key) }
            entries = keys.map do |key|
              "#{canonical_key(key)}=#{canonical_key(value[key])}"
            end
            "h#{entries.length}{#{entries.join(',')}}"
          when Array
            entries = value.map { |item| canonical_key(item) }
            "a#{entries.length}[#{entries.join(',')}]"
          when String
            "s#{value.bytesize}:#{value}"
          when Symbol
            "y#{value.to_s.bytesize}:#{value}"
          when Integer
            "i#{value}"
          when Float
            "f#{value}"
          when TrueClass, FalseClass
            "b#{value}"
          when NilClass
            "n"
          else
            "o#{value.class}:#{value.inspect}"
          end
        end

        private

        def trace_lis(cursor, predecessor, keep)
          while cursor
            keep[cursor] = true
            cursor = predecessor[cursor]
          end
        end
      end
    end
  end
end
