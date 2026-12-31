# frozen_string_literal: true

module Canon
  module TreeDiff
    module Operations
      # OperationDetector analyzes tree matching results to detect high-level
      # semantic operations.
      #
      # Based on research from XDiff, XyDiff, and JATS-diff, this detector
      # identifies operations in three levels:
      #
      # Level 1: Basic operations (INSERT, DELETE, UPDATE)
      # Level 2: Structural operations (MOVE)
      # Level 3: Semantic operations (MERGE, SPLIT, UPGRADE, DOWNGRADE)
      #
      # @example
      #   detector = OperationDetector.new(tree1, tree2, matching)
      #   operations = detector.detect
      #   operations.each { |op| puts op.inspect }
      #
      class OperationDetector
        attr_reader :tree1, :tree2, :matching, :operations, :match_options

        # Initialize a new operation detector
        #
        # @param tree1 [TreeNode] First tree root
        # @param tree2 [TreeNode] Second tree root
        # @param matching [Matching] Matching between trees
        # @param match_options [Hash] Match options for comparison
        def initialize(tree1, tree2, matching, match_options = {})
          @tree1 = tree1
          @tree2 = tree2
          @matching = matching
          @match_options = match_options || {}
          @operations = []
          @depth_cache = {}.compare_by_identity
          @text_cache = {}.compare_by_identity
          @token_cache = {}.compare_by_identity
        end

        # Detect all operations
        #
        # @return [Array<Operation>] Detected operations
        def detect
          @operations = []

          # Level 1: Basic operations
          detect_inserts
          detect_deletes
          detect_updates

          # Level 2: Structural operations
          detect_moves

          # Level 3: Semantic operations
          # These require more sophisticated pattern analysis
          detect_merges
          detect_splits
          detect_upgrades
          detect_downgrades

          @operations
        end

        private

        # Detect INSERT operations (nodes in tree2 not matched in tree1)
        def detect_inserts
          all_nodes2 = collect_all_nodes(tree2)

          all_nodes2.each do |node2|
            next if @matching.matched2?(node2)

            # Skip if parent is also unmatched (parent will be reported instead)
            # This prevents redundant reporting of descendants
            parent2 = node2.parent
            next if parent2 && !@matching.matched2?(parent2)

            # Find position
            position = parent2 ? node2.child_index : 0

            @operations << Operation.new(
              type: :insert,
              node: node2,
              parent: parent2,
              position: position,
              path: node2.xpath,
              content: extract_node_content(node2),
            )
          end
        end

        # Detect DELETE operations (nodes in tree1 not matched in tree2)
        def detect_deletes
          all_nodes1 = collect_all_nodes(tree1)

          all_nodes1.each do |node1|
            next if @matching.matched1?(node1)

            # Skip if parent is also unmatched (parent will be reported instead)
            # This prevents redundant reporting of descendants
            parent1 = node1.parent
            next if parent1 && !@matching.matched1?(parent1)

            # Find position
            position = parent1 ? node1.child_index : 0

            @operations << Operation.new(
              type: :delete,
              node: node1,
              parent: parent1,
              position: position,
              path: node1.xpath,
              content: extract_node_content(node1),
            )
          end
        end

        # Detect UPDATE operations (matched nodes with different content)
        #
        # A matched pair whose label changed is a RENAME: the label
        # change is emitted as a `:rename` operation (old_label /
        # new_label), and any remaining changes (value, attributes,
        # attribute order) as a separate `:update` operation. Renames
        # are reachable through rename matching (`rename_detection:
        # true`) or a caller-supplied matching with cross-label pairs.
        def detect_updates
          @matching.pairs.each do |node1, node2|
            # Detect what changed (including attribute order)
            changes = detect_changes(node1, node2)

            # Skip if truly identical (no changes detected)
            next if changes.empty?

            label_change = changes.delete(:label)
            if label_change
              @operations << Operation.new(
                type: :rename,
                node1: node1,
                node2: node2,
                old_label: label_change[:old],
                new_label: label_change[:new],
                path: node2.xpath,
              )
            end

            next if changes.empty?

            @operations << Operation.new(
              type: :update,
              node1: node1,
              node2: node2,
              changes: changes,
              path: node2.xpath,
              old_content: extract_node_content(node1),
              new_content: extract_node_content(node2),
            )
          end
        end

        # Detect MOVE operations (nodes that moved in the tree structure)
        def detect_moves
          @matching.pairs.each do |node1, node2|
            next unless moved?(node1, node2)

            @operations << Operation.new(
              type: :move,
              node1: node1,
              node2: node2,
              old_parent: node1.parent,
              new_parent: node2.parent,
              old_position: node1.parent ? node1.child_index : nil,
              new_position: node2.parent ? node2.child_index : nil,
              old_path: node1.xpath,
              new_path: node2.xpath,
            )
          end

          detect_keyed_reorder_moves
        end

        # Detect MOVE operations for out-of-order keyed siblings matched by
        # `match_by` (the minimal move set: pairs outside the longest
        # increasing subsequence of right-side positions).
        def detect_keyed_reorder_moves
          match_by = Canon::Comparison::MatchOptions::MatchBy.spec(@match_options)
          return unless match_by

          @matching.pairs.each do |parent1, parent2|
            next unless parent1.children.length > 1 &&
              parent2.children.length > 1

            keyed_child_moves(parent1, parent2, match_by).each do |entry|
              node1, node2, from_pos, to_pos = entry
              next if moved?(node1, node2)

              @operations << Operation.new(
                type: :move,
                node1: node1,
                node2: node2,
                old_parent: parent1,
                new_parent: parent2,
                old_position: from_pos,
                new_position: to_pos,
                from_position: from_pos,
                to_position: to_pos,
                old_path: node1.xpath,
                new_path: node2.xpath,
              )
            end
          end
        end

        # Matched keyed child pairs of a matched parent pair that are out
        # of order on the right side.
        def keyed_child_moves(parent1, parent2, match_by)
          positions2 = {}
          parent2.children.each_with_index do |child, index|
            positions2[child] = index
          end

          pairs = []
          parent1.children.each_with_index do |child1, index1|
            child2 = @matching.match_for1(child1)
            next unless child2 && child2.parent.equal?(parent2)
            next unless keyed_pair?(child1, child2, match_by)

            position2 = positions2[child2]
            next if position2.nil?

            pairs << [child1, child2, index1, position2]
          end
          return [] if pairs.length < 2

          moved = Canon::Comparison::KeyedAlignment.moved_pair_indices(pairs)
          moved.map { |index| pairs[index] }
        end

        def keyed_pair?(node1, node2, match_by)
          !Canon::Comparison::MatchOptions::MatchBy.tree_node_key(node1, match_by).nil? ||
            !Canon::Comparison::MatchOptions::MatchBy.tree_node_key(node2, match_by).nil?
        end

        # Check if a node moved between trees
        #
        # @param node1 [TreeNode] Node in tree1
        # @param node2 [TreeNode] Node in tree2
        # @return [Boolean]
        def moved?(node1, node2)
          # Node moved if parents don't match
          parent1 = node1.parent
          parent2 = node2.parent

          return false if parent1.nil? && parent2.nil?
          return true if parent1.nil? || parent2.nil?

          # Check if parents match
          matched_parent2 = @matching.match_for1(parent1)
          matched_parent2 != parent2
        end

        # Check if two nodes are identical
        #
        # @param node1 [TreeNode] First node
        # @param node2 [TreeNode] Second node
        # @return [Boolean]
        def nodes_identical?(node1, node2)
          node1.label == node2.label &&
            node1.value == node2.value &&
            node1.attributes == node2.attributes
        end

        # Detect specific changes between two nodes
        #
        # @param node1 [TreeNode] Original node
        # @param node2 [TreeNode] Modified node
        # @return [Hash] Hash of changes
        def detect_changes(node1, node2)
          changes = {}

          if node1.label != node2.label
            changes[:label] =
              { old: node1.label, new: node2.label }
          end

          # CRITICAL FIX: Use normalized text comparison based on match_options
          if !text_equivalent?(node1, node2)
            changes[:value] =
              { old: node1.value, new: node2.value }
          end

          # Detect attribute changes (values or order)
          attrs1 = node1.attributes
          attrs2 = node2.attributes

          # Check if attribute values differ (ignoring order).
          # Identical raw hashes (order included) are trivially equal
          # after sorting — the overwhelmingly common matched case.
          if attrs1 != attrs2 && attrs1.sort.to_h != attrs2.sort.to_h &&
              !Canon::Comparison::MatchOptions::ValueRules
                  .tree_attributes_equivalent?(attrs1, attrs2, @match_options)
            # Actual attribute value differences
            changes[:attributes] = {
              old: attrs1,
              new: attrs2,
            }
          end

          # Check if attribute order differs (independently)
          # This can coexist with attribute value differences
          # Only detect order differences when the same attributes exist in different order
          # AND when attribute_order mode is :strict
          attribute_order_mode = @match_options[:attribute_order] || :ignore
          if attribute_order_mode == :strict &&
              attrs1.keys.sort == attrs2.keys.sort &&
              attrs1.keys != attrs2.keys
            # Same attributes but in different order
            changes[:attribute_order] = {
              old: attrs1.keys,
              new: attrs2.keys,
            }
          end

          changes
        end

        # Check if text values are equivalent according to match options
        #
        # @param node1 [TreeNode] First node
        # @param node2 [TreeNode] Second node
        # @return [Boolean] True if text values are equivalent
        def text_equivalent?(node1, node2)
          text1 = node1.value
          text2 = node2.value

          # Both nil or empty = equivalent
          return true if (text1.nil? || text1.empty?) && (text2.nil? || text2.empty?)
          return false if (text1.nil? || text1.empty?) || (text2.nil? || text2.empty?)

          # NaN compares unequal even to an identical "NaN" spelling.
          if Canon::Comparison::MatchOptions::ValueRules.typed_nan_pair?(
            node1, node2, @match_options
          )
            return false
          end

          # Identical raw text is equivalent under every mode (strict
          # and normalize both compare the normalized form, which is a
          # pure function of the text) — skips the entity decode and
          # whitespace gsub for the overwhelmingly common matched pair.
          return true if text1 == text2

          # Check if node is in a whitespace-sensitive context
          is_ws_sensitive = whitespace_sensitive?(node1) || whitespace_sensitive?(node2)
          if is_ws_sensitive
            # For whitespace-sensitive elements, use strict comparison
            return true if text1 == text2

            return Canon::Comparison::MatchOptions::ValueRules
                .tree_value_equivalent?(node1, node2, @match_options,
                                        behavior: :strict)
          end

          # For non-whitespace-sensitive elements, apply normalization
          norm1 = normalize_text(text1)
          norm2 = normalize_text(text2)

          # If both normalize to empty (whitespace-only), treat as equivalent
          # This only applies to non-whitespace-sensitive contexts
          return true if norm1.empty? && norm2.empty?

          # Apply normalization based on match_options
          text_content_mode = @match_options[:text_content] || :normalize

          equivalent = case text_content_mode
                       when :strict
                         # Strict mode: must match exactly
                         text1 == text2
                       when :normalize, :normalized
                         # Normalize mode: normalize whitespace before comparing
                         norm1 == norm2
                       else
                         # Default to normalize behavior
                         norm1 == norm2
                       end
          return true if equivalent

          Canon::Comparison::MatchOptions::ValueRules.tree_value_equivalent?(
            node1, node2, @match_options
          )
        end

        # Normalize text for comparison
        #
        # Collapses multiple whitespace into single space and strips.
        # Also decodes XML entity references so that entity-encoded text
        # (e.g., &#x201C;) and literal characters (e.g., ") that represent
        # the same Unicode character compare as equivalent.
        #
        # @param text [String, nil] Text to normalize
        # @return [String] Normalized text
        def normalize_text(text)
          return "" if text.nil? || text.empty?

          normalized = Core::XmlEntityDecoder.decode_xml_entities(text)
          normalized.gsub(/\s+/, " ").strip
        end

        # Collect all nodes in a tree (depth-first)
        #
        # @param node [TreeNode] Root node
        # @return [Array<TreeNode>] All nodes
        def collect_all_nodes(node)
          nodes = [node]
          node.children.each do |child|
            nodes.concat(collect_all_nodes(child))
          end
          nodes
        end

        # Detect MERGE operations
        # Pattern: Multiple sibling nodes in tree1 combined into one node in tree2
        # (n-1) × DELETE + 1 × UPDATE with content similarity
        def detect_merges
          deletes = @operations.select { |op| op.type == :delete }
          updates = @operations.select { |op| op.type == :update }

          # Group deletes by parent; group updates by the parent of the
          # node they updated so each delete group only visits its
          # candidates (the scan order matches filtering `updates`).
          deletes_by_parent = deletes.group_by { |op| op[:parent] }
          updates_by_parent = updates.group_by { |op| op[:node2]&.parent }

          deletes_by_parent.each do |parent1, del_ops|
            next if del_ops.size < 2 # Need at least 2 deletes for merge

            # Find potential merge target in updates with same parent
            parent2 = @matching.match_for1(parent1)
            next unless parent2

            candidates = updates_by_parent[parent2] || []
            next if candidates.empty?

            merged_source_text = del_ops.map do |op|
              extract_text_content(op[:node])
            end.join(" ")

            candidates.each do |update_op|
              node2 = update_op[:node2]

              # Check if deleted content was merged into this node
              if content_merged_fast?(
                merged_source_text, update_op[:node1], node2
              )
                # Remove the component operations
                @operations.delete_if do |op|
                  del_ops.include?(op) || op == update_op
                end

                # Add merge operation
                @operations << Operation.new(
                  type: :merge,
                  source_nodes: del_ops.map { |op| op[:node] },
                  target_node: node2,
                  merged_from: del_ops.map { |op| op[:node].label },
                )
              end
            end
          end
        end

        # Detect SPLIT operations
        # Pattern: One node in tree1 split into multiple nodes in tree2
        # 1 × DELETE + n × INSERT with content similarity
        def detect_splits
          deletes = @operations.select { |op| op.type == :delete }
          inserts = @operations.select { |op| op.type == :insert }

          # Group inserts by parent
          inserts_by_parent = inserts.group_by { |op| op[:parent] }

          # The joined target text of a parent's inserts depends only on
          # that parent's insert group, so it is built once per parent
          # instead of once per delete (the quadratic scan).
          target_cache = {}.compare_by_identity

          deletes.each do |delete_op|
            node1 = delete_op[:node]
            parent1 = delete_op[:parent]
            parent2 = @matching.match_for1(parent1) if parent1

            next unless parent2

            # Find inserts with the same parent in tree2
            candidate_inserts = inserts_by_parent[parent2] || []
            next if candidate_inserts.size < 2 # Need at least 2 inserts for split

            target = target_cache[parent2] ||=
              joined_token_data(candidate_inserts)

            # Check if this node's content was split into multiple inserts
            if content_split_fast?(node1, target)
              # Remove the component operations
              @operations.delete(delete_op)
              @operations.delete_if { |op| candidate_inserts.include?(op) }

              # Add split operation
              @operations << Operation.new(
                type: :split,
                source_node: node1,
                target_nodes: candidate_inserts.map { |op| op[:node] },
                split_into: candidate_inserts.map { |op| op[:node].label },
              )
            end
          end
        end

        # Detect UPGRADE operations
        # Pattern: Node moved to shallower depth (promoted in hierarchy)
        # DELETE + INSERT at shallower depth with similar content
        def detect_upgrades
          detect_hierarchy_changes(:upgrade)
        end

        # Detect DOWNGRADE operations
        # Pattern: Node moved to deeper depth (demoted in hierarchy)
        # DELETE + INSERT at deeper depth with similar content
        def detect_downgrades
          detect_hierarchy_changes(:downgrade)
        end

        # Shared UPGRADE/DOWNGRADE detection.
        #
        # Only deletes and inserts with the same label whose text content
        # shares at least one token can ever pass the similarity test, so
        # candidates are looked up through a per-label token index instead
        # of scanning every delete x insert pair (the quadratic scan that
        # dominated MB-scale runs). Candidates are visited in the same
        # order as the original `inserts.each` scan, and the mutation
        # order is unchanged.
        #
        # @param kind [Symbol] :upgrade (shallower) or :downgrade (deeper)
        def detect_hierarchy_changes(kind)
          deletes = @operations.select { |op| op.type == :delete }
          inserts = @operations.select { |op| op.type == :insert }
          return if deletes.empty? || inserts.empty?

          index = build_hierarchy_candidate_index(inserts)

          deletes.each do |delete_op|
            node1 = delete_op[:node]
            depth1 = calculate_depth(node1)

            candidates = hierarchy_candidates(index, node1)
            next if candidates.empty?

            candidates.each do |insert_op, depth2|
              next unless kind == :upgrade ? depth2 < depth1 : depth2 > depth1
              next unless nodes_similar_for_hierarchy_change?(node1,
                                                              insert_op[:node])

              node2 = insert_op[:node]
              @operations.delete(delete_op)
              @operations.delete(insert_op)

              @operations << if kind == :upgrade
                               Operation.new(
                                 type: :upgrade,
                                 node1: node1,
                                 node2: node2,
                                 from_depth: depth1,
                                 to_depth: depth2,
                                 promoted_by: depth1 - depth2,
                               )
                             else
                               Operation.new(
                                 type: :downgrade,
                                 node1: node1,
                                 node2: node2,
                                 from_depth: depth1,
                                 to_depth: depth2,
                                 demoted_by: depth2 - depth1,
                               )
                             end
            end
          end
        end

        # Index insert operations by label and content token for
        # {#detect_hierarchy_changes}. Empty-text inserts are indexed
        # separately (both sides empty is a matching similarity case).
        # Every entry carries its inserts-array position so candidate
        # lists can be restored to the original scan order.
        #
        # @param inserts [Array<Operation>] insert operations snapshot
        # @return [Hash] candidate index
        def build_hierarchy_candidate_index(inserts)
          index = {
            empty: Hash.new { |hash, key| hash[key] = [] },
            postings: Hash.new do |hash, key|
              hash[key] = Hash.new { |inner, label| inner[label] = [] }
            end,
          }
          inserts.each_with_index do |insert_op, order|
            node2 = insert_op[:node]
            label = node2.label
            data = token_data(node2)
            entry = [insert_op, calculate_depth(node2), order]
            if data[:text].empty?
              index[:empty][label] << entry
            else
              data[:list].each do |token|
                index[:postings][label][token] << entry
              end
            end
          end
          index
        end

        # Candidate insert entries for a delete node, in inserts-array
        # order (the order the original `inserts.each` scan visited).
        #
        # Any insert that the similarity predicate accepts shares at
        # least one token with the delete node (or both texts are empty,
        # handled by the empty index), so the union of the delete's token
        # posting lists is a superset of the matching inserts.
        #
        # @param index [Hash] the index built by
        #   {#build_hierarchy_candidate_index}
        # @param node1 [TreeNode] the deleted node
        # @return [Array<Array>] `[insert_op, depth, order]` entries
        def hierarchy_candidates(index, node1)
          label = node1.label
          data = token_data(node1)
          return index[:empty][label] if data[:text].empty?

          postings = index[:postings][label]
          return [] if postings.empty?

          collected = []
          seen = {}
          data[:list].each do |token|
            list = postings[token]
            next if list.nil?

            list.each do |entry|
              next if seen[entry[0]]

              seen[entry[0]] = true
              collected << entry
            end
          end
          collected.sort_by! { |entry| entry[2] }
          collected
        end

        # Check if content from multiple nodes was merged into target
        #
        # @param source_nodes [Array<TreeNode>] Source nodes
        # @param original_target [TreeNode] Original target node in tree1
        # @param merged_target [TreeNode] Merged target node in tree2
        # @return [Boolean]
        def content_merged?(source_nodes, original_target, merged_target)
          source_text = source_nodes.map do |n|
            cached_text_content(n)
          end.join(" ")
          content_merged_fast?(source_text, original_target, merged_target)
        end

        # Fast form of {#content_merged?} with the joined source text
        # already computed (the source nodes are the same for every
        # update candidate of a parent group).
        #
        # @param source_text [String] joined text of the deleted nodes
        # @param original_target [TreeNode] Original target node in tree1
        # @param merged_target [TreeNode] Merged target node in tree2
        # @return [Boolean]
        def content_merged_fast?(source_text, original_target, merged_target)
          merged = token_data(merged_target)

          # Check if merged text contains both original and source content
          return false if merged[:text].empty?

          combined = token_data_for_text(
            "#{source_text} #{cached_text_content(original_target)}",
          )
          token_similarity_data(combined, merged) >= 0.8
        end

        # Check if content from one node was split into multiple nodes
        #
        # @param source_node [TreeNode] Source node
        # @param target_nodes [Array<TreeNode>] Target nodes
        # @return [Boolean]
        def content_split?(source_node, target_nodes)
          target_text = target_nodes.map do |n|
            cached_text_content(n)
          end.join(" ")

          content_split_fast?(source_node, token_data_for_text(target_text))
        end

        # Fast form of {#content_split?} with the joined target token
        # bundle already computed (the candidate insert group is the same
        # for every delete whose parent maps to the same tree2 parent).
        #
        # @param source_node [TreeNode] Source node
        # @param target [Hash] token bundle of the joined target text
        # @return [Boolean]
        def content_split_fast?(source_node, target)
          source = token_data(source_node)

          return false if source[:text].empty? || target[:text].empty?

          token_similarity_data(source, target) >= 0.8
        end

        # Check if two nodes are similar enough for hierarchy change
        #
        # @param node1 [TreeNode] First node
        # @param node2 [TreeNode] Second node
        # @return [Boolean]
        def nodes_similar_for_hierarchy_change?(node1, node2)
          # Must have same label
          return false unless node1.label == node2.label

          # Compare content similarity
          data1 = token_data(node1)
          data2 = token_data(node2)

          return true if data1[:text].empty? && data2[:text].empty?
          return false if data1[:text].empty? || data2[:text].empty?

          return false unless token_similarity_data(data1, data2) >= 0.9

          # Verify attribute values match to prevent false upgrade/downgrade
          # detection on nodes with same text but different attribute values
          node1.attributes == node2.attributes
        end

        # Cached {#extract_text_content} for a node (trees are immutable
        # during detection).
        #
        # @param node [TreeNode]
        # @return [String] text content
        def cached_text_content(node)
          cache = @text_cache ||= {}.compare_by_identity
          return cache[node] if cache.key?(node)

          cache[node] = extract_text_content(node)
        end

        # Tokenization bundle for a text string: the raw text, the unique
        # lowercased tokens in first-occurrence order and a membership
        # hash.
        #
        # @param text [String]
        # @return [Hash] `{ text:, list:, set: }`
        def token_data_for_text(text)
          list = text.downcase.split(/\s+/).uniq
          set = {}
          list.each { |token| set[token] = true }
          { text: text, list: list, set: set }
        end

        # Cached tokenization bundle for a node.
        #
        # @param node [TreeNode]
        # @return [Hash] `{ text:, list:, set: }`
        def token_data(node)
          cache = @token_cache ||= {}.compare_by_identity
          cache[node] ||= token_data_for_text(cached_text_content(node))
        end

        # Tokenization bundle for the text of a node group joined the
        # same way {#content_split?} joins target nodes.
        #
        # @param insert_ops [Array<Operation>] insert operations
        # @return [Hash] `{ text:, list:, set: }`
        def joined_token_data(insert_ops)
          joined = insert_ops.map do |op|
            cached_text_content(op[:node])
          end.join(" ")
          token_data_for_text(joined)
        end

        # Jaccard similarity over two tokenization bundles — identical to
        # {#text_similarity} on the underlying texts.
        #
        # @param data1 [Hash] token bundle
        # @param data2 [Hash] token bundle
        # @return [Float] similarity score
        def token_similarity_data(data1, data2)
          return 0.0 if data1[:list].empty? || data2[:list].empty?

          smaller, larger = if data1[:list].size <= data2[:list].size
                              [data1, data2]
                            else
                              [data2, data1]
                            end
          intersection = 0
          smaller[:list].each do |token|
            intersection += 1 if larger[:set].key?(token)
          end
          return 0.0 if intersection.zero?

          intersection.to_f /
            (data1[:list].size + data2[:list].size - intersection)
        end

        # Extract all text content from a node and its descendants
        #
        # @param node [TreeNode] Node to extract from
        # @return [String] Combined text content
        def extract_text_content(node)
          texts = []
          texts << node.value if node.value && !node.value.empty?

          node.children.each do |child|
            texts << extract_text_content(child)
          end

          texts.join(" ").strip
        end

        # Extract node content summary for display
        #
        # @param node [TreeNode] Node to extract from
        # @return [String] Content summary
        def extract_node_content(node)
          parts = []

          # Add label
          parts << "<#{node.label}>"

          # Add attributes if present
          unless node.attributes.empty?
            attrs = node.attributes.map { |k, v| "#{k}=\"#{v}\"" }.join(" ")
            parts << "[#{attrs}]"
          end

          # Add value/text if present
          if node.value && !node.value.empty?
            # Truncate long values
            value_preview = node.value.length > 50 ? "#{node.value[0..47]}..." : node.value
            parts << "\"#{value_preview}\""
          elsif !node.children.empty?
            parts << "(#{node.children.size} children)"
          end

          parts.join(" ")
        end

        # Calculate text similarity using Jaccard index
        #
        # @param text1 [String] First text
        # @param text2 [String] Second text
        # @return [Float] Similarity score (0.0 to 1.0)
        def text_similarity(text1, text2)
          tokens1 = text1.downcase.split(/\s+/)
          tokens2 = text2.downcase.split(/\s+/)

          return 0.0 if tokens1.empty? && tokens2.empty?
          return 0.0 if tokens1.empty? || tokens2.empty?

          intersection = (tokens1 & tokens2).size
          union = (tokens1 | tokens2).size

          intersection.to_f / union
        end

        # Calculate depth of a node in the tree
        #
        # @param node [TreeNode] Node to calculate depth for
        # @return [Integer] Depth (0 for root)
        def calculate_depth(node)
          cache = @depth_cache ||= {}.compare_by_identity
          return cache[node] if cache.key?(node)

          depth = 0
          current = node
          while current.parent
            depth += 1
            current = current.parent
          end
          cache[node] = depth
        end

        public :normalize_text, :calculate_depth, :text_similarity,
               :extract_text_content, :collect_all_nodes, :nodes_identical?,
               :detect_changes

        # Check if a node is in a whitespace-sensitive context
        #
        # HTML elements where whitespace is significant: <pre>, <code>, <textarea>, <script>, <style>
        #
        # @param node [TreeNode] Node to check
        # @return [Boolean] True if node is in whitespace-sensitive context
        def whitespace_sensitive?(node)
          return false unless node

          # Check if this node or any ancestor is whitespace-sensitive
          current = node
          while current
            if current.is_a?(Core::TreeNode)
              label = current.label.to_s.downcase
              return true if Core::TreeNode::WHITESPACE_SENSITIVE_TAGS.include?(label)
            end

            current = current.is_a?(Core::TreeNode) ? current.parent : nil
            break unless current
          end

          false
        end
      end
    end
  end
end
