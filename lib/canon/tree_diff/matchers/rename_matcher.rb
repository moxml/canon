# frozen_string_literal: true

module Canon
  module TreeDiff
    module Matchers
      # Deterministic rename matching: unmatched nodes with different
      # labels whose content (everything except the node's own label) is
      # similar.
      #
      # Similarity is the Jaccard index over the label-independent
      # content tokens (value, attribute keys, child labels — the same
      # token model as {Core::TreeNode#content_set} without the label
      # token). A pair is matched when the similarity is strictly above
      # the rename threshold (default 0.9).
      #
      # Candidate contexts: two unmatched nodes may be renamed versions
      # of each other when
      #
      # * both are roots, or
      # * their parents are matched to each other, or
      # * both parents are unmatched (a renamed parent's children are
      #   renamed together) and the nodes sit at the same depth.
      #
      # The phase runs after similarity and move matching and before
      # structural propagation, so propagation can still lift the
      # renamed nodes' parents (bottom-up) and align their children
      # (top-down). The matched pair carries a label change, which
      # {Operations::OperationDetector} reports as a RENAME operation.
      #
      # Determinism: tree2 nodes are visited in pre-order; for each, the
      # best tree1 candidate (highest similarity, earliest pre-order on
      # ties) is collected; collected matches are added in descending
      # similarity order (stable on collection order).
      #
      # @example
      #   matcher = RenameMatcher.new(tree1, tree2, matching, threshold: 0.9)
      #   matcher.match
      class RenameMatcher
        # Default rename similarity threshold.
        DEFAULT_THRESHOLD = 0.9

        attr_reader :tree1, :tree2, :matching, :threshold

        # @param tree1 [TreeNode] First tree root
        # @param tree2 [TreeNode] Second tree root
        # @param matching [Core::Matching] Existing matching to extend
        # @param threshold [Float] Minimum Jaccard similarity (strictly
        #   greater than) for a rename pair
        def initialize(tree1, tree2, matching,
                       threshold: DEFAULT_THRESHOLD)
          @tree1 = tree1
          @tree2 = tree2
          @matching = matching
          @threshold = threshold
        end

        # Run the rename matching phase.
        #
        # @return [Core::Matching] Updated matching
        def match
          candidates1 = unmatched_nodes(tree1, :tree1)
          return @matching if candidates1.empty?

          tokens1 = candidates1.map { |node| content_tokens(node) }
          candidates2 = unmatched_nodes(tree2, :tree2)
          return @matching if candidates2.empty?

          tokens2 = candidates2.map { |node| content_tokens(node) }

          matches = []
          candidates2.each_with_index do |node2, index2|
            best_index = nil
            best_similarity = @threshold

            candidates1.each_with_index do |node1, index1|
              next if node1.label == node2.label
              next unless context_matches?(node1, node2)

              similarity = jaccard(tokens1[index1], tokens2[index2])
              next unless similarity > best_similarity

              best_similarity = similarity
              best_index = index1
            end

            if best_index
              matches << [candidates1[best_index], node2, best_similarity]
            end
          end

          # Add matches in descending similarity order (stable on
          # collection order).
          matches.sort_by! { |_, _, similarity| -similarity }
          matches.each do |node1, node2, _similarity|
            next if @matching.matched1?(node1)
            next if @matching.matched2?(node2)

            @matching.add(node1, node2)
          end

          @matching
        end

        private

        # Unmatched nodes of a tree in pre-order.
        #
        # @param root [TreeNode] Tree root
        # @param side [Symbol] :tree1 or :tree2
        # @return [Array<TreeNode>] unmatched nodes
        def unmatched_nodes(root, side)
          nodes = []
          stack = [root]
          until stack.empty?
            node = stack.pop
            matched = if side == :tree1
                        @matching.matched1?(node)
                      else
                        @matching.matched2?(node)
                      end
            nodes << node unless matched
            children = node.children
            index = children.length - 1
            while index >= 0
              stack.push(children[index])
              index -= 1
            end
          end
          nodes
        end

        # True when the candidate node's parent context allows a rename
        # pairing.
        #
        # @param node1 [TreeNode] Candidate node from tree1
        # @param node2 [TreeNode] Node from tree2
        # @return [Boolean]
        def context_matches?(node1, node2)
          parent1 = node1.parent
          parent2 = node2.parent
          return true if parent1.nil? && parent2.nil?
          return false if parent1.nil? || parent2.nil?
          return true if @matching.match_for1(parent1) == parent2

          !@matching.matched1?(parent1) && !@matching.matched2?(parent2) &&
            node1.depth == node2.depth
        end

        # Label-independent content tokens of a node.
        #
        # The node's own value, its attribute keys, its child labels, and
        # the word tokens of the text in its subtree (so two elements
        # whose descendant text differs are not treated as renamed
        # versions of one another).
        #
        # @param node [TreeNode] Tree node
        # @return [Set<String>] content tokens
        def content_tokens(node)
          tokens = Set.new
          tokens << "value:#{node.value}" if node.value
          node.attributes.each_key { |key| tokens << "attr:#{key}" }
          node.children.each { |child| tokens << "child:#{child.label}" }
          descendant_words(node).each { |word| tokens << "text:#{word}" }
          tokens
        end

        # Lowercased word tokens of every text value in a node's subtree
        # (the node's own value included).
        #
        # @param node [TreeNode] Tree node
        # @return [Array<String>] unique word tokens
        def descendant_words(node)
          words = []
          stack = [node]
          until stack.empty?
            current = stack.pop
            if current.value
              current.value.to_s.downcase.scan(/[[:word:]]+/) do |word|
                words << word
              end
            end
            current.children.reverse_each { |child| stack.push(child) }
          end
          words.uniq
        end

        # Jaccard similarity between two token sets (0.0 when both are
        # empty, mirroring {Core::TreeNode#similarity_to}).
        #
        # @param tokens1 [Set<String>]
        # @param tokens2 [Set<String>]
        # @return [Float]
        def jaccard(tokens1, tokens2)
          return 0.0 if tokens1.empty? && tokens2.empty?

          smaller, larger = if tokens1.size <= tokens2.size
                              [tokens1, tokens2]
                            else
                              [tokens2, tokens1]
                            end
          intersection = 0
          smaller.each { |token| intersection += 1 if larger.include?(token) }
          intersection.to_f / (tokens1.size + tokens2.size - intersection)
        end
      end
    end
  end
end
