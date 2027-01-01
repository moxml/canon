# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity

module Canon
  module Schema
    module XMLSchema
      # XSD 1.0/1.1 schema document reader producing the Schema IR.
      module XSD
        module_function

        # @param source [String] XSD document text
        # @return [Canon::Schema::IR]
        def load(source)
          root = Support.parse_xml(source)
          unless Support.namespace_uri(root) == XSD_NS &&
              Support.local_name(root) == "schema"
            raise InvalidSchemaError,
                  "expected an XSD schema document " \
                  "(root #{Support.local_name(root).inspect} in " \
                  "#{Support.namespace_uri(root).inspect})"
          end
          Builder.new(root, source).build
        end

        # Builds the IR from one XSD schema element.
        class Builder
          INCLUDE_NAMES = %w[include redefine override].freeze
          REDEFINE_NAMES = %w[redefine override].freeze
          SIMPLE_DERIVATIONS = %w[restriction list union].freeze
          FACET_EXCLUDES = %w[simpleType annotation].freeze
          PARTICLE_NAMES = %w[sequence all choice].freeze
          DERIVATION_NAMES = %w[extension restriction].freeze
          IDENTITY_NAMES = %w[key unique keyref].freeze
          XSD_11_NAMES = %w[
            assert assertion alternative openContent defaultOpenContent
            defaultAttributes override
          ].freeze

          def initialize(root, source)
            @root = root
            @source = source
            @prefixes = Support.namespace_map(root)
            @target_namespace = Support.attr(root, "targetNamespace")
            @element_form_default =
              Support.attr(root, "elementFormDefault") || "unqualified"
            @attribute_form_default =
              Support.attr(root, "attributeFormDefault") || "unqualified"
            @metadata = {
              target_namespace: @target_namespace,
              element_form_default: @element_form_default.to_sym,
              attribute_form_default: @attribute_form_default.to_sym,
              namespaces: @prefixes,
            }
            collect_metadata
            collect_declarations
            @simple_type_nodes = {}
            @complex_type_nodes = {}
            @attribute_group_nodes = {}
            @group_nodes = {}
            @building = []
          end

          def build
            build_simple_types
            build_attribute_groups
            build_groups
            build_complex_types
            build_global_attributes
            elements = build_global_elements
            definitions = {}
            definitions.merge!(@simple_type_nodes)
            definitions.merge!(@complex_type_nodes)
            @attribute_group_nodes.each do |name, node|
              definitions["attributeGroup/#{name}"] = node
            end
            @group_nodes.each do |name, node|
              definitions["group/#{name}"] = node
            end
            @global_attribute_nodes.each do |name, node|
              definitions["attribute/#{name}"] = node
            end
            Support.build_ir(
              dialect: :xsd,
              properties: elements,
              definitions: definitions,
              metadata: @metadata,
            )
          end

          private

          def collect_metadata
            version = Support.attr(@root, "version")
            @metadata[:version] = version if version
            id = Support.attr(@root, "id")
            @metadata[:id] = id if id
            block_default = Support.attr(@root, "blockDefault")
            @metadata[:block_default] = block_default if block_default
            final_default = Support.attr(@root, "finalDefault")
            @metadata[:final_default] = final_default if final_default
            @metadata[:includes] = []
            @metadata[:imports] = []
            @metadata[:unsupported] = []
            Support.element_children(@root).each do |child|
              name = Support.local_name(child)
              if INCLUDE_NAMES.include?(name)
                location = Support.attr(child, "schemaLocation")
                @metadata[:includes] << { kind: name, location: location }
                if REDEFINE_NAMES.include?(name)
                  unsupported("#{name} declarations are not expanded")
                end
              elsif name == "import"
                @metadata[:imports] << {
                  namespace: Support.attr(child, "namespace"),
                  location: Support.attr(child, "schemaLocation"),
                }
              elsif XSD_11_NAMES.include?(name)
                unsupported_construct(child)
              end
            end
          end

          def unsupported_construct(element)
            unsupported(Support.local_name(element))
          end

          def unsupported(message)
            @metadata[:unsupported] << message unless
              @metadata[:unsupported].include?(message)
          end

          def collect_declarations
            @raw_simple_types = {}
            @raw_complex_types = {}
            @raw_groups = {}
            @raw_attribute_groups = {}
            @raw_global_attributes = {}
            @raw_global_elements = {}
            Support.element_children(@root).each do |child|
              next unless xsd_element?(child)

              name = Support.local_name(child)
              declared = Support.attr(child, "name")
              case name
              when "simpleType"
                @raw_simple_types[declared] = child if declared
              when "complexType"
                @raw_complex_types[declared] = child if declared
              when "group"
                @raw_groups[declared] = child if declared
              when "attributeGroup"
                @raw_attribute_groups[declared] = child if declared
              when "attribute"
                @raw_global_attributes[declared] = child if declared
              when "element"
                if declared
                  @raw_global_elements[declared] = child
                else
                  raise InvalidSchemaError,
                        "XSD element at /elements has no name or ref"
                end
              end
            end
          end

          def xsd_element?(node)
            Support.namespace_uri(node) == XSD_NS ||
              Support.namespace_uri(node).empty?
          end

          def build_simple_types
            @raw_simple_types.each_key do |name|
              node = simple_type_node(name)
              @simple_type_nodes[name] = node if node
            end
          end

          def simple_type_node(name)
            return @simple_type_nodes[name] if @simple_type_nodes.key?(name)

            raw = @raw_simple_types[name]
            return nil unless raw

            key = "simple:#{name}"
            return nil if @building.include?(key)

            @building << key
            begin
              node = build_simple_type(raw, path: "/simpleTypes/#{escape(name)}")
              @simple_type_nodes[name] = node if node
            ensure
              @building.pop
            end
            @simple_type_nodes[name]
          end

          def build_simple_type(raw, path:, name: nil)
            children = Support.element_children(raw)
            derivation = children.find do |child|
              SIMPLE_DERIVATIONS.include?(Support.local_name(child))
            end
            unless derivation
              unsupported("simpleType #{name || path} has no derivation")
              return Node.new(kind: :simple_type, name: name, path: path)
            end

            kind = Support.local_name(derivation)
            node = case kind
                   when "restriction" then build_simple_restriction(derivation, path)
                   when "list" then build_simple_list(derivation, path)
                   when "union" then build_simple_union(derivation, path)
                   end
            Node.new(
              kind: :simple_type,
              name: name,
              path: path,
              datatype: node[:datatype],
              facets: node[:facets],
              enum: node[:facets][:enumeration],
              metadata: node[:metadata].merge(
                derivation: kind.to_sym,
                base: node[:base],
              ),
            )
          end

          def build_simple_restriction(element, path)
            prefixes = Support.namespace_map(element)
            base_attr = Support.attr(element, "base")
            inline = Support.element_children(element).find do |child|
              Support.local_name(child) == "simpleType"
            end
            base_datatype, base_meta = datatype_for_type_attr(base_attr, prefixes)
            if inline
              inline_node = build_simple_type(inline, path: "#{path}/simpleType")
              base_datatype ||= inline_node.datatype
              base_meta ||= { base: inline_node.metadata[:base] }
            end
            facet_elements = Support.element_children(element).reject do |child|
              FACET_EXCLUDES.include?(Support.local_name(child))
            end
            facets = Support.parse_facets(facet_elements, prefixes)
            datatype = Support.with_facets(base_datatype, facets)
            {
              datatype: datatype,
              facets: facets,
              base: base_attr || base_meta&.dig(:base),
              metadata: { base: base_attr || base_meta&.dig(:base) },
            }
          end

          def build_simple_list(element, path)
            prefixes = Support.namespace_map(element)
            item_type = Support.attr(element, "itemType")
            inline = Support.element_children(element).find do |child|
              Support.local_name(child) == "simpleType"
            end
            item_datatype = if item_type
                              datatype_for_type_attr(item_type, prefixes).first
                            elsif inline
                              build_simple_type(inline,
                                                path: "#{path}/simpleType").datatype
                            end
            space = ValueSpace.new(
              kind: :list,
              items: [item_datatype&.value_space || ValueSpace.new(kind: :string)],
            )
            datatype = Datatype.new(
              name: "list",
              base: item_type,
              derived_by: :list,
              value_space: space,
            )
            {
              datatype: datatype,
              facets: {},
              base: item_type,
              metadata: { item_type: item_type },
            }
          end

          def build_simple_union(element, path)
            prefixes = Support.namespace_map(element)
            member_text = Support.attr(element, "memberTypes")
            members = member_text.to_s.split(/\s+/).reject(&:empty?)
            datatypes = members.map do |member|
              datatype_for_type_attr(member, prefixes).first
            end
            Support.element_children(element).each do |child|
              next unless Support.local_name(child) == "simpleType"

              datatypes << build_simple_type(child,
                                             path: "#{path}/simpleType").datatype
            end
            datatypes.compact!
            space = ValueSpace.new(
              kind: :union,
              items: datatypes.map do |datatype|
                datatype.value_space || ValueSpace.new(kind: :string)
              end,
            )
            datatype = Datatype.new(
              name: "union",
              derived_by: :union,
              value_space: space,
            )
            {
              datatype: datatype,
              facets: {},
              base: nil,
              metadata: { member_types: members },
            }
          end

          def build_attribute_groups
            @raw_attribute_groups.each_key do |name|
              node = attribute_group_node(name)
              @attribute_group_nodes[name] = node if node
            end
          end

          def attribute_group_node(name)
            return @attribute_group_nodes[name] if @attribute_group_nodes.key?(name)

            raw = @raw_attribute_groups[name]
            return nil unless raw

            key = "attributeGroup:#{name}"
            return nil if @building.include?(key)

            @building << key
            begin
              props = {}
              Support.element_children(raw).each do |child|
                next unless xsd_element?(child)

                case Support.local_name(child)
                when "attribute"
                  add_attribute(props, child,
                                path: "/attributeGroups/#{escape(name)}")
                when "attributeGroup"
                  merge_attribute_group(props, child, name)
                when "annotation" then next
                else unsupported("attributeGroup child #{Support.local_name(child)}")
                end
              end
              @attribute_group_nodes[name] = Node.new(
                kind: :attribute_group,
                name: name,
                path: "/attributeGroups/#{escape(name)}",
                properties: props,
              )
            ensure
              @building.pop
            end
            @attribute_group_nodes[name]
          end

          def merge_attribute_group(props, ref_element, parent_name)
            ref = Support.attr(ref_element, "ref")
            return unless ref

            local = Support.split_qname(ref).last
            group = attribute_group_node(local)
            if group
              group.properties.each { |key, node| props[key] = node }
              check_attribute_group_identities(group, parent_name)
            else
              unsupported("unresolved attributeGroup reference #{ref}")
            end
          end

          def check_attribute_group_identities(_group, _parent_name); end

          def build_groups
            @raw_groups.each_key do |name|
              node = group_node(name)
              @group_nodes[name] = node if node
            end
          end

          def group_node(name)
            return @group_nodes[name] if @group_nodes.key?(name)

            raw = @raw_groups[name]
            return nil unless raw

            key = "group:#{name}"
            return nil if @building.include?(key)

            @building << key
            begin
              @group_nodes[name] = build_group(raw, name)
            ensure
              @building.pop
            end
            @group_nodes[name]
          end

          def build_group(raw, name)
            particle = Support.element_children(raw).find do |child|
              PARTICLE_NAMES.include?(Support.local_name(child))
            end
            content_model = particle ? build_content_model(particle, "/groups/#{escape(name)}") : nil
            Node.new(
              kind: :group,
              name: name,
              path: "/groups/#{escape(name)}",
              content_model: content_model,
            )
          end

          def build_complex_types
            @raw_complex_types.each_key do |name|
              @complex_type_nodes[name] = complex_type_node(name)
            end
          end

          def complex_type_node(name)
            return @complex_type_nodes[name] if @complex_type_nodes.key?(name)

            raw = @raw_complex_types[name]
            return nil unless raw

            key = "complexType:#{name}"
            return nil if @building.include?(key)

            @building << key
            begin
              @complex_type_nodes[name] =
                build_complex_type(raw, name: name,
                                        path: "/complexTypes/#{escape(name)}")
            ensure
              @building.pop
            end
            @complex_type_nodes[name]
          end

          def build_complex_type(raw, path:, name: nil)
            metadata = {
              mixed: Support.attr(raw, "mixed") == "true",
              abstract: Support.attr(raw, "abstract") == "true",
            }
            %w[base derivation].each do |key|
              value = Support.attr(raw, key)
              metadata[key.to_sym] = value if value
            end
            body = parse_complex_body(raw, path, metadata)
            identities = merge_attribute_identities(body[:identities].dup,
                                                    body[:attributes])
            Node.new(
              kind: :complex_type,
              name: name,
              path: path,
              properties: body[:attributes],
              content_model: body[:content_model],
              identities: identities,
              datatype: body[:datatype],
              facets: body[:facets],
              metadata: metadata.merge(body[:metadata]),
            )
          end

          def parse_complex_body(raw, path, metadata)
            content_model = nil
            attributes = {}
            identities = []
            datatype = nil
            facets = {}
            Support.element_children(raw).each do |child|
              case Support.local_name(child)
              when "annotation" then next
              when "sequence", "all", "choice", "group"
                content_model ||= build_content_model(child, path)
              when "attribute"
                add_attribute(attributes, child, path: path)
              when "attributeGroup"
                merge_attribute_group(attributes, child, path)
              when "anyAttribute"
                metadata[:any_attribute] = wildcard_metadata(child)
              when "key", "unique", "keyref"
                identities << build_identity(child)
              when "simpleContent"
                simple = parse_simple_content(child, path, metadata)
                datatype = simple[:datatype]
                facets = simple[:facets]
                simple[:attributes].each { |k, v| attributes[k] = v }
              when "complexContent"
                complex = parse_complex_content(child, path, metadata)
                content_model ||= complex[:content_model]
                complex[:attributes].each { |k, v| attributes[k] = v }
                complex[:identities].each { |id| identities << id }
              when *XSD_11_NAMES
                unsupported_construct(child)
              else
                unsupported("complexType child #{Support.local_name(child)}")
              end
            end
            {
              content_model: content_model,
              attributes: attributes,
              identities: identities,
              datatype: datatype,
              facets: facets,
              metadata: metadata,
            }
          end

          def parse_simple_content(element, path, metadata)
            derivation = Support.element_children(element).find do |child|
              DERIVATION_NAMES.include?(Support.local_name(child))
            end
            return { datatype: nil, facets: {}, attributes: {} } unless derivation

            kind = Support.local_name(derivation)
            prefixes = Support.namespace_map(derivation)
            base = Support.attr(derivation, "base")
            base_datatype, base_meta = datatype_for_type_attr(base, prefixes)
            metadata[:simple_content] = true
            metadata[:base] ||= base
            metadata[:derivation] ||= kind.to_sym
            attributes = {}
            []
            facet_elements = []
            Support.element_children(derivation).each do |child|
              case Support.local_name(child)
              when "attribute"
                add_attribute(attributes, child, path: path)
              when "attributeGroup"
                merge_attribute_group(attributes, child, path)
              when "anyAttribute"
                metadata[:any_attribute] = wildcard_metadata(child)
              when "annotation" then next
              when "simpleType"
                inline = build_simple_type(child, path: "#{path}/simpleType")
                base_datatype ||= inline.datatype
                metadata[:base] = inline.metadata[:base] || base
              when *XSD_11_NAMES
                unsupported_construct(child)
              else
                facet_elements << child
              end
            end
            facets = Support.parse_facets(facet_elements, prefixes)
            datatype = Support.with_facets(base_datatype || base_meta&.dig(:datatype),
                                           facets)
            { datatype: datatype, facets: facets, attributes: attributes }
          end

          def parse_complex_content(element, path, metadata)
            derivation = Support.element_children(element).find do |child|
              DERIVATION_NAMES.include?(Support.local_name(child))
            end
            return { content_model: nil, attributes: {}, identities: [] } unless derivation

            kind = Support.local_name(derivation)
            base = Support.attr(derivation, "base")
            metadata[:base] ||= base
            metadata[:derivation] ||= kind.to_sym
            metadata[:mixed] = true if Support.attr(element, "mixed") == "true"
            content_model = nil
            attributes = {}
            identities = []
            Support.element_children(derivation).each do |child|
              case Support.local_name(child)
              when "sequence", "all", "choice", "group"
                content_model ||= build_content_model(child, path)
              when "attribute"
                add_attribute(attributes, child, path: path)
              when "attributeGroup"
                merge_attribute_group(attributes, child, path)
              when "anyAttribute"
                metadata[:any_attribute] = wildcard_metadata(child)
              when "key", "unique", "keyref"
                identities << build_identity(child)
              when "annotation" then next
              when *XSD_11_NAMES
                unsupported_construct(child)
              else
                unsupported("complexContent child #{Support.local_name(child)}")
              end
            end
            {
              content_model: content_model,
              attributes: attributes,
              identities: identities,
            }
          end

          def build_content_model(particle, parent_path)
            name = Support.local_name(particle)
            path = "#{parent_path}/#{name}"
            case name
            when "sequence", "all", "choice"
              kind = name.to_sym
              children = []
              Support.element_children(particle).each do |child|
                case Support.local_name(child)
                when "annotation" then next
                when "element"
                  children << build_element(child, path: "#{path}/element",
                                                   top_level: false)
                when "any"
                  children << build_any(child, path: "#{path}/any")
                when "group"
                  children << build_group_particle(child, path: "#{path}/group")
                when "sequence", "all", "choice"
                  nested = build_content_model(child, path)
                  children << Node.new(
                    kind: :group,
                    path: "#{path}/#{Support.local_name(child)}",
                    content_model: nested,
                    cardinality: nested.cardinality,
                  )
                when *XSD_11_NAMES
                  unsupported_construct(child)
                else
                  unsupported("particle child #{Support.local_name(child)}")
                end
              end
              ContentModel.new(
                kind: kind,
                children: children,
                cardinality: particle_cardinality(particle, path),
              )
            when "group"
              build_group_particle(particle, path)
            when "any"
              build_any(particle, path)
            when "element"
              build_element(particle, path: path, top_level: false)
            else
              unsupported("content model #{name}")
              ContentModel.new(kind: :sequence)
            end
          end

          def build_group_particle(element, path)
            ref = Support.attr(element, "ref")
            if ref
              local = Support.split_qname(ref).last
              definition = group_node(local)
              return Node.new(
                kind: :group_ref,
                name: local,
                path: path,
                content_model: definition&.content_model,
                cardinality: particle_cardinality(element, path),
                metadata: { ref: ref, ref_local: local },
              )
            end
            Node.new(
              kind: :group,
              path: path,
              content_model: build_content_model(element, path),
              cardinality: particle_cardinality(element, path),
            )
          end

          def build_any(element, path)
            Node.new(
              kind: :wildcard,
              name: "any",
              path: path,
              cardinality: particle_cardinality(element, path),
              metadata: wildcard_metadata(element),
            )
          end

          def wildcard_metadata(element)
            {
              namespace: Support.attr(element, "namespace") || "##any",
              process_contents: (Support.attr(element, "processContents") ||
                "strict").to_sym,
              not_namespace: Support.attr(element, "notNamespace"),
              not_qname: Support.attr(element, "notQName"),
            }
          end

          def build_global_attributes
            @global_attribute_nodes = {}
            @raw_global_attributes.each do |name, raw|
              node = build_attribute(raw, path: "/attributes/#{escape(name)}")
              @global_attribute_nodes[name] = node
            end
          end

          def build_global_elements
            @raw_global_elements.each_with_object({}) do |(name, raw), out|
              node = build_element(raw, path: "/elements/#{escape(name)}",
                                        top_level: true)
              out[name.to_s] = node
            end
          end

          def build_element(element, path:, top_level: false)
            ref = Support.attr(element, "ref")
            type_attr = Support.attr(element, "type")
            name = Support.attr(element, "name")
            if ref
              ns, local = Support.resolve_qname(
                ref, Support.namespace_map(element)
              )
              name = local
            else
              unless name
                raise InvalidSchemaError,
                      "XSD element at #{path} has no name or ref"
              end

              ns = element_namespace(element, top_level)
            end
            prefixes = Support.namespace_map(element)
            metadata = {
              namespace: ns,
              form: Support.attr(element, "form"),
            }
            metadata.compact!
            metadata[:ref] = ref if ref
            metadata[:abstract] = true if Support.attr(element, "abstract") == "true"
            %w[block final substitutionGroup].each do |key|
              value = Support.attr(element, key)
              metadata[key.tr("A-Z", "a-z").to_sym] = value if value
            end
            if metadata[:substitutiongroup]
              ns_sg, local_sg = Support.resolve_qname(
                metadata[:substitutiongroup], prefixes
              )
              metadata[:substitution_group] = metadata.delete(:substitutiongroup)
              metadata[:substitution_group_namespace] = ns_sg
              metadata[:substitution_group_local] = local_sg
            end

            datatype = nil
            facets = {}
            enum_values = nil
            content_model = nil
            attributes = {}
            identities = []
            identities.concat(parse_identities(element, prefixes))
            metadata[:mixed] = false

            Support.element_children(element).each do |child|
              case Support.local_name(child)
              when "annotation" then next
              when "complexType"
                inline = build_complex_type(child, path: "#{path}/complexType")
                content_model = inline.content_model
                inline.properties.each { |k, v| attributes[k] = v }
                inline.identities.each { |id| identities << id }
                metadata.merge!(inline.metadata)
                metadata[:mixed] ||= false
              when "simpleType"
                inline = build_simple_type(child, path: "#{path}/simpleType")
                datatype = inline.datatype
                facets = inline.facets
                enum_values = inline.enum
              when "key", "unique", "keyref"
                next # already parsed above
              when *XSD_11_NAMES
                unsupported_construct(child)
              else
                unsupported("element child #{Support.local_name(child)}")
              end
            end

            if type_attr
              metadata[:type] = type_attr
              ns_type, local_type = Support.resolve_qname(type_attr, prefixes)
              metadata[:type_namespace] = ns_type
              metadata[:type_local] = local_type
              builtin, local = Support.builtin_xsd_type(type_attr, prefixes)
              if builtin
                datatype ||= Support.build_builtin_datatype(local)
                metadata[:type] = "xs:#{local}"
                case local
                when "ID"
                  identities << Identity.new(kind: :id, name: name,
                                             fields: ["@id"])
                when "IDREF", "IDREFS"
                  identities << Identity.new(kind: :idref, name: name,
                                             fields: ["@id"])
                end
              elsif local_type
                simple = simple_type_node(local_type)
                if simple
                  datatype ||= simple.datatype
                  facets = simple.facets if facets.empty?
                  enum_values ||= simple.enum
                end
              end
            end

            if datatype && facets.empty? && datatype.facets.any?
              facets = datatype.facets
            end

            identities = merge_attribute_identities(identities, attributes)
            node_metadata = metadata
            default_value = element["default"]
            fixed_value = element["fixed"]

            Node.new(
              kind: :element,
              name: name,
              path: path,
              cardinality: particle_cardinality(element, path),
              content_model: content_model,
              properties: attributes,
              nillable: %w[true 1].include?(Support.attr(element, "nillable")),
              default: default_value.nil? ? UNDEFINED : default_value.to_s,
              fixed: fixed_value.nil? ? UNDEFINED : fixed_value.to_s,
              datatype: datatype,
              facets: facets,
              enum: enum_values,
              identities: identities,
              metadata: node_metadata,
            )
          end

          def element_namespace(element, top_level)
            if top_level
              return @target_namespace
            end

            form = Support.attr(element, "form") || @element_form_default
            form == "qualified" ? @target_namespace : nil
          end

          def particle_cardinality(element, path)
            min_text = Support.attr(element, "minOccurs")
            max_text = Support.attr(element, "maxOccurs")
            min = min_text ? Integer(min_text) : 1
            max = if max_text.nil?
                    1
                  elsif max_text == "unbounded"
                    nil
                  else
                    Integer(max_text)
                  end
            Cardinality.new(min: min, max: max)
          rescue ArgumentError, InvalidSchemaError => e
            raise InvalidSchemaError,
                  "invalid occurrence at #{path}: #{e.message}"
          end

          def build_attribute(raw, path:, use_default: nil)
            ref = Support.attr(raw, "ref")
            name = Support.attr(raw, "name")
            prefixes = Support.namespace_map(raw)
            ns = nil
            if ref
              ns, local = Support.resolve_qname(ref, prefixes)
              name = local
            else
              unless name
                raise InvalidSchemaError,
                      "XSD attribute at #{path} has no name or ref"
              end

              form = Support.attr(raw, "form") || @attribute_form_default
              ns = form == "qualified" ? @target_namespace : nil
            end
            if name == "id" && (ns == XML_NS || ref == "xml:id")
              ns = XML_NS
            end
            metadata = {
              namespace: ns,
              ref: ref,
              use: Support.attr(raw, "use") || use_default || "optional",
            }.compact
            use = metadata[:use]
            cardinality = case use
                          when "required"
                            Cardinality.new(min: 1, max: 1)
                          when "prohibited"
                            Cardinality.new(min: 0, max: 0)
                          else
                            Cardinality.new(min: 0, max: 1)
                          end
            metadata[:use] = use.to_sym
            type_attr = Support.attr(raw, "type")
            datatype = nil
            facets = {}
            enum_values = nil
            metadata[:type] = type_attr if type_attr
            Support.element_children(raw).each do |child|
              next unless Support.local_name(child) == "simpleType"

              inline = build_simple_type(child, path: "#{path}/simpleType")
              datatype = inline.datatype
              facets = inline.facets
              enum_values = inline.enum
            end
            if type_attr
              builtin, local = Support.builtin_xsd_type(type_attr, prefixes)
              ns_type, local_type = Support.resolve_qname(type_attr, prefixes)
              metadata[:type_local] = local_type
              metadata[:type_namespace] = ns_type
              if builtin
                datatype ||= Support.build_builtin_datatype(local)
                metadata[:type] = "xs:#{local}"
                metadata[:identity_kind] = case local
                                           when "ID" then :id
                                           when "IDREF", "IDREFS" then :idref
                                           end
              else
                simple = simple_type_node(local_type)
                if simple
                  datatype ||= simple.datatype
                  facets = simple.facets if facets.empty?
                  enum_values ||= simple.enum
                end
              end
            end
            if name == "id" && ns == XML_NS
              metadata[:identity_kind] = :xml_id
            end
            Node.new(
              kind: :attribute,
              name: name,
              path: path,
              cardinality: cardinality,
              default: raw["default"].nil? ? UNDEFINED : raw["default"].to_s,
              fixed: raw["fixed"].nil? ? UNDEFINED : raw["fixed"].to_s,
              datatype: datatype,
              facets: facets,
              enum: enum_values,
              identities: attribute_identities(metadata, name),
              metadata: metadata,
            )
          end

          def attribute_identities(metadata, name)
            kind = metadata[:identity_kind]
            return [] unless kind

            [Identity.new(kind: kind, name: name, fields: ["@#{name}"])]
          end

          def add_attribute(attributes, raw, path:)
            node = build_attribute(raw, path: "#{path}/attribute")
            key = node.name.to_s
            attributes[key] = node
            node
          end

          # collect attribute identities of attributes into the owning
          # element's identity list.
          def merge_attribute_identities(identities, attributes)
            attributes.each_value do |attribute|
              attribute.identities.each { |identity| identities << identity }
            end
            identities
          end

          def build_identity(element)
            kind = Support.local_name(element).to_sym
            name = Support.attr(element, "name")
            refer = Support.attr(element, "refer")
            selector = nil
            fields = []
            Support.element_children(element).each do |child|
              case Support.local_name(child)
              when "selector"
                selector = Support.attr(child, "xpath")
              when "field"
                xpath = Support.attr(child, "xpath")
                fields << xpath if xpath
              end
            end
            Identity.new(
              kind: kind,
              name: name,
              fields: fields,
              refer: refer && Support.split_qname(refer).last,
              selector: selector,
            )
          end

          def parse_identities(element, _prefixes)
            Support.element_children(element).select do |child|
              IDENTITY_NAMES.include?(Support.local_name(child))
            end.map { |child| build_identity(child) }
          end

          def datatype_for_type_attr(qname, prefixes)
            return [nil, nil] unless qname

            builtin, local = Support.builtin_xsd_type(qname, prefixes)
            if builtin
              datatype = Support.build_builtin_datatype(local)
              return [datatype, datatype ? { datatype: datatype, base: qname } : nil]
            end
            ns, local_type = Support.resolve_qname(qname, prefixes)
            simple = simple_type_node(local_type)
            if simple
              return [simple.datatype,
                      { datatype: simple.datatype, base: simple.metadata[:base] }]
            end

            [nil, { base: qname, namespace: ns, local: local_type }]
          end

          def escape(value)
            value.to_s.gsub("~", "~0").gsub("/", "~1")
          end
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
