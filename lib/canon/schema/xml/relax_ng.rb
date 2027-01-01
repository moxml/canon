# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Naming/MethodParameterName

module Canon
  module Schema
    module XMLSchema
      # RELAX NG (XML syntax) schema reader producing the Schema IR:
      # elements, attributes, group (sequence), interleave (unordered
      # all), choice, cardinality wrappers, mixed content, datatype
      # library data patterns and named defines.
      module RelaxNG
        NAME_CLASS_NAMES = %w[name anyName nsName choice].freeze

        module_function

        # @param source [String] RELAX NG XML document text
        # @return [Canon::Schema::IR]
        def load(source)
          root = Support.parse_xml(source)
          namespace = Support.namespace_uri(root)
          unless [RELAXNG_NS, ""].include?(namespace)
            raise InvalidSchemaError,
                  "expected a RELAX NG schema document (root namespace " \
                  "#{namespace.inspect})"
          end
          Builder.new(root).build
        end

        # Builds the Schema IR from a RELAX NG document.
        class Builder
          def initialize(root)
            @root = root
            @metadata = {
              dialect: "relax_ng",
              target_namespace: Support.attr(root, "ns"),
              datatype_library: Support.attr(root, "datatypeLibrary"),
              unsupported: [],
            }
            @raw_defines = {}
            @define_nodes = {}
            @building = []
            @start_elements = []
            collect_defines(root)
          end

          def build
            definitions = {}
            @raw_defines.each_key do |name|
              definitions[name] = define_node(name)
            end
            start_raw = @start_elements.first
            start_node = if start_raw
                           build_pattern(start_raw,
                                         path: "/start",
                                         inherited_ns: @metadata[:target_namespace])
                         elsif pattern_root?(@root)
                           build_pattern(@root, path: "/start",
                                                inherited_ns: @metadata[:target_namespace])
                         end
            properties = {}
            if start_node
              properties["start"] = start_node
              if start_node.kind == :element && start_node.name
                properties[start_node.name] = start_node
              end
            end
            Support.build_ir(
              dialect: :relax_ng,
              properties: properties,
              definitions: definitions,
              metadata: @metadata,
            )
          end

          private

          def pattern_root?(node)
            namespace = Support.namespace_uri(node)
            return false unless [RELAXNG_NS, ""].include?(namespace)

            local = Support.local_name(node)
            local != "grammar"
          end

          def collect_defines(root)
            child_elements = Support.element_children(root)
            case Support.local_name(root)
            when "div"
              child_elements.each do |child|
                case Support.local_name(child)
                when "start"
                  @start_elements << support_start_pattern(child)
                when "define"
                  name = Support.attr(child, "name")
                  @raw_defines[name] = child if name
                when "div"
                  collect_defines(child)
                end
              end
            when "grammar"
              child_elements.each do |child|
                case Support.local_name(child)
                when "start"
                  @start_elements << support_start_pattern(child)
                when "define"
                  name = Support.attr(child, "name")
                  @raw_defines[name] = child if name
                when "div"
                  collect_defines(child)
                when "include", "externalRef"
                  note_unsupported(Support.local_name(child))
                end
              end
            when "start"
              @start_elements << support_start_pattern(root)
            else
              @start_elements << root
            end
          end

          def support_start_pattern(start_element)
            children = Support.element_children(start_element)
            if children.length == 1
              children.first
            else
              start_element
            end
          end

          def note_unsupported(message)
            @metadata[:unsupported] << message unless
              @metadata[:unsupported].include?(message)
          end

          def define_node(name)
            return @define_nodes[name] if @define_nodes.key?(name)

            raw = @raw_defines[name]
            return nil unless raw

            key = "define:#{name}"
            return Node.new(kind: :ref, ref: key, path: "/defines/#{escape(name)}") if
              @building.include?(key)

            @building << key
            begin
              children = Support.element_children(raw).reject do |child|
                Support.local_name(child) == "annotation"
              end
              path = "/defines/#{escape(name)}"
              @define_nodes[name] = if children.length == 1
                                      build_pattern(
                                        children.first,
                                        path: path,
                                        inherited_ns: @metadata[:target_namespace],
                                      )
                                    else
                                      nodes = children.map do |child|
                                        build_pattern(
                                          child,
                                          path: "#{path}/#{Support.local_name(child)}",
                                          inherited_ns: @metadata[:target_namespace],
                                        )
                                      end
                                      Node.new(
                                        kind: :group,
                                        name: name,
                                        path: path,
                                        content_model: ContentModel.new(
                                          kind: :sequence, children: nodes,
                                        ),
                                      )
                                    end
            ensure
              @building.pop
            end
            @define_nodes[name]
          end

          # Builds one pattern into a IR Node.
          def build_pattern(element, path:, inherited_ns: nil,
                            cardinality: nil)
            name = Support.local_name(element)
            case name
            when "element"
              build_element_pattern(element, path: path, inherited_ns: inherited_ns,
                                             cardinality: cardinality)
            when "attribute"
              build_attribute_pattern(element, path: path,
                                               cardinality: cardinality)
            when "group", "interleave", "choice"
              build_group_pattern(element, path: path,
                                           inherited_ns: inherited_ns,
                                           cardinality: cardinality)
            when "optional", "zeroOrMore", "oneOrMore"
              build_wrapper_pattern(element, path: path,
                                             inherited_ns: inherited_ns,
                                             cardinality: cardinality)
            when "mixed"
              build_mixed_pattern(element, path: path,
                                           inherited_ns: inherited_ns)
            when "empty"
              Node.new(kind: :empty, path: path, cardinality: occurrence(cardinality))
            when "text"
              Node.new(kind: :text, name: "#text", path: path,
                       cardinality: occurrence(cardinality))
            when "data"
              build_data_pattern(element, path: path,
                                          cardinality: cardinality)
            when "value"
              build_value_pattern(element, path: path,
                                           cardinality: cardinality)
            when "list"
              build_list_pattern(element, path: path, inherited_ns: inherited_ns)
            when "ref", "parentRef"
              ref_name = Support.attr(element, "name")
              Node.new(
                kind: :ref,
                name: ref_name,
                ref: "define:#{ref_name}",
                path: path,
                cardinality: occurrence(cardinality),
                metadata: { define: ref_name, parent_ref: name == "parentRef" },
              )
            when "anyName"
              Node.new(kind: :wildcard, name: "anyName", path: path,
                       cardinality: occurrence(cardinality))
            when "nsName"
              Node.new(kind: :wildcard, name: "nsName", path: path,
                       cardinality: occurrence(cardinality),
                       metadata: { namespace: inherited_ns })
            when "externalRef"
              note_unsupported("externalRef")
              Node.new(kind: :any, path: path)
            when "grammar"
              note_unsupported("nested grammar")
              Node.new(kind: :any, path: path)
            else
              note_unsupported("pattern #{name}")
              Node.new(kind: :any, path: path)
            end
          end

          def build_element_pattern(element, path:, inherited_ns: nil,
                                    cardinality: nil)
            ns = Support.attr(element, "ns") || inherited_ns
            name, wildcard_metadata = element_name(element, ns)
            attributes = {}
            nodes, mixed = parse_element_content(
              Support.element_children(element), path: path, ns: ns,
                                                 attributes: attributes
            )
            datatype, facets, enum_values, text_only = element_simple_content(
              nodes,
            )
            content_model = if text_only
                              nil
                            else
                              element_content_model(nodes, mixed, path)
                            end
            metadata = {
              namespace: ns,
              pattern_kind: :element,
              mixed: mixed,
            }.merge(wildcard_metadata)
            identities = []
            attributes.each_value do |attribute|
              attribute.identities.each { |identity| identities << identity }
            end
            Node.new(
              kind: :element,
              name: name,
              path: path,
              cardinality: occurrence(cardinality),
              content_model: content_model,
              properties: attributes,
              datatype: datatype,
              facets: facets,
              enum: enum_values,
              identities: identities,
              metadata: metadata,
            )
          end

          def element_name(element, ns)
            name_child = Support.element_children(element).find do |child|
              NAME_CLASS_NAMES.include?(Support.local_name(child))
            end
            if name_child && Support.local_name(name_child) == "name"
              [text_content(name_child), { name_class: :name }]
            elsif name_child && Support.local_name(name_child) == "choice"
              first_name = find_first_name(name_child)
              if first_name
                [first_name, { name_class: :choice }]
              else
                ["*", { wildcard: true, namespace: ns }]
              end
            elsif name_child
              ["*", { wildcard: true, namespace: ns }]
            else
              declared = Support.attr(element, "name")
              if declared
                [declared, { name_class: :name }]
              else
                ["*", { wildcard: true, namespace: ns }]
              end
            end
          end

          def name_class_pattern?(element)
            return true if Support.local_name(element) == "name"
            return false unless Support.local_name(element) == "choice"

            children = Support.element_children(element).reject do |child|
              Support.local_name(child) == "annotation"
            end
            children.any? && children.all? do |child|
              name_class_pattern?(child)
            end
          end

          def find_first_name(element)
            Support.element_children(element).each do |child|
              case Support.local_name(child)
              when "name"
                return text_content(child)
              when "choice"
                found = find_first_name(child)
                return found if found
              end
            end
            nil
          end

          def parse_element_content(elements, path:, ns:, attributes:,
                                    mixed_override: false)
            nodes = []
            mixed = mixed_override
            index = 0
            elements.each do |element|
              name = Support.local_name(element)
              child_path = "#{path}/#{name}"
              case name
              when "attribute"
                attribute = build_attribute_pattern(element, path: child_path)
                attributes[attribute.name] = attribute
              when "group", "interleave", "choice"
                next if name == "choice" && name_class_pattern?(element)

                sub_nodes, sub_mixed = parse_element_content(
                  Support.element_children(element), path: child_path,
                                                     ns: ns, attributes: attributes
                )
                mixed ||= sub_mixed
                next if sub_nodes.empty?

                kind = case name
                       when "interleave" then :all
                       when "choice" then :choice
                       else :sequence
                       end
                cm = ContentModel.new(kind: kind, children: sub_nodes)
                nodes << Node.new(
                  kind: :group,
                  name: name,
                  path: child_path,
                  content_model: cm,
                  cardinality: Cardinality.new(min: 1, max: 1),
                  metadata: { pattern_kind: kind, wrapper: true },
                )
              when "optional", "zeroOrMore", "oneOrMore"
                card = wrapper_occurrence(name)
                inner_nodes, inner_mixed = parse_element_content(
                  Support.element_children(element), path: child_path,
                                                     ns: ns, attributes: attributes
                )
                mixed ||= inner_mixed
                inner_nodes.each do |inner|
                  nodes << with_cardinality(inner, card)
                end
                if Support.element_children(element).any? do |inner|
                  Support.local_name(inner) == "attribute"
                end
                  Support.element_children(element).each do |inner_child|
                    next unless Support.local_name(inner_child) == "attribute"

                    attribute = build_attribute_pattern(
                      inner_child, path: "#{child_path}/attribute",
                                   cardinality: card
                    )
                    attributes[attribute.name] = attribute
                  end
                end
              when "mixed"
                sub_nodes, = parse_element_content(
                  Support.element_children(element), path: child_path,
                                                     ns: ns, attributes: attributes
                )
                mixed = true
                nodes.concat(sub_nodes)
                unless has_text_node?(nodes)
                  nodes << Node.new(kind: :text, name: "#text",
                                    path: "#{child_path}/text")
                end
              when "empty"
                next
              when "anyName", "nsName", "name"
                next
              when "ref", "parentRef", "element", "text", "data", "value",
                   "list"
                node = build_pattern(element, path: child_path,
                                              inherited_ns: ns)
                nodes << node
              when "annotation"
                next
              else
                note_unsupported("element child #{name}")
              end
              index += 1
            end
            [nodes, mixed]
          end

          def has_text_node?(nodes)
            nodes.any? do |node|
              node.is_a?(Node) &&
                (node.kind == :text ||
                  (node.content_model && has_text_node?(node.content_model.children)))
            end
          end

          def element_simple_content(nodes)
            return [nil, {}, nil, false] unless nodes.length == 1

            node = nodes.first
            case node.kind
            when :text
              datatype = Support.build_builtin_datatype("string")
              [datatype, {}, nil, true]
            when :data
              [node.datatype, node.facets, node.enum, true]
            when :value
              [node.datatype, node.facets, node.enum, true]
            when :group
              if node.metadata[:wrapper] && node.content_model &&
                  node.content_model.children.length == 1
                element_simple_content(node.content_model.children)
              else
                [nil, {}, nil, false]
              end
            else
              [nil, {}, nil, false]
            end
          end

          def element_content_model(nodes, _mixed, _path)
            return nil if nodes.empty?

            if nodes.length == 1 && nodes.first.kind == :group &&
                nodes.first.metadata[:wrapper]
              group = nodes.first
              model = group.content_model
              return ContentModel.new(
                kind: model.kind,
                children: model.children,
                cardinality: group.cardinality,
              )
            end

            ContentModel.new(kind: :sequence, children: nodes)
          end

          def build_group_pattern(element, path:, inherited_ns: nil,
                                  cardinality: nil)
            name = Support.local_name(element)
            kind = case name
                   when "interleave" then :all
                   when "choice" then :choice
                   else :sequence
                   end
            children = Support.element_children(element).reject do |child|
              Support.local_name(child) == "annotation"
            end.map do |child|
              build_pattern(child, path: "#{path}/#{Support.local_name(child)}",
                                   inherited_ns: inherited_ns)
            end
            Node.new(
              kind: :group,
              name: name,
              path: path,
              cardinality: occurrence(cardinality),
              content_model: ContentModel.new(
                kind: kind,
                children: children,
                cardinality: occurrence(cardinality),
              ),
              metadata: { pattern_kind: kind },
            )
          end

          def build_wrapper_pattern(element, path:, inherited_ns: nil,
                                    cardinality: nil)
            name = Support.local_name(element)
            card = wrapper_occurrence(name)
            children = Support.element_children(element).reject do |child|
              Support.local_name(child) == "annotation"
            end
            if children.length == 1
              build_pattern(children.first,
                            path: "#{path}/#{Support.local_name(children.first)}",
                            inherited_ns: inherited_ns,
                            cardinality: card)
            else
              nodes = children.map do |child|
                build_pattern(child, path: "#{path}/#{Support.local_name(child)}",
                                     inherited_ns: inherited_ns,
                                     cardinality: card)
              end
              Node.new(
                kind: :group,
                path: path,
                cardinality: occurrence(cardinality),
                content_model: ContentModel.new(kind: :sequence,
                                                children: nodes,
                                                cardinality: card),
                metadata: { pattern_kind: :sequence },
              )
            end
          end

          def build_mixed_pattern(element, path:, inherited_ns: nil)
            children = Support.element_children(element).reject do |child|
              Support.local_name(child) == "annotation"
            end.map do |child|
              build_pattern(child, path: "#{path}/#{Support.local_name(child)}",
                                   inherited_ns: inherited_ns)
            end
            unless has_text_node?(children)
              children << Node.new(kind: :text, name: "#text",
                                   path: "#{path}/text")
            end
            Node.new(
              kind: :mixed,
              path: path,
              content_model: ContentModel.new(kind: :sequence,
                                              children: children),
              metadata: { mixed: true },
            )
          end

          def build_attribute_pattern(element, path:, cardinality: nil)
            ns = Support.attr(element, "ns")
            raw_name = Support.attr(element, "name") ||
              attribute_name_child(element)
            raw_name ||= "*"
            name = raw_name
            if raw_name.to_s.include?(":")
              prefix, local = Support.split_qname(raw_name)
              if prefix == "xml"
                ns ||= XML_NS
                name = local
              end
            end
            if ns == XML_NS && name == "id"
              metadata_identity = :xml_id
            end
            datatype = nil
            facets = {}
            enum_values = nil
            fixed_value = nil
            Support.element_children(element).each do |child|
              case Support.local_name(child)
              when "data"
                data = build_data_pattern(child, path: "#{path}/data")
                datatype = data.datatype
                facets = data.facets
              when "value"
                value = build_value_pattern(child, path: "#{path}/value")
                datatype = value.datatype
                enum_values = value.enum
                fixed_value = value.metadata[:value]
              when "text"
                datatype = Support.build_builtin_datatype("string")
              when "list"
                list = build_list_pattern(child, path: "#{path}/list",
                                                 inherited_ns: nil)
                datatype = list.datatype
                facets = list.facets
              end
            end
            datatype ||= Support.build_builtin_datatype("string")
            metadata = {
              namespace: ns,
              pattern_kind: :attribute,
            }.compact
            metadata[:identity] = metadata_identity if metadata_identity
            identity_kind = metadata_identity ||
              attribute_identity_kind(datatype, name)
            identities = if identity_kind
                           [
                             Identity.new(kind: identity_kind, name: name,
                                          fields: ["@#{name}"]),
                           ]
                         else
                           []
                         end
            Node.new(
              kind: :attribute,
              name: name,
              path: path,
              cardinality: occurrence(cardinality || Cardinality.new(min: 1,
                                                                     max: 1)),
              datatype: datatype,
              facets: facets,
              enum: enum_values,
              default: fixed_value.nil? ? UNDEFINED : fixed_value,
              fixed: fixed_value.nil? ? UNDEFINED : fixed_value,
              identities: identities,
              metadata: metadata,
            )
          end

          def attribute_name_child(element)
            child = Support.element_children(element).find do |node|
              Support.local_name(node) == "name"
            end
            child ? text_content(child) : nil
          end

          def attribute_identity_kind(datatype, _name)
            case datatype&.name
            when "xs:ID" then :id
            when "xs:IDREF", "xs:IDREFS" then :idref
            end
          end

          def build_data_pattern(element, path:, cardinality: nil)
            library = datatype_library(element)
            type_name = Support.attr(element, "type") || "token"
            datatype = datatype_for(type_name, library)
            facets = param_facets(element)
            datatype = Support.with_facets(datatype, facets) if facets.any?
            Node.new(
              kind: :data,
              name: type_name,
              path: path,
              cardinality: occurrence(cardinality),
              datatype: datatype,
              facets: facets,
              metadata: {
                datatype_library: library,
                type: type_name,
              },
            )
          end

          def datatype_library(element)
            current = element
            while current.is_a?(Moxml::Element)
              value = Support.attr(current, "datatypeLibrary")
              return value if value

              parent = current.parent
              current = parent.is_a?(Moxml::Element) ? parent : nil
            end
            nil
          end

          def datatype_for(type_name, library)
            xsd_library = [XSD_DATATYPES_NS, XSD_NS].include?(library)
            if xsd_library || library.nil?
              builtin = Support.build_builtin_datatype(type_name)
              return builtin if builtin
            end
            Support.build_builtin_datatype("string")
          end

          def param_facets(element)
            Support.element_children(element).each_with_object({}) do |child, out|
              next unless Support.local_name(child) == "param"

              name = Support.attr(child, "name")
              next unless name

              value = text_content(child)
              converted = if name == "pattern"
                            value
                          else
                            Support.convert_facet_value(
                              name, value
                            )
                          end
              key = name.to_sym
              out[key] = if key == :enumeration
                           Array(out[key]) << converted
                         else
                           converted
                         end
            end
          end

          def build_value_pattern(element, path:, cardinality: nil)
            library = datatype_library(element)
            type_name = Support.attr(element, "type") || "token"
            datatype = datatype_for(type_name, library)
            value = text_content(element)
            Node.new(
              kind: :value,
              name: type_name,
              path: path,
              cardinality: occurrence(cardinality),
              datatype: datatype,
              enum: [value],
              metadata: { value: value, type: type_name,
                          datatype_library: library },
            )
          end

          def build_list_pattern(element, path:, inherited_ns: nil)
            children = Support.element_children(element).reject do |child|
              Support.local_name(child) == "annotation"
            end
            item = if children.first
                     build_pattern(
                       children.first,
                       path: "#{path}/#{Support.local_name(children.first)}",
                       inherited_ns: inherited_ns,
                     )
                   end
            item_space = item&.datatype&.value_space ||
              ValueSpace.new(kind: :token)
            datatype = Datatype.new(
              name: "list",
              derived_by: :list,
              value_space: ValueSpace.new(kind: :list, items: [item_space]),
            )
            Node.new(
              kind: :list,
              path: path,
              datatype: datatype,
              metadata: { pattern_kind: :list },
            )
          end

          def with_cardinality(node, cardinality)
            Node.new(
              kind: node.kind,
              name: node.name,
              path: node.path,
              types: node.types,
              children: node.children,
              properties: node.properties,
              content_model: node.content_model,
              cardinality: cardinality,
              nillable: node.nillable,
              default: node.default? ? node.default_value : UNDEFINED,
              fixed: node.fixed? ? node.fixed_value : UNDEFINED,
              enum: node.enum,
              const: node.const? ? node.const_value : UNDEFINED,
              facets: node.facets,
              datatype: node.datatype,
              value_space: node.value_space,
              identities: node.identities,
              ordering: node.ordering,
              required: node.required,
              items: node.items,
              prefix_items: node.prefix_items,
              contains: node.contains,
              additional_properties: node.additional_properties,
              unevaluated_properties: node.unevaluated_properties,
              pattern_properties: node.pattern_properties,
              property_names: node.property_names,
              ref: node.ref,
              any_of: node.any_of,
              one_of: node.one_of,
              all_of: node.all_of,
              not_schema: node.not_schema,
              metadata: node.metadata,
              dependent_required: node.dependent_required,
              dependent_schemas: node.dependent_schemas,
            )
          end

          def wrapper_occurrence(name)
            case name
            when "optional" then Cardinality.new(min: 0, max: 1)
            when "zeroOrMore" then Cardinality.new(min: 0, max: nil)
            when "oneOrMore" then Cardinality.new(min: 1, max: nil)
            else Cardinality.new(min: 1, max: 1)
            end
          end

          def occurrence(cardinality)
            return Cardinality.new(min: 1, max: 1) if cardinality.nil?
            return cardinality if cardinality.is_a?(Cardinality)

            cardinality
          end

          def text_content(element)
            Canon::XmlParsing.text_content(element).to_s
          end

          def escape(value)
            value.to_s.gsub("~", "~0").gsub("/", "~1")
          end
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Naming/MethodParameterName
