# frozen_string_literal: true

module Canon
  module TreeDiff
    module OperationConverterHelpers
      # Handles UPDATE operation conversion
      # Processes different change types (attributes, attribute_order, value, label)
      module UpdateChangeHandler
        # Convert UPDATE operation to DiffNode(s)
        #
        # May return multiple DiffNodes if multiple dimensions changed
        #
        # @param operation [Operation] Update operation
        # @param metadata [Hash] Enriched metadata from MetadataEnricher
        # @param is_metadata [Boolean] Whether nodes are metadata elements
        # @param normative_determiner [#call] Proc/object to determine normative status
        # @return [Array<DiffNode>] Diff nodes representing updates
        def self.convert(operation, metadata, is_metadata, normative_determiner)
          tree_node1 = operation[:node1] # TreeNode from adapter
          tree_node2 = operation[:node2] # TreeNode from adapter
          node1 = tree_node1.is_a?(Core::TreeNode) ? tree_node1.source_node : tree_node1
          node2 = tree_node2.is_a?(Core::TreeNode) ? tree_node2.source_node : tree_node2
          changes = operation[:changes]

          # Handle case where changes is a boolean or non-hash value
          changes = {} unless changes.is_a?(Hash)

          diff_nodes = []

          # Create separate DiffNode for each change dimension
          # This ensures each dimension can be classified independently

          if changes.key?(:attributes)
            diff_nodes << create_attribute_value_diff(
              node1, node2, changes[:attributes], metadata, is_metadata, normative_determiner
            )
          end

          if changes.key?(:attribute_order)
            diff_nodes << create_attribute_order_diff(
              node1, node2, changes[:attribute_order], metadata, is_metadata, normative_determiner
            )
          end

          if changes.key?(:value)
            diff_nodes << create_value_diff(
              node1, node2, changes[:value], metadata, is_metadata, normative_determiner, tree_node1, tree_node2
            )
          end

          if changes.key?(:label)
            diff_nodes << create_element_name_diff(
              node1, node2, changes[:label], metadata, is_metadata, normative_determiner
            )
          end

          # If no specific changes detected, create a generic update
          if diff_nodes.empty?
            diff_nodes << create_generic_update_diff(
              node1, node2, metadata, is_metadata, normative_determiner
            )
          end

          diff_nodes
        end

        # Create DiffNode for attribute value differences
        #
        # @param node1 [Object] First node
        # @param node2 [Object] Second node
        # @param changes [Object] Attribute changes
        # @param metadata [Hash] Enriched metadata
        # @param is_metadata [Boolean] Whether nodes are metadata elements
        # @param normative_determiner [#call] Proc to determine normative status
        # @return [DiffNode] Diff node for attribute value differences
        def self.create_attribute_value_diff(node1, node2, changes, metadata,
is_metadata, normative_determiner)
          diff_details = ReasonBuilder.build_attribute_value_reason(changes)

          diff_node = Canon::Diff::DiffNode.new(
            node1: node1,
            node2: node2,
            dimension: :attribute_values,
            reason: diff_details,
            **metadata,
          )
          diff_node.word_diff = attribute_word_diff(changes)
          diff_node.normative = is_metadata ? false : normative_determiner.call(:attribute_values)
          diff_node
        end

        # Create DiffNode for attribute order differences
        #
        # @param node1 [Object] First node
        # @param node2 [Object] Second node
        # @param changes [Object] Attribute order changes
        # @param metadata [Hash] Enriched metadata
        # @param is_metadata [Boolean] Whether nodes are metadata elements
        # @param normative_determiner [#call] Proc to determine normative status
        # @return [DiffNode] Diff node for attribute order differences
        def self.create_attribute_order_diff(node1, node2, changes, metadata,
is_metadata, normative_determiner)
          reason = ReasonBuilder.build_attribute_order_reason(changes)

          diff_node = Canon::Diff::DiffNode.new(
            node1: node1,
            node2: node2,
            dimension: :attribute_order,
            reason: reason,
            **metadata,
          )
          diff_node.normative = is_metadata ? false : normative_determiner.call(:attribute_order)
          diff_node
        end

        # Create DiffNode for value differences (text content or comments)
        #
        # @param node1 [Object] First node
        # @param node2 [Object] Second node
        # @param changes [Object] Value changes
        # @param metadata [Hash] Enriched metadata
        # @param is_metadata [Boolean] Whether nodes are metadata elements
        # @param normative_determiner [#call] Proc to determine normative status
        # @param tree_node1 [Object] First tree node for label check
        # @param tree_node2 [Object] Second tree node for label check
        # @return [DiffNode] Diff node for value differences
        def self.create_value_diff(node1, node2, changes, metadata,
is_metadata, normative_determiner, tree_node1, tree_node2)
          reason = ReasonBuilder.build_text_content_reason(changes)

          # Determine dimension based on node type - comments use :comments dimension
          dimension = dimension_for_value_change(tree_node1, tree_node2)

          diff_node = Canon::Diff::DiffNode.new(
            node1: node1,
            node2: node2,
            dimension: dimension,
            reason: reason,
            **metadata,
          )
          diff_node.word_diff = text_word_diff(changes)
          diff_node.normative = is_metadata ? false : normative_determiner.call(dimension)
          diff_node
        end

        # Determine dimension for value changes based on node type
        # Comment nodes should use :comments dimension instead of :text_content
        #
        # @param tree_node1 [Object] First tree node
        # @param tree_node2 [Object] Second tree node
        # @return [Symbol] The dimension to use (:text_content or :comments)
        def self.dimension_for_value_change(tree_node1, tree_node2)
          label1 = tree_node1.is_a?(Core::TreeNode) ? tree_node1.label : nil
          label2 = tree_node2.is_a?(Core::TreeNode) ? tree_node2.label : nil

          # If either node is a comment, use :comments dimension
          return :comments if label1 == "comment" || label2 == "comment"

          :text_content
        end

        # Create DiffNode for text content differences
        #
        # @param node1 [Object] First node
        # @param node2 [Object] Second node
        # @param changes [Object] Value changes
        # @param metadata [Hash] Enriched metadata
        # @param is_metadata [Boolean] Whether nodes are metadata elements
        # @param normative_determiner [#call] Proc to determine normative status
        # @return [DiffNode] Diff node for text content differences
        def self.create_text_content_diff(node1, node2, changes, metadata,
is_metadata, normative_determiner)
          reason = ReasonBuilder.build_text_content_reason(changes)

          diff_node = Canon::Diff::DiffNode.new(
            node1: node1,
            node2: node2,
            dimension: :text_content,
            reason: reason,
            **metadata,
          )
          diff_node.normative = is_metadata ? false : normative_determiner.call(:text_content)
          diff_node
        end

        # Create DiffNode for element name differences
        #
        # @param node1 [Object] First node
        # @param node2 [Object] Second node
        # @param changes [Object] Label changes
        # @param metadata [Hash] Enriched metadata
        # @param is_metadata [Boolean] Whether nodes are metadata elements
        # @param normative_determiner [#call] Proc to determine normative status
        # @return [DiffNode] Diff node for element name differences
        def self.create_element_name_diff(node1, node2, changes, metadata,
is_metadata, normative_determiner)
          reason = ReasonBuilder.build_element_name_reason(changes)

          diff_node = Canon::Diff::DiffNode.new(
            node1: node1,
            node2: node2,
            dimension: :element_structure,
            reason: reason,
            **metadata,
          )
          diff_node.normative = is_metadata ? false : normative_determiner.call(:element_structure)
          diff_node
        end

        # Create generic update DiffNode
        #
        # @param node1 [Object] First node
        # @param node2 [Object] Second node
        # @param metadata [Hash] Enriched metadata
        # @param is_metadata [Boolean] Whether nodes are metadata elements
        # @param normative_determiner [#call] Proc to determine normative status
        # @return [DiffNode] Generic update diff node
        def self.create_generic_update_diff(node1, node2, metadata,
is_metadata, normative_determiner)
          diff_node = Canon::Diff::DiffNode.new(
            node1: node1,
            node2: node2,
            dimension: :text_content,
            reason: "content differs",
            **metadata,
          )
          diff_node.normative = is_metadata ? false : normative_determiner.call(:text_content)
          diff_node
        end

        # Word-level spans for a text value change: the old and new text
        # values tokenized and aligned with the deterministic word diff.
        #
        # @param changes [Object] change payload ({ old:, new: })
        # @return [Canon::Redline::MarkSet, nil] spans, or nil when the
        #   payload carries no before/after pair
        def self.text_word_diff(changes)
          return nil unless changes.is_a?(Hash) &&
            changes.key?(:old) && changes.key?(:new)

          before = changes[:old].to_s
          after = changes[:new].to_s
          return nil unless word_diff_within_budget?(before, after)

          Canon::Redline::MarkSet.from(before, after)
        end

        # Word-level spans for changed attribute values: the changed
        # attributes rendered as deterministic sorted +name="value"+
        # assignments before and after.
        #
        # @param changes [Object] attribute change payload ({ old:, new: })
        # @return [Canon::Redline::MarkSet, nil] spans, or nil when no
        #   attribute value changed
        def self.attribute_word_diff(changes)
          return nil unless changes.is_a?(Hash) &&
            changes.key?(:old) && changes.key?(:new)

          old_attributes = changes[:old] || {}
          new_attributes = changes[:new] || {}
          keys = (old_attributes.keys | new_attributes.keys).reject do |key|
            old_attributes[key] == new_attributes[key]
          end.sort_by(&:to_s)
          return nil if keys.empty?

          before = keys.map do |key|
            "#{key}=\"#{old_attributes[key]}\""
          end.join(" ")
          after = keys.map do |key|
            "#{key}=\"#{new_attributes[key]}\""
          end.join(" ")
          return nil unless word_diff_within_budget?(before, after)

          Canon::Redline::MarkSet.from(before, after)
        end

        # Whether a before/after text pair is within the semantic lane's
        # word-diff size budget ({Canon::TreeDiff::WORD_DIFF_MAX_BYTES}).
        #
        # @param before [String] before text
        # @param after [String] after text
        # @return [Boolean]
        def self.word_diff_within_budget?(before, after)
          before.bytesize <= Canon::TreeDiff::WORD_DIFF_MAX_BYTES &&
            after.bytesize <= Canon::TreeDiff::WORD_DIFF_MAX_BYTES
        end
      end
    end
  end
end
