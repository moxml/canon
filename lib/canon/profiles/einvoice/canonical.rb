# frozen_string_literal: true

module Canon
  module Profiles
    module Einvoice
      # Deterministic canonical serialization for e-invoice documents.
      #
      # The canonical form guarantees:
      #
      # 1. *Canonical XML 1.1 bytes* — the returned string is the output
      #    of `Canon::Xml::C14n.canonicalize` (attribute order sorted,
      #    character escaping and namespace rendering per W3C C14N 1.1).
      # 2. *Namespace-prefix normalization* — prefixes are assigned from
      #    {Einvoice::PREFIXES} (or the `prefixes:` override) by
      #    namespace URI; the root element namespace is the default
      #    namespace; unknown namespaces receive `ns1`, `ns2`, ... in
      #    namespace-URI sort order. Unused namespace declarations are
      #    dropped, and all declarations are hoisted to the root element.
      #    Prefix-only and declaration-placement edits produce identical
      #    bytes.
      # 3. *Comments stripped by default* — `with_comments: false` is the
      #    default; `with_comments: true` preserves them.
      # 4. *Formatting-insensitive* — ignorable blank runs (indentation
      #    between elements, XML declaration changes) are pruned by the
      #    C14N data model; whitespace inside text content stays
      #    significant, as C14N prescribes.
      module Canonical
        # Prefix syntax: an NCName that is not reserved by XML.
        PREFIX_PATTERN = /\A[A-Za-z_][A-Za-z0-9._-]*\z/

        # Characters escaped in text content.
        TEXT_ESCAPES = {
          "&" => "&amp;",
          "<" => "&lt;",
          ">" => "&gt;",
          "\r" => "&#xD;",
        }.freeze

        # Characters escaped in attribute values.
        ATTR_ESCAPES = {
          "&" => "&amp;",
          "<" => "&lt;",
          ">" => "&gt;",
          '"' => "&quot;",
          "\t" => "&#x9;",
          "\n" => "&#xA;",
          "\r" => "&#xD;",
        }.freeze

        module_function

        # Canonicalizes an invoice document tree.
        #
        # @param tree [Canon::Xml::Nodes::RootNode] parsed document tree
        # @param with_comments [Boolean] keep comments (default false)
        # @param prefixes [Hash, nil] URI => prefix overrides
        # @return [String] deterministic UTF-8 canonical XML bytes
        def canonicalize(tree, with_comments: false, prefixes: nil)
          root = Einvoice.first_element(tree)
          raise Error, "Missing document root element" unless root

          registry = build_registry(prefixes)
          serialized = Serializer.new(
            tree, root, registry: registry, with_comments: with_comments
          ).serialize
          Canon::Xml::C14n.canonicalize(
            serialized, with_comments: with_comments
          )
        end

        # Builds the URI => prefix registry from {Einvoice::PREFIXES}
        # plus caller overrides, validating every prefix.
        def build_registry(overrides)
          registry = Einvoice::PREFIXES.dup
          return registry if overrides.nil?

          unless overrides.is_a?(Hash)
            raise InvalidPrefixError,
                  "prefixes must be a Hash of namespace URI => prefix"
          end
          overrides.each do |uri, prefix|
            uri = uri.to_s
            prefix = prefix.to_s
            validate_namespace_uri!(uri)
            validate_prefix!(prefix)
            registry[uri] = prefix
          end
          validate_registry!(registry)
          registry
        end

        def validate_namespace_uri!(uri)
          return unless uri.empty? || uri.match?(/[\s"'<>]/)

          raise InvalidPrefixError,
                "Invalid namespace URI for prefix registry: #{uri.inspect}"
        end

        def validate_prefix!(prefix)
          unless prefix.match?(PREFIX_PATTERN)
            raise InvalidPrefixError,
                  "Invalid canonical prefix: #{prefix.inspect}"
          end
          return unless prefix.downcase.start_with?("xml")

          raise InvalidPrefixError,
                "Reserved canonical prefix: #{prefix.inspect}"
        end

        def validate_registry!(registry)
          seen = {}
          registry.each do |uri, prefix|
            if seen.key?(prefix)
              raise InvalidPrefixError,
                    "Duplicate canonical prefix #{prefix.inspect} for " \
                    "#{seen[prefix]} and #{uri}"
            end
            seen[prefix] = uri
          end
        end

        # Serializes a parsed document tree with deterministic prefixes.
        # The output is well-formed XML with normalized prefixes,
        # declarations hoisted to the root and attributes sorted; the
        # final C14N 1.1 pass produces the canonical bytes.
        class Serializer
          def initialize(tree, root, registry:, with_comments:)
            @tree = tree
            @root = root
            @registry = registry
            @with_comments = with_comments
            @root_uri = normalize_uri(@root.namespace_uri)
            @used_prefixes = {}
            @counter = 1
            @element_prefixes = {}
            @attribute_prefixes = {}
            assign_prefixes
          end

          def serialize
            out = +""
            @tree.children.each { |child| write_document_node(child, out) }
            out
          end

          private

          def assign_prefixes
            @used_prefixes["xml"] = true
            @used_prefixes["xmlns"] = true
            @registry.each_value { |prefix| @used_prefixes[prefix] = true }
            element_uris = {}
            attribute_uris = {}
            collect_namespaces(@root, element_uris, attribute_uris)
            element_uris.keys.sort.each do |uri|
              next if [@root_uri, Einvoice::XML_NS].include?(uri)

              @element_prefixes[uri] = prefix_for(uri)
            end
            attribute_uris.keys.sort.each do |uri|
              next if uri == Einvoice::XML_NS

              @attribute_prefixes[uri] =
                if uri == @root_uri || !@element_prefixes.key?(uri)
                  prefix_for(uri)
                else
                  @element_prefixes[uri]
                end
            end
          end

          def prefix_for(uri)
            known = @registry[uri]
            return known if known

            loop do
              candidate = "ns#{@counter}"
              @counter += 1
              next if @used_prefixes.key?(candidate)

              @used_prefixes[candidate] = true
              return candidate
            end
          end

          def collect_namespaces(node, element_uris, attribute_uris)
            element_uris[normalize_uri(node.namespace_uri)] = true
            node.attribute_nodes.each do |attr|
              uri = normalize_uri(attr.namespace_uri)
              attribute_uris[uri] = true if uri
            end
            element_uris.delete(nil)
            node.children.each do |child|
              next unless child.is_a?(Canon::Xml::Nodes::ElementNode)

              collect_namespaces(child, element_uris, attribute_uris)
            end
          end

          def write_document_node(node, out)
            case node
            when Canon::Xml::Nodes::ElementNode
              write_element(node, nil, true, out)
            when Canon::Xml::Nodes::CommentNode
              write_comment(node, out)
            when Canon::Xml::Nodes::ProcessingInstructionNode
              write_pi(node, out)
            end
          end

          def write_element(node, parent_default, root_element, out)
            uri = normalize_uri(node.namespace_uri)
            declarations = {}
            default = if root_element
                        root_declarations.each do |prefix, ns|
                          declarations[prefix] = ns
                        end
                        @root_uri
                      else
                        element_default(uri, parent_default, declarations)
                      end
            qname = element_qname(uri, node.name)
            out << "<" << qname
            write_declarations(declarations, out)
            write_attributes(node, out)
            out << ">"
            node.children.each { |child| write_child(child, default, out) }
            out << "</" << qname << ">"
          end

          def element_default(uri, parent_default, declarations)
            if uri == parent_default
              parent_default
            elsif uri.nil?
              declarations[""] = ""
              nil
            elsif uri == @root_uri
              declarations[""] = @root_uri
              @root_uri
            else
              parent_default
            end
          end

          def root_declarations
            declarations = {}
            declarations[""] = @root_uri if @root_uri
            @element_prefixes.each do |uri, prefix|
              declarations[prefix] = uri
            end
            @attribute_prefixes.each do |uri, prefix|
              next if declarations[prefix] == uri
              if declarations.key?(prefix)
                raise InvalidPrefixError,
                      "Prefix #{prefix.inspect} maps to two namespaces"
              end

              declarations[prefix] = uri
            end
            declarations.sort_by { |prefix, _| prefix }
          end

          def write_declarations(declarations, out)
            declarations.each do |prefix, ns|
              out << if prefix.empty?
                       %( xmlns="#{escape_attr(ns)}")
                     else
                       %( xmlns:#{prefix}="#{escape_attr(ns)}")
                     end
            end
          end

          def write_attributes(node, out)
            attributes = node.attribute_nodes.sort_by do |attr|
              [normalize_uri(attr.namespace_uri).to_s, attr.name]
            end
            attributes.each do |attr|
              out << " " << attribute_qname(attr) << '="' <<
                escape_attr(attr.value.to_s) << '"'
            end
          end

          def write_child(node, default, out)
            case node
            when Canon::Xml::Nodes::ElementNode
              write_element(node, default, false, out)
            when Canon::Xml::Nodes::TextNode
              out << escape_text(node.value.to_s)
            when Canon::Xml::Nodes::CommentNode
              write_comment(node, out)
            when Canon::Xml::Nodes::ProcessingInstructionNode
              write_pi(node, out)
            end
          end

          def write_comment(node, out)
            return unless @with_comments

            out << "<!--" << node.value.to_s << "-->"
          end

          def write_pi(node, out)
            out << "<?" << node.target.to_s
            data = node.data.to_s
            out << " " << data unless data.empty?
            out << "?>"
          end

          def element_qname(uri, local)
            return local if uri.nil? || uri == @root_uri
            return "xml:#{local}" if uri == Einvoice::XML_NS

            prefix = @element_prefixes.fetch(uri) do
              raise Error, "Missing canonical prefix for namespace #{uri}"
            end
            "#{prefix}:#{local}"
          end

          def attribute_qname(attr)
            uri = normalize_uri(attr.namespace_uri)
            return attr.name if uri.nil?
            return "xml:#{attr.name}" if uri == Einvoice::XML_NS

            prefix = @attribute_prefixes.fetch(uri) do
              raise Error, "Missing canonical prefix for namespace #{uri}"
            end
            "#{prefix}:#{attr.name}"
          end

          def escape_text(value)
            value.gsub(/[&<>\r]/, TEXT_ESCAPES)
          end

          def escape_attr(value)
            value.gsub(/[&<>"\t\n\r]/, ATTR_ESCAPES)
          end

          def normalize_uri(uri)
            return nil if uri.nil?

            text = uri.to_s
            text.empty? ? nil : text
          end
        end
      end
    end
  end
end
