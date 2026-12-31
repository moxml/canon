# frozen_string_literal: true

module Canon
  module Redline
    # Deterministic longest-common-subsequence edit script over two arrays.
    #
    # The same engine backs both the word-level diff ({WordDiff}) and the
    # line-level diff ({LineDiff}). It is pure Ruby (no gem dependencies).
    #
    # == Determinism
    #
    # The dynamic-programming table and traceback are fully deterministic.
    # When both a deletion and an insertion preserve the maximum match
    # length, the deletion is emitted first (the tie is resolved in
    # favour of the before sequence). Common prefixes and suffixes are
    # matched before the table is built, so large documents with small
    # edits stay cheap.
    #
    # == Size guard
    #
    # The DP table is O(n * m) cells. When +n * m+ exceeds +max_cells+ the
    # middle region falls back to a coarse delete-all-then-insert-all
    # script, which is still a valid (lossless) edit script.
    module SequenceDiff
      # Upper bound for DP cells (default). Callers may override through
      # the +max_cells:+ keyword.
      DEFAULT_MAX_CELLS = 2_000_000

      module_function

      # Compute an edit script between two sequences.
      #
      # @param before [Array] the before sequence
      # @param after [Array] the after sequence
      # @param max_cells [Integer] DP cell budget before the coarse fallback
      # @return [Array<Array>] +[:equal|:delete|:insert, item]+ entries
      def edit_ops(before, after, max_cells: DEFAULT_MAX_CELLS)
        prefix = common_prefix_length(before, after)
        suffix = common_suffix_length(before, after, prefix)

        head = before[0, prefix].map { |item| [:equal, item] }
        tail = before[(before.length - suffix), suffix].map do |item|
          [:equal, item]
        end
        middle_before = before[prefix, before.length - prefix - suffix]
        middle_after = after[prefix, after.length - prefix - suffix]

        head + middle_ops(middle_before, middle_after, max_cells) + tail
      end

      # Length of the shared leading run.
      #
      # @param before [Array] before sequence
      # @param after [Array] after sequence
      # @return [Integer] number of shared leading items
      def common_prefix_length(before, after)
        limit = [before.length, after.length].min
        prefix = 0
        prefix += 1 while prefix < limit && before[prefix] == after[prefix]
        prefix
      end

      # Length of the shared trailing run after +prefix+ leading items.
      #
      # @param before [Array] before sequence
      # @param after [Array] after sequence
      # @param prefix [Integer] already-matched leading length
      # @return [Integer] number of shared trailing items
      def common_suffix_length(before, after, prefix)
        limit = [before.length, after.length].min - prefix
        suffix = 0
        while suffix < limit &&
            before[-(suffix + 1)] == after[-(suffix + 1)]
          suffix += 1
        end
        suffix
      end

      # Edit script for the unmatched middle region.
      #
      # @param before [Array] before items
      # @param after [Array] after items
      # @param max_cells [Integer] DP cell budget
      # @return [Array<Array>] edit operations
      def middle_ops(before, after, max_cells)
        n = before.length
        m = after.length
        return [] if n.zero? && m.zero?
        return after.map { |item| [:insert, item] } if n.zero?
        return before.map { |item| [:delete, item] } if m.zero?

        if n * m > max_cells
          deletes = before.map { |item| [:delete, item] }
          inserts = after.map { |item| [:insert, item] }
          return deletes + inserts
        end

        table = lcs_table(before, after)
        traceback(before, after, table)
      end

      # Build the DP suffix table: +table[i][j]+ is the LCS length of
      # +before[i..]+ and +after[j..]+.
      #
      # @param before [Array] before items
      # @param after [Array] after items
      # @return [Array<Array<Integer>>] DP table
      def lcs_table(before, after)
        n = before.length
        m = after.length
        table = Array.new(n + 1) { Array.new(m + 1, 0) }

        (n - 1).downto(0) do |i|
          item = before[i]
          row = table[i]
          below = table[i + 1]
          (m - 1).downto(0) do |j|
            row[j] = if item == after[j]
                       below[j + 1] + 1
                     else
                       [below[j], row[j + 1]].max
                     end
          end
        end
        table
      end

      # Walk the DP table to produce the edit script.
      #
      # @param before [Array] before items
      # @param after [Array] after items
      # @param table [Array<Array<Integer>>] DP table
      # @return [Array<Array>] edit operations
      def traceback(before, after, table)
        n = before.length
        m = after.length
        ops = []
        i = 0
        j = 0

        while i < n && j < m
          if before[i] == after[j]
            ops << [:equal, before[i]]
            i += 1
            j += 1
          elsif table[i + 1][j] >= table[i][j + 1]
            ops << [:delete, before[i]]
            i += 1
          else
            ops << [:insert, after[j]]
            j += 1
          end
        end
        while i < n
          ops << [:delete, before[i]]
          i += 1
        end
        while j < m
          ops << [:insert, after[j]]
          j += 1
        end
        ops
      end
    end
  end
end
