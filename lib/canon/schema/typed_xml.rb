# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName

module Canon
  module Schema
    # One attribute of a typed XML instance.
    class XMLTypedAttribute
      attr_reader :name, :namespace_uri, :qname, :path, :value, :raw_value,
                  :schema_node, :datatype, :value_space, :violations

      def initialize(name:, namespace_uri:, qname:, path:, value:, raw_value:,
                     schema_node:, datatype:, value_space:, violations: [],
                     defaulted: false)
        @name = name
        @namespace_uri = namespace_uri
        @qname = qname
        @path = path
        @value = value
        @raw_value = raw_value
        @schema_node = schema_node
        @datatype = datatype
        @value_space = value_space
        @violations = Array(violations).freeze
        @defaulted = defaulted ? true : false
        freeze
      end

      def defaulted?
        @defaulted
      end

      def present?
        !@defaulted
      end

      def valid?
        @violations.empty?
      end
    end

    # One element of a typed XML instance, carrying its governing schema
    # declaration, attributes, child elements, typed simple value and
    # local validity annotations.
    class XMLTypedNode
      attr_reader :name, :namespace_uri, :prefix, :path, :schema_node,
                  :datatype, :value_space, :value, :raw_value, :text,
                  :attributes, :children, :xsi_type, :substitution_head,
                  :violations, :namespaces

      def initialize(name:, namespace_uri:, prefix:, path:, schema_node:,
                     datatype:, value_space:, value:, raw_value:, text:,
                     attributes:, children:, violations: [],
                     xsi_type: nil, substitution_head: nil, nilled: false,
                     defaulted: false, mixed: false, namespaces: {})
        @name = name
        @namespace_uri = namespace_uri
        @prefix = prefix
        @path = path
        @schema_node = schema_node
        @datatype = datatype
        @value_space = value_space
        @value = value
        @raw_value = raw_value
        @text = text
        @attributes = attributes.freeze
        @children = children.freeze
        @violations = Array(violations).freeze
        @namespaces = namespaces.freeze
        @xsi_type = xsi_type
        @substitution_head = substitution_head
        @nilled = nilled ? true : false
        @defaulted = defaulted ? true : false
        @mixed = mixed ? true : false
        freeze
      end

      def qname
        @prefix.nil? || @prefix.empty? ? @name : "#{@prefix}:#{@name}"
      end

      def nilled?
        @nilled
      end

      def defaulted?
        @defaulted
      end

      def mixed?
        @mixed
      end

      def valid?
        @violations.empty?
      end

      def attribute(name)
        @attributes[name.to_s]
      end

      def child_elements(name = nil)
        return @children if name.nil?

        @children.select { |child| child.name == name.to_s }
      end

      def simple?
        @children.empty?
      end
    end

    # A schema-typed XML instance document.
    class XMLTypedDocument
      attr_reader :schema, :root, :violations

      def initialize(schema:, root:, violations: nil)
        @schema = schema
        @root = root
        @violations = (violations || collect_violations(root)).freeze
        freeze
      end

      def format
        :xml
      end

      def valid?
        @violations.empty?
      end

      def node_at(path)
        return @root if path.nil? || path.empty? || path == @root.path

        find_node(@root, path)
      end

      private

      def collect_violations(node)
        list = node.violations.dup
        node.attributes.each_value { |attr| list.concat(attr.violations) }
        node.children.each { |child| list.concat(collect_violations(child)) }
        list
      end

      def find_node(node, path)
        return node if node.path == path

        node.children.each do |child|
          found = find_node(child, path)
          return found if found
        end
        nil
      end
    end

    # Builds a typed XML instance graph from an XML document and an XML
    # Schema IR (XSD, DTD or RELAX NG). The builder never rewrites the
    # document; it annotates elements/attributes with schema
    # declarations and validity violations.
    class TypedXML
      XSI_NS = "http://www.w3.org/2001/XMLSchema-instance"
      XML_NS = "http://www.w3.org/XML/1998/namespace"
      IDENTITY_KINDS = %i[id xml_id].freeze
      WILDCARD_KINDS = %i[wildcard any].freeze
      KEY_IDENTITY_KINDS = %i[key unique keyref].freeze

      def self.build(source, schema)
        ir = coerce_schema(schema)
        Builder.new(ir).build(source)
      end

      def self.coerce_schema(schema)
        case schema
        when IR then schema
        when Node then IR.new(dialect: "inline", root: schema)
        when String then XMLSchema.load(schema)
        else
          raise InvalidSchemaError,
                "XML schema must be an IR, Node or XML schema String, " \
                "got #{schema.class}"
        end
      end

      # Builds one typed XML document.
      class Builder
        def initialize(schema_ir)
          @ir = schema_ir
          @id_values = {}
        end

        def build(source)
          element = root_element(source)
          schema_node = root_schema_node(element)
          root = build_element(element, schema_node, path: "",
                                                     index: 0,
                                                     substitution_head: nil)
          XMLTypedDocument.new(schema: @ir, root: root)
        end

        private

        def root_element(source)
          case source
          when String
            document = Canon::Xml::DataModel.from_xml(source)
            element_from_document(document)
          when Canon::Xml::Nodes::ElementNode
            source
          when Canon::Xml::Nodes::RootNode
            element_from_document(source)
          when Canon::Xml::Node
            element_from_document(source)
          else
            raise InvalidSchemaError,
                  "XML instance must be a String or XML node, got #{source.class}"
          end
        end

        def element_from_document(node)
          found = node.children.find do |child|
            child.is_a?(Canon::Xml::Nodes::ElementNode)
          end
          return found if found

          raise InvalidSchemaError, "XML document has no root element"
        end

        def root_schema_node(element)
          name = element.name
          node = @ir.root.properties[name]
          node ||= @ir.root.properties["start"] if @ir.root.properties.key?("start")
          node ||= @ir.definition(name)
          return resolve_schema_node(node) if node

          Node.new(kind: :any, name: name, path: "/#{name}",
                   metadata: { undeclared_root: true })
        end

        def resolve_schema_node(node, depth = 0)
          return node if node.nil? || depth > 64

          node = resolve_ref_node(node, depth) if node.kind == :ref
          return resolve_ref_node(node, depth) if node.kind == :ref

          if node.metadata[:ref].is_a?(String)
            local = local_part(node.metadata[:ref])
            target = @ir.root.properties[local] ||
              @ir.definition("element/#{local}") || @ir.definition(local)
            if target
              base = resolve_schema_node(target, depth + 1)
              return merge_element_with_base(node, base)
            end
          end
          type_name = node.metadata[:type_local]
          type_attr = node.metadata[:type].to_s
          if type_name && !type_attr.start_with?("xs:")
            type_node = find_definition(type_name)
            if type_node &&
                %i[complex_type simple_type].include?(type_node.kind)
              return merge_element_with_type(node, resolve_schema_node(type_node, depth + 1))
            end
          end
          if dtd_particle?(node)
            target = @ir.root.properties[node.name]
            if target
              base = resolve_schema_node(target, depth + 1)
              return merge_element_with_base(node, base)
            end
          end
          node
        end

        def dtd_particle?(node)
          @ir.dialect == "dtd" && node.kind == :element &&
            node.content_model.nil? && node.properties.empty? &&
            node.datatype.nil? && node.metadata[:dtd_content].nil? &&
            node.path.start_with?("/elements/") &&
            !node.path.start_with?("/elements/#{escape(node.name)}/")
        end

        def resolve_ref_node(node, depth)
          ref = node.ref.to_s
          target = if ref.start_with?("define:")
                     @ir.definition(ref.delete_prefix("define:"))
                   elsif ref.start_with?("#")
                     @ir.resolve_ref(ref)
                   else
                     find_definition(local_part(ref))
                   end
          return node unless target
          return resolve_schema_node(target, depth + 1) unless node.cardinality != Cardinality.new

          merge_element_with_base(node, resolve_schema_node(target, depth + 1))
        end

        def merge_element_with_base(occurrence, base)
          Node.new(
            kind: :element,
            name: occurrence.name || base.name,
            path: occurrence.path || base.path,
            children: base.children,
            properties: occurrence.properties.empty? ? base.properties : base.properties.merge(occurrence.properties),
            content_model: occurrence.content_model || base.content_model,
            cardinality: occurrence.cardinality,
            nillable: occurrence.nillable? || base.nillable?,
            default: if occurrence.default?
                       occurrence.default_value
                     else
                       (base.default? ? base.default_value : UNDEFINED)
                     end,
            fixed: if occurrence.fixed?
                     occurrence.fixed_value
                   else
                     (base.fixed? ? base.fixed_value : UNDEFINED)
                   end,
            enum: occurrence.enum || base.enum,
            facets: (base.facets || {}).merge(occurrence.facets || {}),
            datatype: occurrence.datatype || base.datatype,
            value_space: occurrence.value_space || base.value_space ||
              base.datatype&.value_space || occurrence.datatype&.value_space,
            identities: merge_identities(occurrence.identities, base.identities),
            ordering: occurrence.ordering || base.ordering,
            metadata: base.metadata.merge(occurrence.metadata),
          )
        end

        def merge_element_with_type(element, type_node)
          metadata = type_node.metadata.merge(element.metadata)
          metadata[:mixed] = true if type_node.metadata[:mixed] && !element.metadata[:mixed_explicit]
          identities = merge_identities(type_node.identities, element.identities)
          Node.new(
            kind: :element,
            name: element.name,
            path: element.path,
            children: type_node.children,
            properties: type_node.properties.merge(element.properties),
            content_model: type_node.content_model || element.content_model,
            cardinality: element.cardinality,
            nillable: element.nillable? || type_node.nillable?,
            default: if element.default?
                       element.default_value
                     else
                       (type_node.default? ? type_node.default_value : UNDEFINED)
                     end,
            fixed: if element.fixed?
                     element.fixed_value
                   else
                     (type_node.fixed? ? type_node.fixed_value : UNDEFINED)
                   end,
            enum: element.enum || type_node.enum,
            facets: (type_node.facets || {}).merge(element.facets || {}),
            datatype: element.datatype || type_node.datatype,
            value_space: type_node.value_space || type_node.datatype&.value_space ||
              element.value_space || element.datatype&.value_space,
            identities: identities,
            ordering: element.ordering || type_node.ordering,
            metadata: metadata,
          )
        end

        def merge_identities(first, second)
          seen = {}
          result = []
          (first + second).each do |identity|
            next if seen[identity]

            seen[identity] = true
            result << identity
          end
          result
        end

        def find_definition(name)
          return nil if name.nil? || name.empty?

          @ir.definition(name) ||
            @ir.definition("complexType/#{name}") ||
            @ir.definition("simpleType/#{name}") ||
            @ir.definition("element/#{name}")
        end

        def build_element(xml_element, schema_node, path:, index:,
                          substitution_head:)
          schema = schema_node.is_a?(Node) ? schema_node : Node.new(kind: :element, name: xml_element.name)
          schema = resolve_schema_node(schema)
          element_path = path.empty? ? "/#{xml_element.name}" : "#{path}/#{xml_element.name}[#{index}]"
          violations = []
          if schema.metadata[:undeclared_root]
            violations << violation(element_path, schema.path, :unexpectedElement,
                                    "root element '#{xml_element.name}' is not declared by the schema")
          end
          namespaces = namespace_map(xml_element)
          xsi_type, schema, violations = apply_xsi_type(xml_element, schema, namespaces, element_path, violations)
          attributes, = build_attributes(xml_element, schema, namespaces, element_path, violations)
          nilled = xsi_nil?(xml_element)
          text = element_text(xml_element)
          children, child_violations = build_children(
            xml_element, schema, namespaces, element_path, nilled,
            attributes, violations, substitution_head
          )
          violations.concat(child_violations)
          value, raw_value, defaulted, mixed = build_value(
            schema, text, children, nilled, namespaces, element_path, violations
          )
          datatype = schema.datatype
          value_space = schema.value_space || schema.datatype&.value_space
          if raw_value.is_a?(String) && value_space && !nilled && value_space.kind != :any
            validation = Canon::Schema::ValueComparator.validate_lexical(
              raw_value, schema, namespaces: namespaces
            )
          end
          Array(validation).each do |keyword, message|
            violations << violation(element_path, schema.path, keyword, message)
          end
          XMLTypedNode.new(
            name: xml_element.name,
            namespace_uri: xml_element.namespace_uri,
            prefix: xml_element.prefix,
            path: element_path,
            schema_node: schema,
            datatype: datatype,
            value_space: value_space,
            value: value,
            raw_value: raw_value,
            text: text,
            attributes: attributes,
            children: children,
            violations: dedupe_violations(violations),
            xsi_type: xsi_type,
            substitution_head: substitution_head,
            nilled: nilled,
            defaulted: defaulted,
            mixed: mixed,
            namespaces: namespaces,
          )
        end

        def apply_xsi_type(xml_element, schema, namespaces, path, violations)
          attr = xml_element.attribute_nodes.find do |attribute|
            attribute.namespace_uri == XSI_NS && attribute.local_name == "type"
          end
          return [nil, schema, violations] unless attr

          display = attr.value.to_s.strip
          prefix, local = split_qname(display)
          uri = prefix.empty? ? (namespaces[""] || namespaces[nil]) : namespaces[prefix]
          if prefix.empty? || uri
            type_node = find_definition(local)
            if type_node
              merged = merge_element_with_type(schema, type_node)
              merged = Node.new(
                kind: merged.kind, name: merged.name, path: merged.path,
                children: merged.children, properties: merged.properties,
                content_model: merged.content_model, cardinality: merged.cardinality,
                nillable: merged.nillable?, default: merged.default? ? merged.default_value : UNDEFINED,
                fixed: merged.fixed? ? merged.fixed_value : UNDEFINED,
                enum: merged.enum, facets: merged.facets, datatype: merged.datatype,
                value_space: merged.value_space, identities: merged.identities,
                ordering: merged.ordering, metadata: merged.metadata.merge(xsi_type: local)
              )
              return [local, merged, violations]
            end
          end
          violations << violation(path, schema.path, :xsiType,
                                  "unresolved xsi:type #{display.inspect}")
          [display, schema, violations]
        end

        def build_attributes(xml_element, schema, namespaces, element_path, violations)
          result = {}
          normalized = {}
          xml_element.attribute_nodes.each do |attribute|
            next if attribute.namespace_uri == XSI_NS

            name = attribute.local_name
            next if attribute.namespace_uri == "http://www.w3.org/2000/xmlns/"

            attr_schema = schema.properties[name]
            attr_schema = resolve_attribute_schema(attr_schema)
            if attr_schema.nil?
              if attribute.namespace_uri == XML_NS
                attr_schema = xml_namespace_attribute_schema(name)
              elsif schema.metadata[:any_attribute] || schema.metadata[:anyAttribute]
                attr_schema = Node.new(kind: :attribute, name: name,
                                       path: "#{schema.path}/@#{name}")
              else
                violations << violation("#{element_path}/@#{name}", schema.path,
                                        :unexpectedAttribute,
                                        "unexpected attribute '#{name}'")
                attr_schema = Node.new(kind: :attribute, name: name,
                                       path: "#{schema.path}/@#{name}")
              end
            elsif attribute.namespace_uri == XML_NS && name == "id" &&
                attr_schema.metadata[:identity_kind].nil?
              attr_schema = require_attr_identity(attr_schema, :xml_id)
            end
            typed = build_attribute(attribute, attr_schema, namespaces, element_path, violations)
            result[name] = typed
            normalized[name] = typed
            register_id_value(typed, element_path, violations)
          end

          schema.properties.each do |name, attr_schema|
            next if result.key?(name)

            resolved = resolve_attribute_schema(attr_schema)
            next unless resolved
            next if resolved.cardinality.max.zero?

            if resolved.default? || resolved.fixed?
              default_raw = resolved.fixed? ? resolved.fixed_value : resolved.default_value
              synthetic = Canon::Xml::Nodes::AttributeNode.new(
                name: name, value: default_raw.to_s,
                namespace_uri: resolved.metadata[:namespace]
              )
              typed = build_attribute(synthetic, resolved, namespaces, element_path, violations, defaulted: true)
              result[name] = typed
              register_id_value(typed, element_path, violations)
            elsif resolved.cardinality.required?
              violations << violation("#{element_path}/@#{name}", resolved.path,
                                      :required, "required attribute '#{name}' is missing")
            end
          end
          [result, normalized]
        end

        def resolve_attribute_schema(node)
          return nil unless node

          if node.kind == :ref && node.ref
            target = find_definition(local_part(node.ref))
            node = target if target
          elsif node.metadata[:ref]
            local = local_part(node.metadata[:ref])
            target = @ir.definition("attribute/#{local}") || find_definition(local)
            node = target if target
          end
          if node.kind == :attribute && node.datatype.nil? && node.metadata[:type_local]
            target = find_definition(node.metadata[:type_local])
            if target && target.kind == :simple_type
              return Node.new(kind: :attribute, name: node.name, path: node.path,
                              cardinality: node.cardinality, default: node.default? ? node.default_value : UNDEFINED,
                              fixed: node.fixed? ? node.fixed_value : UNDEFINED,
                              enum: node.enum || target.enum,
                              facets: target.facets.merge(node.facets),
                              datatype: target.datatype, value_space: target.value_space,
                              identities: node.identities, metadata: node.metadata)
            end
          end
          if node.kind == :attribute && node.datatype.nil? && node.properties.empty? && node.metadata[:type_local]
            target = find_definition(node.metadata[:type_local])
            if target && target.kind == :simple_type
              return Node.new(kind: :attribute, name: node.name, path: node.path,
                              cardinality: node.cardinality, default: node.default? ? node.default_value : UNDEFINED,
                              fixed: node.fixed? ? node.fixed_value : UNDEFINED,
                              enum: node.enum || target.enum,
                              facets: target.facets.merge(node.facets),
                              datatype: target.datatype, value_space: target.value_space,
                              identities: node.identities, metadata: node.metadata)
            end
          end
          node
        end

        def xml_namespace_attribute_schema(name)
          datatype = if name == "id"
                       Canon::Schema::XMLSchema::Support.build_builtin_datatype("ID")
                     else
                       Canon::Schema::XMLSchema::Support.build_builtin_datatype("token")
                     end
          Node.new(kind: :attribute, name: name, path: "/xml/#{name}",
                   datatype: datatype,
                   identities: name == "id" ? [Identity.new(kind: :xml_id, name: name, fields: ["@xml:id"])] : [],
                   metadata: { namespace: XML_NS, identity_kind: name == "id" ? :xml_id : nil })
        end

        def require_attr_identity(attr_schema, _kind)
          Node.new(kind: :attribute, name: attr_schema.name, path: attr_schema.path,
                   cardinality: attr_schema.cardinality,
                   default: attr_schema.default? ? attr_schema.default_value : UNDEFINED,
                   fixed: attr_schema.fixed? ? attr_schema.fixed_value : UNDEFINED,
                   enum: attr_schema.enum, facets: attr_schema.facets,
                   datatype: attr_schema.datatype, value_space: attr_schema.value_space,
                   identities: [Identity.new(kind: :xml_id, name: "id", fields: ["@xml:id"])],
                   metadata: attr_schema.metadata.merge(namespace: XML_NS, identity_kind: :xml_id))
        end

        def build_attribute(attribute, attr_schema, namespaces, element_path, violations, defaulted: false)
          name = attribute.local_name
          attribute_path = "#{element_path}/@#{name}"
          raw = attribute.value.to_s
          if attr_schema.fixed? && raw != attr_schema.fixed_value.to_s
            violations << violation(attribute_path, attr_schema.path, :fixed,
                                    "attribute '#{name}' does not equal fixed value")
          end
          space = Canon::Schema::ValueComparator.space_for(attr_schema)
          canonical = if space && space.kind != :any
                        Canon::Schema::ValueComparator.canonicalize(
                          raw, space, node: attr_schema,
                                      namespaces: namespaces, lexical: true
                        )
                      end
          typed_value = canonical&.ok ? canonical.value : raw
          attr_violations = Canon::Schema::ValueComparator.validate_lexical(
            raw, attr_schema, namespaces: namespaces
          ).map do |keyword, message|
            violation(attribute_path, attr_schema.path, keyword, message)
          end
          XMLTypedAttribute.new(
            name: name,
            namespace_uri: attribute.namespace_uri,
            qname: attribute.qname,
            path: attribute_path,
            value: typed_value,
            raw_value: raw,
            schema_node: attr_schema,
            datatype: attr_schema.datatype,
            value_space: space,
            violations: attr_violations,
            defaulted: defaulted,
          )
        end

        def register_id_value(typed, element_path, violations)
          return unless typed.schema_node.identities.any? do |id|
            IDENTITY_KINDS.include?(id.kind)
          end

          value = typed.raw_value.to_s
          return if value.empty?

          if @id_values[value]
            violations << violation(element_path, typed.schema_node.path, :identity,
                                    "duplicate ID value '#{value}'")
          else
            @id_values[value] = true
          end
        end

        def xsi_nil?(xml_element)
          attr = xml_element.attribute_nodes.find do |attribute|
            attribute.namespace_uri == XSI_NS && attribute.local_name == "nil"
          end
          return false unless attr

          %w[true 1].include?(attr.value.to_s.strip)
        end

        def xsi_nil_attribute?(xml_element)
          xml_element.attribute_nodes.find do |attribute|
            attribute.namespace_uri == XSI_NS && attribute.local_name == "nil"
          end
        end

        def element_text(xml_element)
          xml_element.children.grep(Canon::Xml::Nodes::TextNode).map(&:value).join
        end

        def build_children(xml_element, schema, _namespaces, element_path, nilled,
                           _attributes, violations, _parent_substitution)
          child_elements = xml_element.children.grep(Canon::Xml::Nodes::ElementNode)
          model = schema.content_model
          entries = []
          choice_groups = {}
          flatten_model(model, entries, choice_groups) if model

          if nilled && child_elements.any?
            violations << violation(element_path, schema.path, :nil,
                                    "xsi:nil element has element content")
          end

          counts = Hash.new(0)
          order_seen = []
          per_name_index = Hash.new(0)
          child_nodes = []
          child_elements.each do |child|
            entry, substitution_head, actual_schema = find_branch(schema, entries, child.name)
            if entry.nil?
              violations << violation("#{element_path}/#{child.name}",
                                      schema.path, :unexpectedElement,
                                      "unexpected element '#{child.name}'")
              actual_schema ||= Node.new(kind: :any, path: "#{schema.path}/#{child.name}")
              nil
            else
              actual_schema ||= resolve_schema_node(entry[:node])
              if substitution_head
                actual_schema = merge_element_with_base(entry[:node], actual_schema)
              end
              counts[entry[:object_id]] += 1
              choice_groups[entry[:choice_id]][:count] += 1 if entry[:choice_id]
              order_seen << [entry[:order], child.name]
              entry
            end
            per_name_index[child.name] += 1
            child_idx = per_name_index[child.name]
            child_schema = actual_schema || entry&.fetch(:node, nil) ||
              Node.new(kind: :any, path: "#{schema.path}/#{child.name}")
            child_node = build_element(child, child_schema,
                                       path: element_path,
                                       index: child_idx,
                                       substitution_head: substitution_head)
            child_nodes << child_node
          end

          validate_occurrences(entries, choice_groups, counts, order_seen,
                               schema, element_path, violations)
          validate_identities(schema, child_nodes, element_path, violations)
          [child_nodes, []]
        end

        # Flattens a content model into ordered element/wildcard entries
        # with choice groups.
        def flatten_model(model, entries, choice_groups, choice_id: nil,
                          unordered: false)
          return unless model

          unordered ||= model.kind == :all
          model_min = model.cardinality.min
          model_max = model.cardinality.max
          if model.kind == :choice
            choice_id ||= "choice-#{choice_groups.length + 1}"
            choice_groups[choice_id] ||= {
              count: 0, min: model_min, max: model_max,
              cardinality: model.cardinality
            }
            model.children.each do |child|
              flatten_child(child, entries, choice_groups,
                            order: entries.length,
                            choice_id: choice_id, unordered: unordered)
            end
            return
          end

          model.children.each do |child|
            flatten_child(child, entries, choice_groups,
                          order: entries.length,
                          choice_id: choice_id, unordered: unordered)
          end
        end

        def flatten_child(child, entries, choice_groups, order:,
                          choice_id:, unordered:)
          if child.is_a?(ContentModel)
            flatten_model(child, entries, choice_groups, choice_id: choice_id,
                                                         unordered: unordered)
            return
          end
          case child.kind
          when :group, :group_ref, :mixed
            nested = child.content_model
            if nested
              flatten_model(nested, entries, choice_groups, choice_id: choice_id,
                                                            unordered: unordered ||
                                                                       nested.kind == :all)
            end
          when :wildcard
            entries << {
              kind: :wildcard, name: "*", node: child, order: order,
              choice_id: choice_id, unordered: unordered,
              cardinality: child.cardinality, object_id: entries.length
            }
          when :any
            entries << {
              kind: :any, name: "*", node: child, order: order,
              choice_id: choice_id, unordered: unordered,
              cardinality: child.cardinality, object_id: entries.length
            }
          when :text
            nil
          else
            next_name = child.name
            entries << {
              kind: :element, name: next_name, node: child, order: order,
              choice_id: choice_id, unordered: unordered,
              cardinality: child.cardinality, object_id: entries.length
            }
          end
        end

        def find_branch(_schema, entries, child_name)
          entry = entries.find do |candidate|
            candidate[:kind] == :element && candidate[:name] == child_name
          end
          if entry
            actual = @ir.root.properties[child_name]
            actual = resolve_schema_node(actual) if actual
            return [entry, nil, actual]
          end
          chain = substitution_chain(child_name)
          chain.each do |head|
            entry = entries.find do |candidate|
              candidate[:kind] == :element && candidate[:name] == head
            end
            next unless entry

            actual = @ir.root.properties[child_name]
            return [entry, head, actual ? resolve_schema_node(actual) : nil]
          end
          wildcard = entries.find do |candidate|
            WILDCARD_KINDS.include?(candidate[:kind])
          end
          if wildcard
            actual = @ir.root.properties[child_name]
            return [wildcard, nil, actual ? resolve_schema_node(actual) : nil]
          end
          [nil, nil, nil]
        end

        def substitution_chain(name)
          result = []
          current = name
          10.times do
            node = @ir.root.properties[current]
            head = node&.metadata&.fetch(:substitution_group_local, nil)
            break unless head && !result.include?(head)

            result << head
            current = head
          end
          result
        end

        def validate_occurrences(entries, choice_groups, counts, order_seen,
                                 schema, element_path, violations)
          choice_groups.each_value do |group|
            count = group[:count]
            if count < group[:min]
              violations << violation(element_path, schema.path, :choice,
                                      "content model choice requires at least #{group[:min]} branch")
            end
            if group[:max] && count > group[:max]
              violations << violation(element_path, schema.path, :choice,
                                      "content model choice allows at most #{group[:max]} branches")
            end
          end
          entries.each do |entry|
            next unless entry[:kind] == :element
            next if entry[:choice_id]

            count = counts[entry[:object_id]]
            card = entry[:cardinality]
            if count < card.min
              violations << violation(element_path, entry[:node].path, :required,
                                      "element '#{entry[:name]}' occurs #{count} times, minimum #{card.min}")
            end
            next unless card.max && count > card.max

            violations << violation(element_path, entry[:node].path, :maxOccurs,
                                    "element '#{entry[:name]}' occurs #{count} times, maximum #{card.max}")
          end
          return if entries.empty? || entries.first[:unordered]

          ordered = entries.select { |entry| entry[:kind] == :element }
          return if ordered.empty?

          last_order = -1
          order_seen.each do |order, name|
            if order < last_order
              violations << violation(element_path, schema.path, :order,
                                      "element '#{name}' is out of sequence order")
              break
            end
            last_order = order
          end
        end

        def validate_identities(schema, children, _element_path, violations)
          schema.identities.each do |identity|
            next unless KEY_IDENTITY_KINDS.include?(identity.kind)

            selector = selector_name(identity.selector)
            targets = if selector
                        children.select { |child| selector == "*" || child.name == selector }
                      else
                        children
                      end
            seen = {}
            targets.each do |child|
              values = identity.fields.map { |field| identity_field_value(child, field) }
              if identity.kind == :key && values.any?(&:nil?)
                violations << violation(child.path, schema.path, :identity,
                                        "key '#{identity.name}' field missing on '#{child.name}'")
                next
              end
              next if values.any?(&:nil?)

              key = values.join("|")
              if seen[key]
                violations << violation(child.path, schema.path, :identity,
                                        "duplicate #{identity.kind} value '#{key}' for '#{identity.name}'")
              else
                seen[key] = true
              end
            end
          end
        end

        def identity_field_value(node, field)
          text = field.to_s.strip
          return nil if text.empty?

          if text.start_with?("@")
            name = local_part(text.delete_prefix("@"))
            attr = node.attributes[name]
            return attr&.raw_value
          end
          segments = text.split("/")
          current = node
          segments.each_with_index do |segment, index|
            if segment.start_with?("@")
              attr = current.attributes[local_part(segment.delete_prefix("@"))]
              return attr&.raw_value
            end
            child = current.children.find { |item| item.name == local_part(segment) }
            return nil unless child

            current = child
            if index == segments.length - 1
              return current.text.to_s
            end
          end
          nil
        end

        def selector_name(selector)
          return nil if selector.nil? || selector.strip.empty?

          text = selector.to_s.strip
          text = text.delete_prefix(".//").delete_prefix("//")
          last = text.split("/").last.to_s
          return "*" if last == "*"

          local_part(last)
        end

        def build_value(schema, text, children, nilled, namespaces, element_path, violations)
          mixed = schema.metadata[:mixed] == true
          if nilled
            if !schema.nillable?
              violations << violation(element_path, schema.path, :nil,
                                      "xsi:nil is not allowed by a non-nillable declaration")
            end
            unless text.strip.empty? && children.empty?
              violations << violation(element_path, schema.path, :nil,
                                      "xsi:nil element has content")
            end
            return [nil, nil, false, mixed]
          end

          if schema.content_model.nil? || simple_content_model?(schema)
            raw = text
            defaulted = false
            if raw.strip.empty? && children.empty? && (schema.default? || schema.fixed?)
              raw = (schema.fixed? ? schema.fixed_value : schema.default_value).to_s
              defaulted = true
            end
            if schema.fixed? && raw != schema.fixed_value.to_s
              violations << violation(element_path, schema.path, :fixed,
                                      "value does not equal fixed value")
            end
            space = schema.value_space || schema.datatype&.value_space
            canonical = if space && space.kind != :any
                          Canon::Schema::ValueComparator.canonicalize(
                            raw, space, node: schema,
                                        namespaces: namespaces, lexical: true
                          )
                        end
            typed = canonical&.ok ? canonical.value : raw
            return [typed, raw, defaulted, mixed]
          end

          if !mixed && !text.strip.empty?
            violations << violation(element_path, schema.path, :text,
                                    "element-only content has non-whitespace text")
          end
          [nil, text, false, mixed]
        end

        def simple_content_model?(schema)
          model = schema.content_model
          return false unless model

          entries = []
          flatten_model(model, entries, {})
          entries.empty?
        end

        def namespace_map(element)
          map = { "xml" => XML_NS }
          element.namespace_nodes.each do |namespace|
            prefix = namespace.prefix.to_s
            map[prefix] = namespace.uri
            map[""] = namespace.uri if prefix.empty?
          end
          map
        rescue StandardError
          map
        end

        def split_qname(qname)
          text = qname.to_s
          if text.include?(":")
            prefix, local = text.split(":", 2)
            [prefix, local]
          else
            ["", text]
          end
        end

        def local_part(name)
          name.to_s.split(":").last
        end

        def escape(value)
          value.to_s.gsub("~", "~0").gsub("/", "~1")
        end

        def violation(path, schema_path, keyword, message)
          TypedViolation.new(path: path, schema_path: schema_path,
                             keyword: keyword, message: message)
        end

        def dedupe_violations(list)
          seen = {}
          list.each_with_object([]) do |item, out|
            key = [item.path, item.schema_path, item.keyword, item.message]
            next if seen[key]

            seen[key] = true
            out << item
          end
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName
