# frozen_string_literal: true

module Canon
  module Profiles
    module Einvoice
      # Namespace-aware element query helpers over Canon::Xml nodes.
      # Every lookup matches by namespace URI (or a set of accepted
      # URIs) and local name, never by prefix — prefixes are arbitrary
      # in XML and never reach the semantic layer.
      module Query
        module_function

        def element?(node)
          node.is_a?(Canon::Xml::Nodes::ElementNode)
        end

        # All element children of +node+ with local name +name+ in one
        # of +namespaces+.
        def children_named(node, namespaces, name)
          return [] if node.nil?

          node.children.select do |child|
            element?(child) && child.name == name &&
              namespaces.include?(child.namespace_uri)
          end
        end

        # The first matching child, or nil.
        def child(node, namespaces, name)
          children_named(node, namespaces, name).first
        end

        # Walks a path of [namespaces, local_name] steps from +node+.
        # Returns nil when any step is missing.
        def path(node, *steps)
          steps.reduce(node) do |current, (namespaces, name)|
            child(current, namespaces, name)
          end
        end

        # Trimmed text content of +node+ (after +steps+, when given), or
        # nil when absent or empty.
        def text(node, *steps)
          target = steps.empty? ? node : path(node, *steps)
          return nil unless target

          value = target.text_content.to_s.strip
          value.empty? ? nil : value
        end

        # Trimmed text contents of all matching children, in document
        # order, with blank entries dropped.
        def texts(node, namespaces, name)
          children_named(node, namespaces, name).filter_map do |element|
            value = element.text_content.to_s.strip
            value unless value.empty?
          end
        end

        # Trimmed value of the unnamespaced attribute +name+ on +node+,
        # or nil when absent or empty.
        def attr(node, name)
          return nil if node.nil?

          attribute = node.attribute_nodes.find do |candidate|
            candidate.name == name &&
              candidate.namespace_uri.to_s.empty?
          end
          return nil unless attribute

          value = attribute.value.to_s.strip
          value.empty? ? nil : value
        end
      end
    end
  end
end
