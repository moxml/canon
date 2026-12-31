# frozen_string_literal: true

module Canon
  module TreeDiff
    module Matchers
      # Deterministic move matching via bottom-up subtree hashes.
      #
      # Pairs unmatched nodes whose subtrees are identical (same
      # {Core::SubtreeHash} identity) across parents that do not
      # correspond — content relocated elsewhere in the tree. The
      # resulting match pairs let {Operations::OperationDetector#detect_moves}
      # report a single MOVE operation for the moved subtree root instead
      # of a DELETE plus an INSERT.
      #
      # The phase runs after similarity matching and before structural
      # propagation (the same placement as canon-rs's `move_matching`).
      # Pairs are added relaxed ({Core::Matching#add_relaxed}): a moved
      # subtree's matched ancestors do not correspond, so the strict
      # prefix-closure check would reject the pair. Children of a moved
      # root follow their parent: the pre-order walk sees them after the
      # root, with the root pair already recorded as moved.
      #
      # Determinism: tree2 candidates are queued per subtree identity in
      # pre-order; tree1 nodes are visited in pre-order; the first
      # unmatched candidate for an identity is consumed.
      #
      # @example
      #   matcher = MoveMatcher.new(tree1, tree2, matching)
      #   matcher.match
      class MoveMatcher
        attr_reader :tree1, :tree2, :matching

        # @param tree1 [TreeNode] First tree root
        # @param tree2 [TreeNode] Second tree root
        # @param matching [Core::Matching] Existing matching to extend
        def initialize(tree1, tree2, matching)
          @tree1 = tree1
          @tree2 = tree2
          @matching = matching
        end

        # Run the move matching phase.
        #
        # @return [Core::Matching] Updated matching
        def match
          hashes = Core::SubtreeHash.for_trees(tree1, tree2)

          right_by_hash = Hash.new { |hash, key| hash[key] = [] }
          each_preorder(tree2) do |node2|
            next if @matching.matched2?(node2)

            right_by_hash[hashes[node2]] << node2
          end

          cursor = Hash.new(0)
          moved_pairs = {}.compare_by_identity

          each_preorder(tree1) do |node1|
            next if @matching.matched1?(node1)

            identity = hashes[node1]
            queue = right_by_hash[identity]
            next if queue.nil? || queue.empty?

            candidate2 = next_candidate(queue, cursor, identity)
            next if candidate2.nil?

            parent1 = node1.parent
            parent2 = candidate2.parent
            parents_correspond = parents_correspond?(parent1, parent2)
            parent_moved = !parent1.nil? && !parent2.nil? &&
              moved_pairs[parent1] == parent2

            next if parents_correspond && !parent_moved

            next unless @matching.add_relaxed(node1, candidate2)

            moved_pairs[node1] = candidate2
          end

          @matching
        end

        private

        # Take the first unmatched candidate for an identity (consumed
        # whether or not the pair is added — same as canon-rs).
        #
        # @param queue [Array<TreeNode>] tree2 candidates for the identity
        # @param cursor [Hash] per-identity consumed count
        # @param identity [Integer] subtree identity
        # @return [TreeNode, nil] candidate node
        def next_candidate(queue, cursor, identity)
          index = cursor[identity]
          while index < queue.length && @matching.matched2?(queue[index])
            index += 1
          end
          cursor[identity] = index + 1
          index < queue.length ? queue[index] : nil
        end

        # True when the two parents are matched to each other (or both
        # are the root).
        #
        # @param parent1 [TreeNode, nil]
        # @param parent2 [TreeNode, nil]
        # @return [Boolean]
        def parents_correspond?(parent1, parent2)
          return true if parent1.nil? && parent2.nil?
          return false if parent1.nil? || parent2.nil?

          @matching.match_for1(parent1) == parent2
        end

        # Pre-order walk without recursion.
        #
        # @param root [TreeNode]
        # @yield [TreeNode]
        def each_preorder(root)
          stack = [root]
          until stack.empty?
            node = stack.pop
            yield node
            children = node.children
            index = children.length - 1
            while index >= 0
              stack.push(children[index])
              index -= 1
            end
          end
        end
      end
    end
  end
end
