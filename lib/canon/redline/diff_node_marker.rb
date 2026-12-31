# frozen_string_literal: true

module Canon
  module Redline
    # Attaches word-level change marks to DiffNodes.
    #
    # The marks are computed from the node's +serialized_before+ and
    # +serialized_after+ text and stored on the node itself
    # (+diff_node.redline+, a {MarkSet}); the same marks are returned.
    module DiffNodeMarker
      module_function

      # Compute and attach word-level marks for one DiffNode.
      #
      # @param diff_node [Canon::Diff::DiffNode] the node to mark
      # @return [MarkSet] the attached marks
      def mark(diff_node)
        marks = MarkSet.from(diff_node.serialized_before.to_s,
                             diff_node.serialized_after.to_s)
        diff_node.redline = marks
        marks
      end

      # Mark every DiffNode in a differences list in place.
      #
      # Legacy hash differences (JSON/YAML) and other entries are left
      # untouched and returned as-is.
      #
      # @param differences [Array] differences from a comparison result
      # @return [Array] the same differences array
      def mark_all(differences)
        differences.each do |diff|
          mark(diff) if diff.is_a?(Canon::Diff::DiffNode)
        end
        differences
      end
    end
  end
end
