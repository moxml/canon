# frozen_string_literal: true

module Canon
  module Xml
    # Exclusive XML Canonicalization namespace law (W3C REC
    # xml-exc-c14n-20080702). Unlike C14N 1.1's render-all-in-scope
    # namespace axis, the exclusive law renders only namespaces that
    # are:
    #
    #   1. VISIBLY UTILIZED — the element's own prefix, the prefix of
    #      an in-node-set attribute of the element, or the default
    #      namespace declaration for an element with no namespace
    #      prefix (§1.1); or
    #   2. IN THE InclusiveNamespaces PrefixList — the transform
    #      parameter that re-imports ancestor context.
    #
    # and then only when no rendered ancestor already carries the
    # same prefix=uri binding (the ancestor-dedup law C14N shares).
    # `#default` in the prefix list imports the default namespace,
    # handled as in Canonical XML.
    class ExclusiveNamespaceHandler < NamespaceHandler
      # @param encoder [CharacterEncoder]
      # @param inclusive_ns_prefixes [Array<String>] the
      #        InclusiveNamespaces PrefixList tokens (`#default`,
      #        bare prefixes; a trailing ':' on a token is spelling)
      def initialize(encoder, inclusive_ns_prefixes = [])
        super(encoder)
        @inclusive = inclusive_ns_prefixes.map { |p| p.to_s.chomp(":") }
        @inclusive_default = @inclusive.delete("#default")
      end

      private

      # The exclusive rendering set: visibly utilized ∪ inclusive
      # list, intersected with the element's in-scope namespace nodes.
      # A prefix not on the inclusive list requires its parent element
      # in the node-set (REC §3), so an element outside the node-set
      # renders only the inclusive-list nodes (a namespace-only subset
      # renders the bare xmlns strings, merlin-c14n-two-24).
      #
      # An explicit xmlns="" declaration is the XML-namespaces
      # undeclaration: the XPath data model has no namespace node for
      # an empty default (XPath 1.0 §5.4). The shared data model keeps
      # the empty-URI default node for the processors, so the exclusive
      # law drops it here (the C14N 1.1 NamespaceHandler applies the
      # same filter).
      def renderable_namespaces(element)
        utilized = visibly_utilized_prefixes(element)
        included = element.in_node_set?
        element.namespace_nodes.sort_by(&:local_name).select do |ns|
          next false unless ns.in_node_set?
          next false if ns.default_namespace? && ns.uri.to_s.empty?

          if ns.default_namespace?
            @inclusive_default || (included && element.prefix.to_s.empty?)
          else
            @inclusive.include?(ns.prefix) ||
              (included && utilized.include?(ns.prefix))
          end
        end
      end

      # The element's own prefix plus the prefixes of its in-node-set
      # attributes (xml:* excluded — the XML namespace never renders).
      def visibly_utilized_prefixes(element)
        prefixes = []
        prefixes << element.prefix if element.prefix && !element.prefix.empty?
        element.attribute_nodes.each do |attr|
          next unless attr.in_node_set?
          next if attr.xml_base?
          next if attr.name == "xml:base"

          p = attr.prefix.to_s
          prefixes << p unless p.empty? || p == "xmlns"
        end
        prefixes.uniq
      end

      # The exclusive law replaces C14N's render-all selection.
      # (the `ns` param name is the file's shared vocabulary)
      def should_skip_namespace?(ns, elem, parent_element) # rubocop:disable Naming/MethodParameterName
        return true if ns.xml_namespace?

        namespace_declared_by_ancestor?(ns, elem, parent_element)
      end

      # An ancestor has rendered the binding iff the OUTPUT namespace
      # state at the element already binds the prefix to the same URI.
      # The output state is not readable off the source's in-scope
      # arrays: in exclusive mode a rendered ancestor emits only what
      # it visibly utilizes (or the inclusive list names), omitted
      # ancestors render nothing, and an empty-default undeclaration
      # (xmlns="") resets the default binding for descendants
      # (merlin-c14n-two-09/18/26). output_bindings computes what each
      # rendered ancestor emitted, top-down along the rendered chain.
      def namespace_declared_by_ancestor?(namespace_node, _element, parent_element)
        return false unless parent_element

        output_bindings(parent_element)[namespace_node.prefix.to_s] == namespace_node.uri
      end

      def output_bindings(element)
        return {} unless element

        cache = (@output_bindings ||= {}.compare_by_identity)
        cached = cache[element]
        return cached if cached

        parent = nearest_rendered_ancestor(element)
        state = output_bindings(parent).dup
        renderable = renderable_namespaces(element)
        if should_emit_empty_default_namespace?(element, renderable, parent)
          state[""] = nil
        end
        renderable.each { |ns| state[ns.prefix.to_s] = ns.uri }
        cache[element] = state
      end

      # The nearest ancestor element that is in the node-set (rendered);
      # omitted ancestors between it and the child render nothing.
      def nearest_rendered_ancestor(element)
        ancestor = element.parent
        while ancestor
          return ancestor if ancestor.node_type == :element && ancestor.in_node_set?

          ancestor = ancestor.parent
        end
        nil
      end

      # The empty-default emission law. With #default in the
      # InclusiveNamespaces PrefixList the C14N rule applies (base
      # behavior: the element is in the node-set and its nearest
      # ancestor in the node-set has a default namespace node in the
      # node-set). Without #default the exclusive law (REC §3):
      # output xmlns="" iff E visibly utilizes the default namespace
      # (it has no namespace prefix), E has no default namespace node
      # in the node-set, and the nearest output ancestor of E that
      # visibly utilizes the default namespace has a default namespace
      # node in the node-set.
      def should_emit_empty_default_namespace?(element, namespaces,
                                               parent_element)
        return super if @inclusive_default
        return false unless element.in_node_set?
        return false if namespaces.any?(&:default_namespace?)
        return false unless element.prefix.to_s.empty?

        ancestor = parent_element
        while ancestor
          if ancestor.prefix.to_s.empty?
            return ancestor.namespace_nodes.any? do |ns|
              ns.default_namespace? && ns.in_node_set? && !ns.uri.to_s.empty?
            end
          end
          ancestor = nearest_rendered_ancestor(ancestor)
        end
        false
      end
    end
  end
end
