# frozen_string_literal: true

module Canon
  module Xmldsig
    # An XML document parsed for XMLDSig node-set processing: whitespace
    # text nodes and DTD-default attributes are materialized (the XPath
    # data model), node-set membership is marked with Canon::Xml's
    # NodeSetMarker, and canonical octets are rendered through the
    # configured Canon::Xml::Processor.
    class XmlDocument
      XML_NS = "http://www.w3.org/XML/1998/namespace"
      ID_ATTRIBUTE_NAMES = %w[id Id ID].freeze

      attr_reader :root

      def initialize(root)
        @root = root
      end

      # Parse an XML document for XMLDSig processing. Unlike canon's
      # comparison C14N form, ignorable whitespace is preserved: the
      # XPath data model keeps every whitespace text node.
      def self.parse(xml)
        unless xml.is_a?(String)
          raise Canon::Error, "XML input must be a String"
        end

        root = Canon::Xml::DataModel.from_xml(xml,
                                              preserve_whitespace: true,
                                              dtdattr: true)
        new(root)
      end

      # Mark the whole document node-set. +comments+ false applies the
      # XMLDSig null-URI rule (every non-comment node, §4.4.3.3).
      def mark_document(comments: true)
        Canon::Xml::NodeSetMarker.mark(root, [])
        clear_comments unless comments
        self
      end

      # Mark the element subtree node-set: the element, its descendants
      # and their attribute and namespace nodes.
      def mark_element(element, comments: true)
        Canon::Xml::NodeSetMarker.mark(root, [element], keep_root: false)
        clear_comments unless comments
        self
      end

      # Remove an element, its descendants and their attribute and
      # namespace nodes from the current node-set.
      def clear_subtree(element)
        Canon::Xml::NodeSetMarker.mark_all(element, false)
        self
      end

      # Render the current node-set under the canonicalization algorithm
      # +algorithm_uri+.
      def canonicalize(algorithm_uri, inclusive_ns_prefixes: [])
        Canonicalization.canonicalize(
          root, algorithm_uri,
          inclusive_ns_prefixes: inclusive_ns_prefixes
        )
      end

      # First element in document order with the namespace URI and local
      # name, optionally restricted to +within+'s subtree.
      def find_first(namespace_uri, local_name, within: root)
        find_element(within, namespace_uri, local_name)
      end

      # All elements in document order with the namespace URI and local
      # name, optionally restricted to +within+'s subtree.
      def find_all(namespace_uri, local_name, within: root)
        collect_elements(within, namespace_uri, local_name, [])
      end

      # First element in document order whose ID attribute (unqualified
      # id/Id/ID or xml:id) equals +id+.
      def find_by_id(id, within: root)
        find_element_by_id(within, id)
      end

      # The ID attribute value of +element+ (unqualified id/Id/ID or
      # xml:id), or nil.
      def element_id(element)
        element.attribute_nodes.each do |attr|
          return attr.value if id_attribute?(attr)
        end
        nil
      end

      # The value of the unqualified attribute +name+ on +element+, or nil.
      def attribute(element, name)
        attr = element.attribute_nodes.find do |node|
          node.namespace_uri.to_s.empty? && node.name == name
        end
        attr&.value
      end

      private

      def clear_comments
        clear_comments_in(root)
      end

      def clear_comments_in(node)
        node.in_node_set = false if node.node_type == :comment
        node.children.each { |child| clear_comments_in(child) }
      end

      def find_element(node, namespace_uri, local_name)
        return node if element_matches?(node, namespace_uri, local_name)

        node.children.each do |child|
          found = find_element(child, namespace_uri, local_name)
          return found if found
        end
        nil
      end

      def collect_elements(node, namespace_uri, local_name, found)
        found << node if element_matches?(node, namespace_uri, local_name)
        node.children.each do |child|
          collect_elements(child, namespace_uri, local_name, found)
        end
        found
      end

      def element_matches?(node, namespace_uri, local_name)
        node.node_type == :element && node.name == local_name &&
          node.namespace_uri == namespace_uri
      end

      def find_element_by_id(node, id)
        if node.node_type == :element && element_id(node) == id
          return node
        end

        node.children.each do |child|
          found = find_element_by_id(child, id)
          return found if found
        end
        nil
      end

      def id_attribute?(attr)
        attr.xml_id? ||
          (attr.namespace_uri.to_s.empty? &&
            ID_ATTRIBUTE_NAMES.include?(attr.name))
      end
    end
  end
end
