# frozen_string_literal: true

module Canon
  module TreeDiff
    # Converts TreeDiff Operations to DiffNodes for integration with Canon's
    # existing diff pipeline.
    #
    # This class bridges the semantic tree diff system with Canon's DOM-based
    # diff architecture by mapping operations to match dimensions and creating
    # DiffNode objects that can be processed by the standard diff formatter.
    #
    # @example Convert operations to diff nodes
    #   converter = OperationConverter.new(format: :xml, match_options: opts)
    #   diff_nodes = converter.convert(operations)
    #
    class OperationConverter
      # Mapping from operation types to match dimensions
      OPERATION_TO_DIMENSION = {
        insert: :element_structure,
        delete: :element_structure,
        update: :text_content, # Default, refined based on what changed
        move: :element_position,
        rename: :element_structure,
        merge: :element_structure,
        split: :element_structure,
        upgrade: :element_hierarchy,
        downgrade: :element_hierarchy,
      }.freeze

      # Tree node labels whose content is a text/scalar value.
      TEXT_LIKE_LABELS = %w[text #text value].freeze

      # Metadata/presentation elements that should be treated as informative
      # These elements don't affect semantic equivalence
      METADATA_ELEMENTS = %w[
        semx fmt-concept fmt-name fmt-title fmt-xref fmt-eref
        fmt-termref fmt-element-name fmt-link autonum
        meta link base title style script
      ].freeze

      attr_reader :format, :match_options

      # Initialize converter
      #
      # @param format [Symbol] Document format (:xml, :html, :json, :yaml)
      # @param match_options [Hash] Match options for determining normative/informative
      def initialize(format:, match_options: {})
        @format = format

        # Resolve match options using format-specific module
        match_opts_hash = case format
                          when :xml, :html, :html4, :html5
                            Canon::Comparison::MatchOptions::Xml.resolve(
                              format: format,
                              match: match_options,
                            )
                          when :json
                            Canon::Comparison::MatchOptions::Json.resolve(
                              format: format,
                              match: match_options,
                            )
                          when :yaml
                            Canon::Comparison::MatchOptions::Yaml.resolve(
                              format: format,
                              match: match_options,
                            )
                          else
                            raise ArgumentError, "Unknown format: #{format}"
                          end

        # Wrap in ResolvedMatchOptions
        @match_options = Canon::Comparison::ResolvedMatchOptions.new(
          match_opts_hash,
          format: format,
        )
      end

      # Convert array of Operations to array of DiffNodes
      #
      # Text and attribute-value changes carry token-level word diff
      # spans ({Canon::Diff::DiffNode#word_diff}, a
      # {Canon::Redline::MarkSet}). UPDATE operations attach the spans
      # from their change payloads; a DELETE and an INSERT at the same
      # path with the same label (the semantic lane reports an
      # unmatched changed text node as delete + insert) are paired and
      # both DiffNodes receive the spans between the old and new text.
      #
      # @param operations [Array<Operation>] Operations to convert
      # @return [Array<DiffNode>] Converted diff nodes
      def convert(operations)
        converted = operations.map do |operation|
          [operation, convert_operation(operation)]
        end
        attach_replacement_word_diffs(converted)

        diff_nodes = converted.flat_map { |_, nodes| nodes }

        # Post-process to detect attribute-order-only differences
        OperationConverterHelpers::PostProcessor.detect_attribute_order_diffs(
          diff_nodes,
          ->(dimension) { determine_normative(dimension) },
        )
      end

      private

      # Convert a single Operation to a DiffNode
      #
      # @param operation [Operation] Operation to convert
      # @return [DiffNode] Converted diff node
      def convert_operation(operation)
        case operation.type
        when :insert
          convert_insert(operation)
        when :delete
          convert_delete(operation)
        when :update
          convert_update(operation)
        when :move
          convert_move(operation)
        when :rename
          convert_rename(operation)
        when :merge
          convert_merge(operation)
        when :split
          convert_split(operation)
        when :upgrade
          convert_upgrade(operation)
        when :downgrade
          convert_downgrade(operation)
        else
          raise ArgumentError, "Unknown operation type: #{operation.type}"
        end
      end

      public :convert_operation

      # Convert INSERT operation to DiffNode
      #
      # @param operation [Operation] Insert operation
      # @return [DiffNode] Diff node representing insertion
      def convert_insert(operation)
        tree_node2 = operation[:node] # TreeNode from adapter
        node2 = extract_source_node(tree_node2)

        # Determine dimension based on node type - comments use :comments dimension
        dimension = dimension_for_insert_delete(tree_node2)

        # Enrich with path and serialized content
        metadata = enrich_metadata(nil,
                                   tree_node2, @format)

        diff_node = Canon::Diff::DiffNode.new(
          node1: nil,
          node2: node2,
          dimension: dimension,
          reason: OperationConverterHelpers::ReasonBuilder.build_insert_reason(operation),
          **metadata,
        )
        # Metadata elements are informative (don't affect equivalence)
        diff_node.normative = metadata_element?(node2) ? false : determine_normative(dimension)
        diff_node
      end

      # Determine dimension for INSERT/DELETE operations based on node type
      def dimension_for_insert_delete(tree_node)
        label = tree_node.is_a?(Canon::TreeDiff::Core::TreeNode) ? tree_node.label : nil
        return :comments if label == "comment"

        :element_structure
      end

      # Convert DELETE operation to DiffNode
      #
      # @param operation [Operation] Delete operation
      # @return [DiffNode] Diff node representing deletion
      def convert_delete(operation)
        tree_node1 = operation[:node] # TreeNode from adapter
        node1 = extract_source_node(tree_node1)

        # Determine dimension based on node type - comments use :comments dimension
        dimension = dimension_for_insert_delete(tree_node1)

        # Enrich with path and serialized content
        metadata = enrich_metadata(
          tree_node1, nil, @format
        )

        diff_node = Canon::Diff::DiffNode.new(
          node1: node1,
          node2: nil,
          dimension: dimension,
          reason: OperationConverterHelpers::ReasonBuilder.build_delete_reason(operation),
          **metadata,
        )
        # Metadata elements are informative (don't affect equivalence)
        diff_node.normative = metadata_element?(node1) ? false : determine_normative(dimension)
        diff_node
      end

      # Convert UPDATE operation to DiffNode(s)
      #
      # May return multiple DiffNodes if multiple dimensions changed
      #
      # @param operation [Operation] Update operation
      # @return [Array<DiffNode>] Diff nodes representing updates
      def convert_update(operation)
        tree_node1 = operation[:node1] # TreeNode from adapter
        tree_node2 = operation[:node2] # TreeNode from adapter

        # Enrich with path and serialized content (shared by all DiffNodes from this operation)
        metadata = enrich_metadata(
          tree_node1, tree_node2, @format
        )

        # Check if nodes are metadata elements
        node1 = extract_source_node(tree_node1)
        node2 = extract_source_node(tree_node2)
        is_metadata = metadata_element?(node1) || metadata_element?(node2)

        # Use UpdateChangeHandler to process different change types
        OperationConverterHelpers::UpdateChangeHandler.convert(
          operation,
          metadata,
          is_metadata,
          ->(dimension) { determine_normative(dimension) },
        )
      end

      # Convert MOVE operation to DiffNode
      #
      # @param operation [Operation] Move operation
      # @return [DiffNode] Diff node representing move
      def convert_move(operation)
        tree_node1 = operation[:node1]
        tree_node2 = operation[:node2]
        node1 = extract_source_node(tree_node1)
        node2 = extract_source_node(tree_node2)

        # Enrich with path and serialized content
        metadata = enrich_metadata(
          tree_node1, tree_node2, @format
        )

        diff_node = Canon::Diff::DiffNode.new(
          node1: node1,
          node2: node2,
          dimension: :element_position,
          reason: OperationConverterHelpers::ReasonBuilder.build_move_reason(operation),
          **metadata,
        )
        # Metadata elements are informative (don't affect equivalence)
        is_metadata = metadata_element?(node1) || metadata_element?(node2)
        diff_node.normative = is_metadata ? false : determine_normative(:element_position)
        diff_node
      end

      # Convert RENAME operation to DiffNode
      #
      # @param operation [Operation] Rename operation
      # @return [DiffNode] Diff node representing the label change
      def convert_rename(operation)
        tree_node1 = operation[:node1]
        tree_node2 = operation[:node2]
        node1 = extract_source_node(tree_node1)
        node2 = extract_source_node(tree_node2)

        # Enrich with path and serialized content
        metadata = OperationConverterHelpers::MetadataEnricher.enrich(
          tree_node1, tree_node2, @format
        )

        diff_node = Canon::Diff::DiffNode.new(
          node1: node1,
          node2: node2,
          dimension: :element_structure,
          reason: OperationConverterHelpers::ReasonBuilder.build_element_name_reason(
            { old: operation[:old_label], new: operation[:new_label] },
          ),
          **metadata,
        )
        # Metadata elements are informative (don't affect equivalence)
        is_metadata = metadata_element?(node1) || metadata_element?(node2)
        diff_node.normative = is_metadata ? false : determine_normative(:element_structure)
        diff_node
      end

      # Convert MERGE operation to DiffNode
      #
      # @param operation [Operation] Merge operation
      # @return [DiffNode] Diff node representing merge
      def convert_merge(operation)
        # Merge combines multiple nodes into one
        # node1 represents the source nodes, node2 is the merged result
        tree_node1 = operation[:nodes]&.first
        tree_node2 = operation[:result]
        node1 = extract_source_node(tree_node1)
        node2 = extract_source_node(tree_node2)

        # Enrich with path and serialized content
        metadata = enrich_metadata(
          tree_node1, tree_node2, @format
        )

        diff_node = Canon::Diff::DiffNode.new(
          node1: node1,
          node2: node2,
          dimension: :element_structure,
          reason: "merged #{operation[:nodes]&.length || 0} nodes",
          **metadata,
        )
        diff_node.normative = true # Merges are structural changes, always normative
        diff_node
      end

      # Convert SPLIT operation to DiffNode
      #
      # @param operation [Operation] Split operation
      # @return [DiffNode] Diff node representing split
      def convert_split(operation)
        # Split divides one node into multiple
        # node1 is the original, node2 represents the split results
        tree_node1 = operation[:node]
        tree_node2 = operation[:results]&.first
        node1 = extract_source_node(tree_node1)
        node2 = extract_source_node(tree_node2)

        # Enrich with path and serialized content
        metadata = enrich_metadata(
          tree_node1, tree_node2, @format
        )

        diff_node = Canon::Diff::DiffNode.new(
          node1: node1,
          node2: node2,
          dimension: :element_structure,
          reason: "split into #{operation[:results]&.length || 0} nodes",
          **metadata,
        )
        diff_node.normative = true # Splits are structural changes, always normative
        diff_node
      end

      # Convert UPGRADE operation to DiffNode (promote/decrease depth)
      #
      # @param operation [Operation] Upgrade operation
      # @return [DiffNode] Diff node representing upgrade
      def convert_upgrade(operation)
        tree_node1 = operation[:node1]
        tree_node2 = operation[:node2]
        node1 = extract_source_node(tree_node1)
        node2 = extract_source_node(tree_node2)

        # Enrich with path and serialized content
        metadata = enrich_metadata(
          tree_node1, tree_node2, @format
        )

        diff_node = Canon::Diff::DiffNode.new(
          node1: node1,
          node2: node2,
          dimension: :element_hierarchy,
          reason: "promoted to higher level",
          **metadata,
        )
        diff_node.normative = determine_normative(:element_hierarchy)
        diff_node
      end

      # Convert DOWNGRADE operation to DiffNode (demote/increase depth)
      #
      # @param operation [Operation] Downgrade operation
      # @return [DiffNode] Diff node representing downgrade
      def convert_downgrade(operation)
        tree_node1 = operation[:node1]
        tree_node2 = operation[:node2]
        node1 = extract_source_node(tree_node1)
        node2 = extract_source_node(tree_node2)

        # Enrich with path and serialized content
        metadata = enrich_metadata(
          tree_node1, tree_node2, @format
        )

        diff_node = Canon::Diff::DiffNode.new(
          node1: node1,
          node2: node2,
          dimension: :element_hierarchy,
          reason: "demoted to lower level",
          **metadata,
        )
        diff_node.normative = determine_normative(:element_hierarchy)
        diff_node
      end

      # Pair DELETE and INSERT operations at the same location and attach
      # word-level spans between the old and new text.
      #
      # The semantic lane reports an unmatched changed text node as a
      # DELETE plus an INSERT at the same path. Pairing them lets both
      # DiffNodes carry the token-level change spans (the redline
      # entries then render the inline change instead of the whole old
      # and new text). Pairing is deterministic: deletes are visited in
      # operation order and take the first unpaired insert with the
      # same path and label.
      #
      # @param converted [Array<Array>] `[operation, diff_node(s)]` pairs
      # @return [void]
      def attach_replacement_word_diffs(converted)
        inserts = Hash.new { |hash, key| hash[key] = [] }
        # rubocop:disable Style/CombinableLoops
        # Two passes are required: every INSERT is indexed before any
        # DELETE looks one up (operations are not ordered by side).
        converted.each do |operation, nodes|
          next unless operation.type == :insert

          diff_node = single_diff_node(nodes)
          key = replacement_key(operation) if diff_node
          next unless key

          inserts[key] << [operation, diff_node, false]
        end

        converted.each do |operation, nodes|
          next unless operation.type == :delete

          diff_node = single_diff_node(nodes)
          key = replacement_key(operation) if diff_node
          next unless key

          candidate = inserts[key].find { |entry| !entry[2] }
          next unless candidate

          spans = replacement_word_diff(operation, candidate[0], diff_node,
                                        candidate[1])
          next unless spans

          candidate[2] = true
          diff_node.word_diff = spans
          candidate[1].word_diff = spans
        end
        # rubocop:enable Style/CombinableLoops
      end

      # The `[path, label]` key used to pair a DELETE with an INSERT at
      # the same location.
      #
      # @param operation [Operation] insert or delete operation
      # @return [Array(String, String), nil] location key
      def replacement_key(operation)
        node = operation[:node]
        return nil unless node.is_a?(Canon::TreeDiff::Core::TreeNode)

        path = operation[:path]
        return nil if path.nil? || path.empty?

        [path, node.label]
      end

      # The single DiffNode produced by one operation, or nil when the
      # operation produced none or several.
      #
      # @param nodes [DiffNode, Array<DiffNode>] converted node(s)
      # @return [DiffNode, nil]
      def single_diff_node(nodes)
        return nodes if nodes.is_a?(Canon::Diff::DiffNode)
        return nodes.first if nodes.is_a?(Array) && nodes.size == 1

        nil
      end

      # Word-level spans between the deleted and inserted node's text.
      #
      # @param delete_operation [Operation] delete operation
      # @param insert_operation [Operation] insert operation
      # @param delete_node [DiffNode] converted delete DiffNode
      # @param insert_node [DiffNode] converted insert DiffNode
      # @return [Canon::Redline::MarkSet, nil] spans, or nil when the
      #   pair is not a text/attribute replacement or exceeds the budget
      def replacement_word_diff(delete_operation, insert_operation,
                                delete_node, insert_node)
        before, after = replacement_texts(delete_operation[:node],
                                          insert_operation[:node],
                                          delete_node, insert_node)
        return nil if before.nil? || after.nil? || before == after
        return nil if before.bytesize > WORD_DIFF_MAX_BYTES ||
          after.bytesize > WORD_DIFF_MAX_BYTES

        Canon::Redline::MarkSet.from(before, after)
      end

      # Before/after text of a delete/insert pair: the node values for
      # text and scalar value nodes, the serialized nodes otherwise.
      #
      # @param node1 [TreeNode] deleted tree node
      # @param node2 [TreeNode] inserted tree node
      # @param delete_node [DiffNode] converted delete DiffNode
      # @param insert_node [DiffNode] converted insert DiffNode
      # @return [Array(String, String), Array(nil, nil)] texts
      def replacement_texts(node1, node2, delete_node, insert_node)
        return [node1.value.to_s, node2.value.to_s] if text_like?(node1) &&
          text_like?(node2)

        before = delete_node.serialized_before
        after = insert_node.serialized_after
        return [nil, nil] if before.nil? || after.nil? ||
          before.empty? || after.empty?

        [before, after]
      end

      # Whether a tree node's content is a text/scalar value.
      #
      # @param node [TreeNode]
      # @return [Boolean]
      def text_like?(node)
        TEXT_LIKE_LABELS.include?(node.label.to_s)
      end

      # Extract source node from TreeNode
      #
      # @param tree_node [TreeNode, nil] Tree node wrapper
      # @return [Object, nil] Source node (Nokogiri, Hash, etc.)
      def extract_source_node(tree_node)
        return nil if tree_node.nil?

        tree_node.is_a?(Canon::TreeDiff::Core::TreeNode) ? tree_node.source_node : tree_node
      end

      # Determine if a diff is normative based on match options
      #
      # @param dimension [Symbol] Match dimension
      # @return [Boolean] true if normative (should be shown)
      # Build DiffNode metadata with key-identified paths when match_by is set
      def enrich_metadata(tree_node1, tree_node2, _format = @format)
        OperationConverterHelpers::MetadataEnricher.enrich(
          tree_node1, tree_node2, @format,
          match_options: @match_options.to_h
        )
      end

      def determine_normative(dimension) # rubocop:disable Naming/PredicateMethod
        # Check match options behavior for this dimension
        behavior = @match_options.behavior_for(dimension)

        # If behavior is :ignore, it's informative (not shown by default)
        # Otherwise it's normative (shown)
        behavior != :ignore
      end

      # Check if a node is a metadata/presentation element
      #
      # @param node [Object] Node to check (could be TreeNode or Nokogiri node)
      # @return [Boolean] true if node is a metadata element
      def metadata_element?(node)
        return false if node.nil?

        # Get element name from node
        element_name = if node.is_a?(Canon::TreeDiff::Core::TreeNode)
                         node.label
                       else
                         Canon::Comparison::NodeInspector.name(node)
                       end

        # Check if it's in our metadata elements list
        METADATA_ELEMENTS.include?(element_name)
      end
    end
  end
end
