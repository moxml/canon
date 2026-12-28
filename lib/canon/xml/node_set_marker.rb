# frozen_string_literal: true

module Canon
  module Xml
    # Marks the XPath node-set on a data-model tree for both C14N
    # lanes (C14n and ExclusiveC14n): all nodes cleared, the matched
    # nodes and their descendants marked, the root always kept so
    # processing starts.
    module NodeSetMarker
      module_function

      # keep_root: the C14N subset lane pins the root into the set so
      # processing starts there (its selectors include it); the
      # exclusive corpus's selectors exclude the document element and
      # the output renders the included subtrees as fragments.
      def mark(root_node, matched, keep_root: true)
        rekey_namespace_nodes_deep(root_node)
        mark_all(root_node, false)
        if matched.nil? || matched.empty?
          mark_all(root_node, true)
        else
          matched.each { |node| mark_node_and_descendants(node) }
          root_node.in_node_set = true if keep_root
        end
      end

      def mark_all(node, value)
        node.in_node_set = value
        mark_axis_nodes(node, value)
        node.children.each { |child| mark_all(child, value) }
      end

      def mark_node_and_descendants(node)
        node.in_node_set = true
        mark_axis_nodes(node, true)
        node.children.each { |child| mark_node_and_descendants(child) }
      end

      # Attributes and namespace nodes carry node-set membership too: the
      # C14N processing model renders omitted elements' namespace and
      # attribute axes from the nodes that are in the set.
      def mark_axis_nodes(node, value)
        return unless node.node_type == :element

        node.attribute_nodes.each { |attr| attr.in_node_set = value }
        node.namespace_nodes.each { |ns| ns.in_node_set = value }
      end

      # Elements that declared nothing share one in-scope namespace-node
      # array (TreeBuilder scope caching), so per-node membership cannot
      # be recorded on the shared objects: give every element its own
      # namespace-node copies before marking.
      def rekey_namespace_nodes_deep(root_node)
        walk(root_node) { |element| rekey_element_namespace_nodes(element) }
      end

      # Replace one element's namespace nodes with per-element copies
      # (their own in_node_set flags). Returns the copies.
      def rekey_element_namespace_nodes(element)
        copies = element.namespace_nodes.map do |ns|
          Nodes::NamespaceNode.new(prefix: ns.prefix, uri: ns.uri)
        end
        element.namespace_nodes = []
        copies.each { |copy| element.add_namespace(copy) }
        copies
      end

      def walk(node, &block)
        yield node if node.node_type == :element
        node.children.each { |child| walk(child, &block) }
      end

      # Exact node-set marking for the C14N selection idiom's predicate
      # lane: every node (elements, text, comments, PIs, attributes and
      # namespace nodes) starts out of the set; only the matched nodes
      # enter it — no descendant propagation (the suite's predicates
      # select nodes individually, e.g. text nodes but not their
      # parent's namespace nodes).
      def mark_exact(root_node, matched)
        clear_all(root_node)
        matched.each { |node| node.in_node_set = true }
      end

      def clear_all(node)
        node.in_node_set = false
        node.children.each { |child| clear_all(child) }
        return unless node.node_type == :element

        node.attribute_nodes.each { |attr| attr.in_node_set = false }
        node.namespace_nodes.each { |ns| ns.in_node_set = false }
      end
    end
  end
end
