# frozen_string_literal: true

module Canon
  module TreeDiff
    module Matchers
      # SimilarityMatcher performs similarity-based matching
      #
      # Based on JATS-diff (2022) approach:
      # - Use Jaccard index for content similarity
      # - Configurable similarity threshold (default 0.95)
      # - Group candidates by signature for efficiency
      # - Extend matches for unmatched nodes
      #
      # Features:
      # - Handles text-centric documents
      # - Fuzzy matching for similar but not identical nodes
      # - Threshold-based filtering
      # - Efficient signature-based grouping
      class SimilarityMatcher
        # Default similarity threshold.
        DEFAULT_THRESHOLD = 0.95

        # Candidate-pair product above which the probe-based near-linear
        # group matcher runs instead of the exhaustive O(k²) scan
        # (mirrors canon-rs's `LARGE_GROUP_PRODUCT`).
        LARGE_GROUP_PRODUCT = 65_536

        attr_reader :tree1, :tree2, :matching, :threshold

        # Initialize matcher with two trees and existing matching
        #
        # @param tree1 [TreeNode] First tree root
        # @param tree2 [TreeNode] Second tree root
        # @param matching [Core::Matching] Existing matching from previous phase
        # @param threshold [Float] Similarity threshold (0.0 to 1.0)
        # @param large_group_product [Integer] Candidate-pair product
        #   above which the probe-based matcher runs (default
        #   {LARGE_GROUP_PRODUCT}; 0 forces the probe path, for parity
        #   tests)
        def initialize(tree1, tree2, matching, threshold: DEFAULT_THRESHOLD,
                       large_group_product: LARGE_GROUP_PRODUCT)
          @tree1 = tree1
          @tree2 = tree2
          @matching = matching
          @threshold = threshold
          @large_group_product = large_group_product
        end

        # Perform similarity-based matching
        #
        # @return [Core::Matching] Updated matching
        def match
          # Get unmatched nodes from both trees
          all_nodes1 = collect_nodes(tree1)
          all_nodes2 = collect_nodes(tree2)

          unmatched1 = @matching.unmatched1(all_nodes1)
          unmatched2 = @matching.unmatched2(all_nodes2)

          # Group unmatched nodes by signature for efficiency
          groups1 = group_by_signature(unmatched1)
          groups2 = group_by_signature(unmatched2)

          # For each signature group, find similar matches
          groups2.each do |sig, nodes2|
            # Find corresponding group in tree1
            nodes1 = groups1[sig] || []
            next if nodes1.empty?

            # Match nodes within this signature group
            match_group(nodes1, nodes2)
          end

          @matching
        end

        private

        # Collect all nodes from a tree
        #
        # @param root [TreeNode] Root of tree
        # @return [Array<TreeNode>]
        def collect_nodes(root)
          nodes = [root]
          nodes.concat(root.descendants)
          nodes
        end

        # Group nodes by signature
        #
        # For similarity matching, we use LOOSE signatures (element name only,
        # no attributes) so that nodes with different attributes can still be
        # compared for similarity. This allows matching nodes like:
        #   <note id="A"> vs <note id="A" autonum="1">
        #
        # @param nodes [Array<TreeNode>] Nodes to group
        # @return [Hash<NodeSignature, Array<TreeNode>>]
        def group_by_signature(nodes)
          nodes.group_by { |node| Core::NodeSignature.for(node, include_attributes: false) }
        end

        # Match nodes within a signature group
        #
        # Small groups scan every candidate pair. Large groups (the
        # product of the two group sizes above {LARGE_GROUP_PRODUCT})
        # switch to the prefix-probe algorithm: a candidate that clears
        # the Jaccard threshold must share at least
        # `|set2| - floor(threshold * |set2|)` probe tokens with `set2`,
        # so only nodes in those postings lists are scored. Both paths
        # score the same candidates in the same order and produce the
        # same matches.
        #
        # @param nodes1 [Array<TreeNode>] Nodes from tree1
        # @param nodes2 [Array<TreeNode>] Nodes from tree2
        def match_group(nodes1, nodes2)
          if @threshold.positive? &&
              nodes1.size * nodes2.size > @large_group_product
            match_group_large(nodes1, nodes2)
          else
            match_group_small(nodes1, nodes2)
          end
        end

        # Exhaustive group matching (small groups).
        #
        # @param nodes1 [Array<TreeNode>] Nodes from tree1
        # @param nodes2 [Array<TreeNode>] Nodes from tree2
        def match_group_small(nodes1, nodes2)
          ambiguous = nodes1.size > 1
          ws1 = nodes1.map { |node| whitespace_sensitive?(node) }
          matches = []

          nodes2.each do |node2|
            next if @matching.matched2?(node2)

            best = best_candidate(node2, nodes1, ws1, ambiguous,
                                  0...nodes1.size)
            matches << [best[0], node2, best[1]] if best
          end

          commit_matches(matches)
        end

        # Probe-based near-linear group matching (large groups).
        #
        # @param nodes1 [Array<TreeNode>] Nodes from tree1
        # @param nodes2 [Array<TreeNode>] Nodes from tree2
        def match_group_large(nodes1, nodes2)
          ambiguous = nodes1.size > 1
          ws1 = nodes1.map { |node| whitespace_sensitive?(node) }
          sets1 = nodes1.map(&:similarity_set)
          postings = Hash.new { |hash, key| hash[key] = [] }
          sets1.each_with_index do |set, index|
            set.each { |token| postings[token] << index }
          end

          matches = []
          probe_counts = {}

          nodes2.each do |node2|
            next if @matching.matched2?(node2)

            set2 = node2.similarity_set
            token_count = set2.size
            next if token_count.zero?

            probe_count = probe_counts[token_count] ||=
              token_count - (@threshold * token_count).floor
            next if probe_count <= 0

            candidates = probe_candidates(set2, probe_count, postings,
                                          nodes1.size)
            next if candidates.empty?

            best = best_candidate(node2, nodes1, ws1, ambiguous,
                                  candidates)
            matches << [best[0], node2, best[1]] if best
          end

          commit_matches(matches)
        end

        # Score candidate nodes1 for one node2, preserving the exhaustive
        # scan's candidate order and tie-breaking.
        #
        # @param node2 [TreeNode] Candidate node from tree2
        # @param nodes1 [Array<TreeNode>] Nodes from tree1
        # @param ws1 [Array<Boolean>] whitespace-sensitive flags for nodes1
        # @param ambiguous [Boolean] whether the group has multiple nodes1
        # @param candidate_indices [Range, Array<Integer>] ascending
        #   indices into nodes1 to score
        # @return [Array(TreeNode, Float), nil] best candidate and score
        def best_candidate(node2, nodes1, ws1, ambiguous, candidate_indices)
          best_match = nil
          best_similarity = @threshold
          ws2 = whitespace_sensitive?(node2)

          candidate_indices.each do |index|
            node1 = nodes1[index]
            next if @matching.matched1?(node1)

            # CRITICAL: For whitespace-sensitive elements, require exact text match
            # Don't fuzzy-match <pre>, <code>, etc. with different whitespace
            if (ws1[index] || ws2) && node1.value != node2.value
              # For whitespace-sensitive elements, text must match exactly
              next
            end

            similarity = node1.similarity_to(node2)

            # When multiple candidates exist, penalize attribute value
            # mismatches to prevent cross-matching of nodes with same
            # structure but different IDs. Uses TreeNode#attribute_difference
            # for consistent attribute comparison across the tree_diff module.
            if similarity >= @threshold && ambiguous && !node1.attributes.empty?
              attr_diff = node1.attribute_difference(node2)
              similarity *= (1.0 - attr_diff) if attr_diff.positive?
            end

            next unless similarity > best_similarity

            best_similarity = similarity
            best_match = node1
            # No later candidate can beat a perfect similarity
            break if similarity >= 1.0
          end

          best_match ? [best_match, best_similarity] : nil
        end

        # Candidate indices for a probe token subset: the ascending union
        # of the probe tokens' postings lists.
        #
        # @param set2 [Set<String>] the tree2 node's content set
        # @param probe_count [Integer] number of probe tokens to use
        # @param postings [Hash<String, Array<Integer>>] token -> indices
        # @param limit [Integer] size of nodes1
        # @return [Array<Integer>] candidate indices in ascending order
        def probe_candidates(set2, probe_count, postings, limit)
          empty = [].freeze
          probe = set2.to_a.sort_by do |token|
            [postings.fetch(token, empty).size, token]
          end.first(probe_count)

          seen = Array.new(limit, false)
          candidates = []
          probe.each do |token|
            postings.fetch(token, empty).each do |index|
              next if seen[index]

              seen[index] = true
              candidates << index
            end
          end
          candidates.sort!
          candidates
        end

        # Add collected matches in descending similarity order (stable
        # for equal similarities: collection order).
        #
        # @param matches [Array<Array>] `[node1, node2, similarity]`
        def commit_matches(matches)
          # Sort matches by similarity (highest first)
          matches.sort_by! { |_, _, sim| -sim }

          # Add matches in order of similarity
          matches.each do |node1, node2, _similarity|
            # Skip if already matched (by a higher-similarity match)
            next if @matching.matched1?(node1)
            next if @matching.matched2?(node2)

            # Try to add match
            @matching.add(node1, node2)
          end
        end

        # Check if a node is whitespace-sensitive
        #
        # HTML elements where whitespace is significant: <pre>, <code>, <textarea>, <script>, <style>
        #
        # @param node [TreeNode] Node to check
        # @return [Boolean] True if node is whitespace-sensitive
        def whitespace_sensitive?(node)
          return false unless node

          # List of HTML elements where whitespace is semantically significant
          whitespace_sensitive_tags = Core::TreeNode::WHITESPACE_SENSITIVE_TAGS

          # Check if this node is whitespace-sensitive
          if node.is_a?(Core::TreeNode)
            label = node.label.to_s.downcase
            return true if whitespace_sensitive_tags.include?(label)
          end

          false
        end
      end
    end
  end
end
