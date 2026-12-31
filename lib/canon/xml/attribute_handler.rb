# frozen_string_literal: true

module Canon
  module Xml
    # Attribute handler for C14N 1.1
    # Handles attribute processing per spec
    class AttributeHandler
      def initialize(encoder, inherit_xml_attributes: true)
        @encoder = encoder
        # C14N 1.1 inherits xml:lang/xml:base from omitted ancestors in
        # subsets; Exclusive C14N drops all xml:* inheritance (the
        # spec's own point) and disables it here.
        @inherit_xml_attributes = inherit_xml_attributes
      end

      # Process attribute axis of an element
      # Includes handling of simple inheritable attributes for document subsets.
      # +fixed_base+ is the C14N 1.1 xml:base fixup value (nil when no
      # fixup applies): RFC-xml-c14n11 §2.4 merges the fixed up attribute
      # lexicographically with E's attribute axis nodes in the node-set,
      # replacing any xml:base attribute E carries and rendering nothing
      # when the fixup value is empty.
      # rubocop:disable-next Metrics/MethodLength
      def process_attributes(element, output, omitted_ancestors = [],
                             fixed_base: nil)
        # An element not in the node-set still processes its attribute
        # axis: the attributes that are in the node-set render bare (no
        # start tag, no inherited xml:* attributes)
        attributes =
          if element.in_node_set?
            collect_attributes(element, omitted_ancestors)
          else
            element.sorted_attribute_nodes.select(&:in_node_set?)
          end
        unless fixed_base.nil?
          attributes = apply_xml_base_fixup(attributes, fixed_base)
        end

        # Sort and process attributes
        attributes.each do |attr|
          output << " "
          output << attr.qname
          output << '="'
          output << @encoder.encode_attribute(attr.value)
          output << '"'
        end
      end

      XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"

      private

      # Merge the fixed up xml:base attribute into the sorted attribute
      # axis (RFC-xml-c14n11 §2.4).
      def apply_xml_base_fixup(attributes, fixed_base)
        merged = attributes.reject(&:xml_base?)
        unless fixed_base.empty?
          merged << Nodes::AttributeNode.new(
            name: "base", value: fixed_base,
            namespace_uri: XML_NAMESPACE, prefix: "xml"
          )
        end
        merged.sort_by { |attr| [attr.namespace_uri.to_s, attr.local_name] }
      end

      # Collect attributes including inherited simple inheritable attributes
      def collect_attributes(element, omitted_ancestors)
        attributes = element.sorted_attribute_nodes.select(&:in_node_set?)

        # Add inherited simple inheritable attributes if needed
        if @inherit_xml_attributes && omitted_ancestors.any?
          inherited = collect_inherited_attributes(element, omitted_ancestors)
          attributes = merge_attributes(attributes, inherited)
        end

        attributes
      end

      # Collect simple inheritable attributes from omitted ancestors
      # rubocop:disable-next Metrics/MethodLength
      def collect_inherited_attributes(element, omitted_ancestors)
        inherited = []
        seen = Set.new

        # Track which simple inheritable attributes element already has
        element.attribute_nodes.each do |attr|
          seen.add(attr.name) if attr.simple_inheritable?
        end

        # Walk up omitted ancestors to find inheritable attributes
        omitted_ancestors.reverse.each do |ancestor|
          ancestor.attribute_nodes.each do |attr|
            next unless attr.simple_inheritable?
            next if seen.include?(attr.name)

            inherited << attr
            seen.add(attr.name)
          end
        end

        inherited
      end

      # Merge and sort attributes
      def merge_attributes(element_attrs, inherited_attrs)
        all_attrs = element_attrs + inherited_attrs
        all_attrs.sort_by do |attr|
          [attr.namespace_uri.to_s, attr.local_name]
        end
      end
    end
  end
end
