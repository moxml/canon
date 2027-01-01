# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity

module Canon
  module Schema
    module Compatibility
      # Structural compatibility comparer for XML schema IRs (XSD, DTD,
      # RELAX NG): content models, optionality/occurrence, type derivation,
      # attributes, facets, wildcards, substitution groups, keys and
      # namespaces.
      class XMLSchemaComparer
        BROAD_STRING_TYPES = %w[
          xs:anyType xs:anySimpleType xs:string xs:normalizedString xs:token
        ].freeze
        PROCESS_CONTENTS_RANK = { strict: 0, lax: 1, skip: 2 }.freeze

        def compare(old_ir, new_ir)
          @old_ir = old_ir
          @new_ir = new_ir
          @changes = []
          @active = {}
          compare_schema_metadata(old_ir, new_ir)
          case dialect
          when "relax_ng"
            compare_relax_ng(old_ir, new_ir)
          else
            compare_elements(old_ir, new_ir)
            compare_definitions(old_ir, new_ir)
          end
          @changes.sort_by do |change|
            [change.path, change.kind.to_s, change.message.to_s,
             change.schema_path.to_s]
          end
        end

        private

        def dialect
          @old_ir.dialect.to_s
        end

        def compare_schema_metadata(old_ir, new_ir)
          old_meta = old_ir.root.metadata
          new_meta = new_ir.root.metadata
          if old_meta[:target_namespace] != new_meta[:target_namespace]
            add(:namespace_changed, :incompatible, path: "",
                                                   schema_path: "",
                                                   before: old_meta[:target_namespace],
                                                   after: new_meta[:target_namespace],
                                                   message: "target namespace changed")
          end
          %i[element_form_default attribute_form_default].each do |key|
            next unless old_meta[key] != new_meta[key]

            add(:form_default_changed, :unknown, path: "",
                                                 schema_path: "", before: old_meta[key],
                                                 after: new_meta[key],
                                                 message: "#{key} changed; local declaration namespaces " \
                                                          "may differ")
          end
          if old_meta[:root_element] && new_meta[:root_element] &&
              old_meta[:root_element] != new_meta[:root_element]
            add(:root_element_changed, :incompatible, path: "",
                                                      before: old_meta[:root_element],
                                                      after: new_meta[:root_element],
                                                      message: "DTD root element changed")
          end
        end

        def compare_elements(old_ir, new_ir)
          old_elements = global_elements(old_ir)
          new_elements = global_elements(new_ir)
          (old_elements.keys | new_elements.keys).sort.each do |name|
            old_node = old_elements[name]
            new_node = new_elements[name]
            path = "/elements/#{escape(name)}"
            if old_node && new_node
              compare_range_occurrence(old_node.cardinality,
                                       new_node.cardinality, path,
                                       new_node.path)
              compare_xml_node(old_node, new_node, path: path, depth: 0)
            elsif new_node
              add(:element_added, :widening, path: path,
                                             schema_path: new_node.path, after: name,
                                             message: "global element '#{name}' added")
            elsif old_node
              add(:element_removed, :narrowing, path: path,
                                                schema_path: old_node.path, before: name,
                                                message: "global element '#{name}' removed")
            end
          end
        end

        def global_elements(schema_ir)
          schema_ir.root.properties.select do |_key, node|
            node.is_a?(Node) && node.kind == :element
          end
        end

        def compare_definitions(old_ir, new_ir)
          names = (old_ir.definitions.keys | new_ir.definitions.keys).sort
          names.each do |name|
            old_node = old_ir.definitions[name]
            new_node = new_ir.definitions[name]
            path = "/definitions/#{escape(name)}"
            if old_node && new_node
              compare_xml_node(old_node, new_node, path: path, depth: 0)
            elsif new_node
              add(:definition_added, :neutral, path: path,
                                               schema_path: new_node.path, after: name,
                                               message: "definition '#{name}' added")
            elsif old_node
              add(:definition_removed, :neutral, path: path,
                                                 schema_path: old_node.path, before: name,
                                                 message: "definition '#{name}' removed")
            end
          end
        end

        def compare_relax_ng(old_ir, new_ir)
          old_start = old_ir.root.properties["start"]
          new_start = new_ir.root.properties["start"]
          if old_start && new_start
            compare_xml_node(old_start, new_start, path: "/start", depth: 0)
          elsif new_start
            add(:start_added, :widening, path: "/start",
                                         schema_path: new_start.path,
                                         message: "RELAX NG start pattern added")
          elsif old_start
            add(:start_removed, :narrowing, path: "/start",
                                            schema_path: old_start.path,
                                            message: "RELAX NG start pattern removed")
          end
          compare_definitions(old_ir, new_ir)
        end

        def compare_xml_node(old_raw, new_raw, path:, depth:)
          return if depth > 60

          old_node = resolve_xml_node(old_raw, @old_ir, path)
          new_node = resolve_xml_node(new_raw, @new_ir, path)
          return if old_node.nil? || new_node.nil?

          pair = [old_node.object_id, new_node.object_id]
          return if @active[pair]

          @active[pair] = true
          begin
            if old_node.kind != new_node.kind
              add(:node_kind_changed, :unknown, path: path,
                                                schema_path: new_node.path, before: old_node.kind,
                                                after: new_node.kind,
                                                message: "schema node kind changed")
              return
            end
            case old_node.kind
            when :element
              compare_element_nodes(old_node, new_node, path, depth)
            when :group, :complex_type
              compare_structure_nodes(old_node, new_node, path, depth)
            when :simple_type, :data, :value
              compare_datatype_nodes(old_node, new_node, path)
            when :attribute
              compare_attribute_nodes(old_node, new_node, path, depth)
            when :wildcard
              compare_wildcard_nodes(old_node, new_node, path)
            when :group_ref
              if new_node.kind == :group_ref
                compare_xml_node(resolve_group(old_node, @old_ir) || old_node,
                                 resolve_group(new_node, @new_ir) || new_node,
                                 path: path, depth: depth + 1)
              else
                add(:content_model_changed, :unknown, path: path,
                                                      message: "group reference changed kind")
              end
            when :ref
              add(:reference_changed, :unknown, path: path,
                                                schema_path: new_node.path,
                                                message: "reference #{old_node.ref.inspect} -> " \
                                                         "#{new_node.ref.inspect}")
            else
              compare_structure_nodes(old_node, new_node, path, depth)
            end
          ensure
            @active.delete(pair)
          end
        end

        def resolve_xml_node(node, schema_ir, path)
          return nil if node.nil?

          if node.kind == :ref
            target = resolve_define(node, schema_ir)
            unless target
              add(:unresolved_reference, :unknown, path: path,
                                                   schema_path: node.path,
                                                   message: "unresolved reference #{node.ref.inspect}")
              return nil
            end
            return target
          end
          node
        end

        def resolve_define(node, schema_ir)
          name = node.metadata[:define] || node.name ||
            node.ref.to_s.delete_prefix("define:")
          schema_ir.definition(name)
        end

        def resolve_group(node, schema_ir)
          return nil unless node.kind == :group_ref

          schema_ir.definition("group/#{node.name}") ||
            schema_ir.root.properties[node.name]
        end

        # Merges an element declaration with its named complex/simple type
        # definition where needed.
        def element_view(node, schema_ir)
          view = {
            node: node,
            content_model: node.content_model,
            properties: node.properties.dup,
            identities: node.identities.dup,
            datatype: node.datatype,
            facets: node.facets,
            enum: node.enum,
            metadata: node.metadata.dup,
            cardinality: node.cardinality,
            nillable: node.nillable,
            default: node.default? ? node.default_value : UNDEFINED,
            fixed: node.fixed? ? node.fixed_value : UNDEFINED,
            unresolved_type: false,
          }
          type_local = node.metadata[:type_local]
          if type_local && node.content_model.nil? && node.datatype.nil?
            definition = schema_ir.definition(type_local)
            if definition.nil?
              view[:unresolved_type] = true
            elsif definition.kind == :complex_type
              view[:content_model] ||= definition.content_model
              definition.properties.each do |key, attr|
                view[:properties][key] = attr unless view[:properties].key?(key)
              end
              definition.identities.each { |id| view[:identities] << id }
              view[:metadata] = definition.metadata.merge(view[:metadata])
              view[:datatype] ||= definition.datatype
              view[:facets] = definition.facets if view[:facets].empty?
              view[:enum] ||= definition.enum
            elsif definition.kind == :simple_type
              view[:datatype] ||= definition.datatype
              view[:facets] = definition.facets if view[:facets].empty?
              view[:enum] ||= definition.enum
            end
          end
          if view[:content_model].nil? && node.metadata[:type_local].nil? &&
              node.metadata[:type] == "xs:anyType"
            # anyType accepts arbitrary content: leave nil (unconstrained).
          end
          view
        end

        def compare_element_nodes(old_node, new_node, path, depth)
          old_view = element_view(old_node, @old_ir)
          new_view = element_view(new_node, @new_ir)
          compare_namespace(old_view, new_view, path)
          compare_nillable(old_view, new_view, path)
          compare_fixed_default(old_view, new_view, path)
          compare_datatype_values(old_view, new_view, path)
          if old_view[:unresolved_type] || new_view[:unresolved_type]
            add(:unresolved_type, :unknown, path: path,
                                            schema_path: new_node.path,
                                            message: "element type declaration unresolved")
          end
          compare_content_models(old_view[:content_model],
                                 new_view[:content_model], path, depth)
          compare_attributes(old_view, new_view, path, depth)
          compare_xml_identities(old_view[:identities], new_view[:identities],
                                 path, new_node.path)
          compare_substitution_groups(old_view[:metadata],
                                      new_view[:metadata], path)
          compare_mixed(old_view[:metadata], new_view[:metadata], path)
        end

        def compare_structure_nodes(old_node, new_node, path, depth)
          compare_datatype_values(
            { datatype: old_node.datatype, facets: old_node.facets,
              enum: old_node.enum },
            { datatype: new_node.datatype, facets: new_node.facets,
              enum: new_node.enum },
            path,
          )
          compare_content_models(old_node.content_model,
                                 new_node.content_model, path, depth)
          compare_attribute_maps(old_node.properties, new_node.properties,
                                 path, depth, old_node.metadata,
                                 new_node.metadata)
          compare_xml_identities(old_node.identities, new_node.identities,
                                 path, new_node.path)
          if %i[complex_type simple_type].include?(old_node.kind)
            compare_derivation(old_node, new_node, path)
            compare_mixed(old_node.metadata, new_node.metadata, path)
            compare_abstract(old_node, new_node, path)
          end
        end

        def compare_datatype_nodes(old_node, new_node, path)
          compare_datatype_values(
            { datatype: old_node.datatype, facets: old_node.facets,
              enum: old_node.enum },
            { datatype: new_node.datatype, facets: new_node.facets,
              enum: new_node.enum },
            path,
          )
          compare_xml_identities(old_node.identities, new_node.identities,
                                 path, new_node.path)
        end

        def compare_attribute_nodes(old_node, new_node, path, _depth)
          compare_range_occurrence(old_node.cardinality, new_node.cardinality,
                                   path, new_node.path)
          compare_datatype_values(
            { datatype: old_node.datatype, facets: old_node.facets,
              enum: old_node.enum },
            { datatype: new_node.datatype, facets: new_node.facets,
              enum: new_node.enum },
            path,
          )
          compare_fixed_default(
            { default: old_node.default? ? old_node.default_value : UNDEFINED,
              fixed: old_node.fixed? ? old_node.fixed_value : UNDEFINED },
            { default: new_node.default? ? new_node.default_value : UNDEFINED,
              fixed: new_node.fixed? ? new_node.fixed_value : UNDEFINED },
            path,
          )
          compare_xml_identities(old_node.identities, new_node.identities,
                                 path, new_node.path)
          compare_attribute_namespace(old_node, new_node, path)
        end

        def compare_attribute_namespace(old_node, new_node, path)
          old_ns = old_node.metadata[:namespace]
          new_ns = new_node.metadata[:namespace]
          return if old_ns == new_ns

          add(:attribute_namespace_changed, :incompatible, path: path,
                                                           before: old_ns, after: new_ns,
                                                           message: "attribute namespace changed")
        end

        def compare_namespace(old_view, new_view, path)
          old_ns = old_view[:metadata][:namespace]
          new_ns = new_view[:metadata][:namespace]
          return if old_ns == new_ns

          add(:element_namespace_changed, :incompatible, path: path,
                                                         before: old_ns, after: new_ns,
                                                         message: "element namespace changed")
        end

        def compare_nillable(old_view, new_view, path)
          return if old_view[:nillable] == new_view[:nillable]

          if new_view[:nillable]
            add(:nillable_widened, :widening, path: path, after: true,
                                              message: "element became nillable")
          else
            add(:nillable_narrowed, :narrowing, path: path, before: true,
                                                message: "element is no longer nillable")
          end
        end

        def compare_fixed_default(old_view, new_view, path)
          old_fixed = old_view[:fixed]
          new_fixed = new_view[:fixed]
          old_has = !old_fixed.equal?(UNDEFINED) && !old_fixed.nil?
          new_has = !new_fixed.equal?(UNDEFINED) && !new_fixed.nil?
          if !old_has && new_has
            add(:fixed_added, :narrowing, path: path, after: new_fixed,
                                          message: "fixed value constraint added")
          elsif old_has && !new_has
            add(:fixed_removed, :widening, path: path, before: old_fixed,
                                           message: "fixed value constraint removed")
          elsif old_has && new_has && old_fixed != new_fixed
            add(:fixed_changed, :incompatible, path: path, before: old_fixed,
                                               after: new_fixed, message: "fixed value changed")
          end
          old_default = old_view[:default]
          new_default = new_view[:default]
          old_default_present = !old_default.equal?(UNDEFINED) &&
            !old_default.nil?
          new_default_present = !new_default.equal?(UNDEFINED) &&
            !new_default.nil?
          if old_default_present != new_default_present ||
              (old_default_present && old_default != new_default)
            add(:default_changed, :neutral, path: path,
                                            before: old_default_present ? old_default : nil,
                                            after: new_default_present ? new_default : nil,
                                            message: "default value annotation changed")
          end
        end

        def compare_mixed(old_meta, new_meta, path)
          old_mixed = old_meta[:mixed] == true
          new_mixed = new_meta[:mixed] == true
          return if old_mixed == new_mixed

          if new_mixed
            add(:mixed_widened, :widening, path: path, after: true,
                                           message: "element content became mixed")
          else
            add(:mixed_narrowed, :narrowing, path: path, before: true,
                                             message: "element content is no longer mixed")
          end
        end

        def compare_abstract(old_node, new_node, path)
          old_abstract = old_node.metadata[:abstract] == true
          new_abstract = new_node.metadata[:abstract] == true
          return if old_abstract == new_abstract

          add(:abstract_changed, :unknown, path: path,
                                           before: old_abstract, after: new_abstract,
                                           message: "abstract declaration changed")
        end

        def compare_derivation(old_node, new_node, path)
          old_base = old_node.metadata[:base]
          new_base = new_node.metadata[:base]
          return if old_base == new_base

          add(:base_type_changed, :unknown, path: path,
                                            before: old_base, after: new_base,
                                            message: "base type derivation changed")
        end

        def compare_substitution_groups(old_meta, new_meta, path)
          old_group = old_meta[:substitution_group_local] ||
            old_meta[:substitution_group]
          new_group = new_meta[:substitution_group_local] ||
            new_meta[:substitution_group]
          if old_group.nil? && new_group
            add(:substitution_group_added, :widening, path: path,
                                                      after: new_group,
                                                      message: "element joined substitution group '#{new_group}'")
          elsif old_group && new_group.nil?
            add(:substitution_group_removed, :narrowing, path: path,
                                                         before: old_group,
                                                         message: "element left substitution group '#{old_group}'")
          elsif old_group != new_group
            add(:substitution_group_changed, :unknown, path: path,
                                                       before: old_group, after: new_group,
                                                       message: "substitution group changed")
          end
        end

        def compare_datatype_values(old_view, new_view, path)
          old_datatype = old_view[:datatype]
          new_datatype = new_view[:datatype]
          old_name = old_datatype&.name
          new_name = new_datatype&.name
          old_name ||= "xs:anyType" if new_name
          new_name ||= "xs:anyType" if old_name
          if old_name && new_name && old_name != new_name
            compare_datatype_names(old_name, new_name, path)
          end
          old_facets = old_view[:facets] || old_datatype&.facets || {}
          new_facets = new_view[:facets] || new_datatype&.facets || {}
          compare_xml_facets(old_facets, new_facets, path)
          compare_xml_enumerations(old_view[:enum] || old_facets[:enumeration],
                                   new_view[:enum] || new_facets[:enumeration],
                                   path)
        end

        def compare_datatype_names(old_name, new_name, path)
          if old_name == new_name
            return
          end

          new_covers_old = xsd_type_covers?(new_name, old_name)
          old_covers_new = xsd_type_covers?(old_name, new_name)
          if new_covers_old && old_covers_new
            nil
          elsif new_covers_old
            add(:datatype_widened, :widening, path: path, before: old_name,
                                              after: new_name, message: "datatype widened")
          elsif old_covers_new
            add(:datatype_narrowed, :narrowing, path: path,
                                                before: old_name, after: new_name,
                                                message: "datatype narrowed")
          else
            add(:datatype_changed, :incompatible, path: path,
                                                  before: old_name, after: new_name,
                                                  message: "datatype changed")
          end
        end

        def xsd_type_covers?(super_type, sub_type)
          return true if super_type == sub_type
          return false if sub_type.nil? || super_type.nil?
          return true if %w[xs:anyType xs:anySimpleType].include?(super_type)
          return false if %w[xs:anyType xs:anySimpleType].include?(sub_type)
          return true if BROAD_STRING_TYPES.include?(super_type)
          return false if BROAD_STRING_TYPES.include?(sub_type)
          return true if super_type == "xs:double" && sub_type == "xs:float"

          ancestors(sub_type).include?(super_type)
        end

        def ancestors(type_name)
          chain = []
          current = type_name
          seen = {}
          while current && !seen[current]
            seen[current] = true
            chain << current
            break if BROAD_STRING_TYPES.include?(current)

            base = XMLSchema::Support::XSD_TYPE_BASE[
              current.to_s.split(":").last,
            ]
            current = base
          end
          chain
        end

        def compare_xml_facets(old_facets, new_facets, path)
          compare_xml_lower_bound(old_facets, new_facets, path)
          compare_xml_upper_bound(old_facets, new_facets, path)
          compare_length_bounds(old_facets, new_facets, path)
          compare_xml_pattern(old_facets[:pattern], new_facets[:pattern],
                              path)
          compare_whitespace(old_facets[:whiteSpace], new_facets[:whiteSpace],
                             path)
          compare_digit_facets(old_facets, new_facets, path)
        end

        def xml_lower_bound(facets)
          candidates = []
          if facets[:minInclusive]
            candidates << { value: facets[:minInclusive], exclusive: false }
          end
          if facets[:minExclusive]
            candidates << { value: facets[:minExclusive], exclusive: true }
          end
          candidates.max_by { |bound| [bound[:value], bound[:exclusive] ? 1 : 0] }
        rescue ArgumentError
          candidates&.first
        end

        def xml_upper_bound(facets)
          candidates = []
          if facets[:maxInclusive]
            candidates << { value: facets[:maxInclusive], exclusive: false }
          end
          if facets[:maxExclusive]
            candidates << { value: facets[:maxExclusive], exclusive: true }
          end
          candidates.min_by { |bound| [bound[:value], bound[:exclusive] ? 0 : 1] }
        rescue ArgumentError
          candidates&.first
        end

        def compare_xml_lower_bound(old_facets, new_facets, path)
          old_bound = xml_lower_bound(old_facets)
          new_bound = xml_lower_bound(new_facets)
          compare_xml_bound(old_bound, new_bound, path, :minimum, true)
        end

        def compare_xml_upper_bound(old_facets, new_facets, path)
          old_bound = xml_upper_bound(old_facets)
          new_bound = xml_upper_bound(new_facets)
          compare_xml_bound(old_bound, new_bound, path, :maximum, false)
        end

        def compare_xml_bound(old_bound, new_bound, path, kind_base,
                              lower)
          if old_bound.nil? && new_bound.nil?
            return
          elsif old_bound.nil?
            add(:"#{kind_base}_tightened", :narrowing, path: path,
                                                       after: bound_value(new_bound),
                                                       message: "#{kind_base} bound added")
            return
          elsif new_bound.nil?
            add(:"#{kind_base}_relaxed", :widening, path: path,
                                                    before: bound_value(old_bound),
                                                    message: "#{kind_base} bound removed")
            return
          end

          cmp = compare_values(new_bound[:value], old_bound[:value])
          if cmp.nil?
            add(:"#{kind_base}_changed", :unknown, path: path,
                                                   before: bound_value(old_bound),
                                                   after: bound_value(new_bound),
                                                   message: "#{kind_base} bounds not comparable")
            return
          end
          tighter = if lower
                      cmp.positive? || (cmp.zero? &&
                                new_bound[:exclusive] && !old_bound[:exclusive])
                    else
                      cmp.negative? || (cmp.zero? && new_bound[:exclusive] &&
                                  !old_bound[:exclusive])
                    end
          looser = if lower
                     cmp.negative? || (cmp.zero? &&
                               !new_bound[:exclusive] && old_bound[:exclusive])
                   else
                     cmp.positive? || (cmp.zero? && !new_bound[:exclusive] &&
                                 old_bound[:exclusive])
                   end
          if tighter
            add(:"#{kind_base}_tightened", :narrowing, path: path,
                                                       before: bound_value(old_bound),
                                                       after: bound_value(new_bound),
                                                       message: "#{kind_base} bound tightened")
          elsif looser
            add(:"#{kind_base}_relaxed", :widening, path: path,
                                                    before: bound_value(old_bound),
                                                    after: bound_value(new_bound),
                                                    message: "#{kind_base} bound relaxed")
          end
        end

        def bound_value(bound)
          bound[:value]
        end

        def compare_values(left, right)
          left <=> right
        rescue StandardError
          nil
        end

        def compare_length_bounds(old_facets, new_facets, path)
          old_min = [old_facets[:minLength], old_facets[:length]].compact.max || 0
          new_min = [new_facets[:minLength], new_facets[:length]].compact.max || 0
          if new_min > old_min
            add(:min_length_tightened, :narrowing, path: path,
                                                   before: old_min, after: new_min,
                                                   message: "minimum length tightened")
          elsif new_min < old_min
            add(:min_length_relaxed, :widening, path: path,
                                                before: old_min, after: new_min,
                                                message: "minimum length relaxed")
          end
          old_max = [old_facets[:maxLength], old_facets[:length]].compact.min
          new_max = [new_facets[:maxLength], new_facets[:length]].compact.min
          if old_max.nil? && !new_max.nil?
            add(:max_length_tightened, :narrowing, path: path, after: new_max,
                                                   message: "maximum length added")
          elsif !old_max.nil? && new_max.nil?
            add(:max_length_relaxed, :widening, path: path, before: old_max,
                                                message: "maximum length removed")
          elsif old_max && new_max && new_max < old_max
            add(:max_length_tightened, :narrowing, path: path,
                                                   before: old_max, after: new_max,
                                                   message: "maximum length tightened")
          elsif old_max && new_max && new_max > old_max
            add(:max_length_relaxed, :widening, path: path,
                                                before: old_max, after: new_max,
                                                message: "maximum length relaxed")
          end
        end

        def compare_xml_pattern(old_value, new_value, path)
          if old_value.nil? && new_value.nil?
            nil
          elsif old_value.nil?
            add(:pattern_tightened, :narrowing, path: path, after: new_value,
                                                message: "pattern facet added")
          elsif new_value.nil?
            add(:pattern_relaxed, :widening, path: path, before: old_value,
                                             message: "pattern facet removed")
          elsif old_value != new_value
            add(:pattern_changed, :unknown, path: path, before: old_value,
                                            after: new_value,
                                            message: "pattern language containment unknown")
          end
        end

        def compare_whitespace(old_value, new_value, path)
          return if old_value == new_value
          return if old_value.nil? && new_value.nil?

          add(:whitespace_changed, :unknown, path: path, before: old_value,
                                             after: new_value,
                                             message: "whiteSpace facet change is not decidable")
        end

        def compare_digit_facets(old_facets, new_facets, path)
          %i[totalDigits fractionDigits].each do |key|
            old_value = old_facets[key]
            new_value = new_facets[key]
            next if old_value == new_value

            if old_value.nil?
              add(:"#{digit_kind(key)}_tightened",
                  :narrowing, path: path, after: new_value,
                              message: "#{key} facet added")
            elsif new_value.nil?
              add(:"#{digit_kind(key)}_relaxed",
                  :widening, path: path, before: old_value,
                             message: "#{key} facet removed")
            elsif new_value < old_value
              add(:"#{digit_kind(key)}_tightened",
                  :narrowing, path: path, before: old_value,
                              after: new_value, message: "#{key} tightened")
            else
              add(:"#{digit_kind(key)}_relaxed",
                  :widening, path: path, before: old_value,
                             after: new_value, message: "#{key} relaxed")
            end
          end
        end

        def digit_kind(key)
          key.to_s.gsub(/([A-Z])/) { |letter| "_#{letter}" }.downcase
        end

        def compare_xml_enumerations(old_values, new_values, path)
          if (old_values.nil? || old_values.empty?) &&
              (new_values.nil? || new_values.empty?)
            nil
          elsif old_values.nil? || old_values.empty?
            add(:enum_added, :narrowing, path: path, after: new_values,
                                         message: "enumeration added")
          elsif new_values.nil? || new_values.empty?
            add(:enum_removed, :widening, path: path, before: old_values,
                                          message: "enumeration removed")
          else
            added = new_values - old_values
            removed = old_values - new_values
            if added.any?
              add(:enum_widened, :widening, path: path, before: old_values,
                                            after: new_values, message: "enumeration widened")
            end
            if removed.any?
              add(:enum_narrowed, :narrowing, path: path,
                                              before: old_values, after: new_values,
                                              message: "enumeration narrowed")
            end
          end
        end

        def compare_content_models(old_model, new_model, path, depth)
          if old_model.nil? && new_model.nil?
            return
          elsif old_model.nil?
            add(:content_model_narrowed, :narrowing, path: path,
                                                     after: new_model.kind,
                                                     message: "content model constraint added")
            return
          elsif new_model.nil?
            add(:content_model_widened, :widening, path: path,
                                                   before: old_model.kind, message: "content model removed")
            return
          end

          compare_range_occurrence(old_model.cardinality,
                                   new_model.cardinality, path, path)
          if old_model.kind != new_model.kind
            compare_models_of_different_kinds(old_model, new_model, path,
                                              depth)
            return
          end

          case old_model.kind
          when :sequence
            compare_ordered_particles(old_model.children, new_model.children,
                                      path, depth)
          when :all
            compare_unordered_particles(old_model.children,
                                        new_model.children, path, depth)
          when :choice
            compare_choice_particles(old_model.children, new_model.children,
                                     path, depth)
          when :wildcard
            compare_wildcard_metadata(
              { namespace: old_model.namespace,
                process_contents: old_model.process_contents },
              { namespace: new_model.namespace,
                process_contents: new_model.process_contents },
              path,
            )
          end
        end

        def compare_models_of_different_kinds(old_model, new_model, path,
                                              _depth)
          if old_model.kind == :sequence && new_model.kind == :all
            add(:content_model_widened, :widening, path: path,
                                                   before: :sequence, after: :all,
                                                   message: "ordered sequence became unordered all")
          elsif old_model.kind == :all && new_model.kind == :sequence
            add(:content_model_narrowed, :narrowing, path: path,
                                                     before: :all, after: :sequence,
                                                     message: "unordered all became ordered sequence")
          else
            add(:content_model_changed, :unknown, path: path,
                                                  before: old_model.kind, after: new_model.kind,
                                                  message: "content model kind changed")
          end
        end

        def compare_ordered_particles(old_children, new_children, path, depth)
          old_keys = old_children.map { |child| particle_key(child) }
          new_keys = new_children.map { |child| particle_key(child) }
          if old_keys == new_keys
            old_children.each_with_index do |old_child, index|
              compare_particles(
                old_child, new_children[index],
                particle_path(path, old_child), depth
              )
            end
            return
          end

          old_common = old_keys.select { |key| new_keys.include?(key) }
          new_common = new_keys.select { |key| old_keys.include?(key) }
          if old_common != new_common
            add(:element_order_changed, :incompatible, path: path,
                                                       before: old_keys, after: new_keys,
                                                       message: "ordered content model sequence changed")
          end
          compare_particle_maps(old_children, new_children, path, depth,
                                added_impact: :range, removed_impact: :range)
        end

        def compare_unordered_particles(old_children, new_children, path,
                                        depth)
          compare_particle_maps(old_children, new_children, path, depth,
                                added_impact: :range, removed_impact: :range)
        end

        def compare_choice_particles(old_children, new_children, path, depth)
          compare_particle_maps(old_children, new_children, path, depth,
                                added_impact: :widening,
                                removed_impact: :narrowing)
        end

        def compare_particle_maps(old_children, new_children, path, depth,
                                  added_impact:, removed_impact:)
          old_map = particles_by_key(old_children)
          new_map = particles_by_key(new_children)
          (old_map.keys | new_map.keys).sort_by(&:to_s).each do |key|
            old_child = old_map[key]
            new_child = new_map[key]
            child_path = particle_key_path(path, key)
            if old_child && new_child
              compare_particles(old_child, new_child, child_path, depth)
            elsif new_child
              emit_added_particle(new_child, child_path, added_impact)
            else
              emit_removed_particle(old_child, child_path, removed_impact)
            end
          end
        end

        def particles_by_key(children)
          children.each_with_object({}) do |child, out|
            key = particle_key(child)
            key = [key, out.length] if out.key?(key)
            out[key] = child
          end
        end

        def particle_key(node)
          case node.kind
          when :element then [:element, node.name.to_s]
          when :wildcard then [:wildcard]
          when :group then [:group, node.name.to_s,
                            node.content_model&.kind]
          when :group_ref then [:group_ref, node.name.to_s]
          else [node.kind, node.name.to_s]
          end
        end

        def particle_path(path, node)
          if node.kind == :element && node.name
            "#{path}/#{escape(node.name)}"
          else
            "#{path}/#{node.kind}"
          end
        end

        def particle_key_path(path, key)
          segment = if key.is_a?(Array)
                      key.compact.join(":")
                    else
                      key.to_s
                    end
          "#{path}/#{escape(segment)}"
        end

        def compare_particles(old_child, new_child, path, depth)
          compare_range_occurrence(old_child.cardinality,
                                   new_child.cardinality, path,
                                   new_child.path)
          compare_xml_node(old_child, new_child, path: path, depth: depth + 1)
        end

        def emit_added_particle(new_child, path, mode)
          impact = if mode == :widening
                     :widening
                   else
                     range_impact(Cardinality.new(min: 0, max: 0),
                                  new_child.cardinality)
                   end
          kind = particle_kind_for(new_child, :added)
          add(kind, impact, path: path, schema_path: new_child.path,
                            after: new_child.name || new_child.kind,
                            message: "#{new_child.kind} particle '#{new_child.name}' added")
        end

        def emit_removed_particle(old_child, path, mode)
          impact = if mode == :narrowing
                     :narrowing
                   else
                     range_impact(old_child.cardinality,
                                  Cardinality.new(min: 0, max: 0))
                   end
          kind = particle_kind_for(old_child, :removed)
          add(kind, impact, path: path, schema_path: old_child.path,
                            before: old_child.name || old_child.kind,
                            message: "#{old_child.kind} particle '#{old_child.name}' " \
                                     "removed")
        end

        def particle_kind_for(node, suffix)
          base = case node.kind
                 when :element then "element"
                 when :wildcard then "wildcard"
                 when :group_ref then "group"
                 else node.kind.to_s
                 end
          :"#{base}_#{suffix}"
        end

        def range_impact(old_card, new_card)
          if range_equal?(old_card, new_card)
            :equal
          elsif range_subset?(old_card, new_card)
            :widening
          elsif range_subset?(new_card, old_card)
            :narrowing
          else
            :incompatible
          end
        end

        def range_equal?(left, right)
          left.min == right.min && left.max == right.max
        end

        def range_subset?(subset, superset)
          return false if superset.min > subset.min
          return true if superset.max.nil?
          return false if subset.max.nil?

          subset.max <= superset.max
        end

        def compare_range_occurrence(old_card, new_card, path, schema_path)
          impact = range_impact(old_card, new_card)
          case impact
          when :equal then nil
          when :widening
            add(:occurrence_widened, :widening, path: path,
                                                schema_path: schema_path, before: old_card.to_h,
                                                after: new_card.to_h,
                                                message: "occurrence cardinality widened")
          when :narrowing
            add(:occurrence_narrowed, :narrowing, path: path,
                                                  schema_path: schema_path, before: old_card.to_h,
                                                  after: new_card.to_h,
                                                  message: "occurrence cardinality narrowed")
          else
            add(:occurrence_changed, :incompatible, path: path,
                                                    schema_path: schema_path, before: old_card.to_h,
                                                    after: new_card.to_h,
                                                    message: "occurrence cardinality ranges are disjoint")
          end
        end

        def compare_attributes(old_view, new_view, path, depth)
          compare_attribute_maps(old_view[:properties], new_view[:properties],
                                 path, depth, old_view[:metadata],
                                 new_view[:metadata])
        end

        def compare_attribute_maps(old_attrs, new_attrs, path, depth,
                                   old_meta, new_meta)
          old_any = old_meta[:any_attribute]
          new_any = new_meta[:any_attribute]
          (old_attrs.keys | new_attrs.keys).sort.each do |name|
            old_attr = old_attrs[name]
            new_attr = new_attrs[name]
            attr_path = "#{path}/@#{escape(name)}"
            if old_attr && new_attr
              compare_xml_node(old_attr, new_attr, path: attr_path,
                                                   depth: depth + 1)
            elsif new_attr
              if old_any
                add(:attribute_added, :unknown, path: attr_path,
                                                schema_path: new_attr.path, after: name,
                                                message: "attribute '#{name}' added alongside " \
                                                         "anyAttribute wildcard")
              else
                impact = range_impact(Cardinality.new(min: 0, max: 0),
                                      new_attr.cardinality)
                add(:attribute_added, impact, path: attr_path,
                                              schema_path: new_attr.path, after: name,
                                              message: "attribute '#{name}' added")
              end
            elsif old_attr
              if new_any
                add(:attribute_removed, :unknown, path: attr_path,
                                                  schema_path: old_attr.path, before: name,
                                                  message: "attribute '#{name}' removed alongside " \
                                                           "anyAttribute wildcard")
              else
                impact = range_impact(old_attr.cardinality,
                                      Cardinality.new(min: 0, max: 0))
                add(:attribute_removed, impact, path: attr_path,
                                                schema_path: old_attr.path, before: name,
                                                message: "attribute '#{name}' removed")
              end
            end
          end
          compare_any_attribute(old_any, new_any, path)
        end

        def compare_any_attribute(old_any, new_any, path)
          if old_any.nil? && new_any.nil?
            nil
          elsif old_any.nil?
            add(:any_attribute_added, :widening, path: "#{path}/@*",
                                                 message: "anyAttribute wildcard added")
          elsif new_any.nil?
            add(:any_attribute_removed, :narrowing, path: "#{path}/@*",
                                                    message: "anyAttribute wildcard removed")
          else
            compare_wildcard_metadata(old_any, new_any, "#{path}/@*")
          end
        end

        def compare_wildcard_nodes(old_node, new_node, path)
          compare_wildcard_metadata(old_node.metadata, new_node.metadata, path)
        end

        def compare_wildcard_metadata(old_meta, new_meta, path)
          old_ns = old_meta[:namespace]
          new_ns = new_meta[:namespace]
          if old_ns != new_ns
            if new_ns == "##any"
              add(:wildcard_widened, :widening, path: path, before: old_ns,
                                                after: new_ns,
                                                message: "wildcard namespace constraint widened")
            elsif old_ns == "##any"
              add(:wildcard_narrowed, :narrowing, path: path,
                                                  before: old_ns, after: new_ns,
                                                  message: "wildcard namespace constraint narrowed")
            else
              add(:wildcard_changed, :unknown, path: path, before: old_ns,
                                               after: new_ns,
                                               message: "wildcard namespace constraint changed")
            end
          end
          old_process = (old_meta[:process_contents] || :strict).to_sym
          new_process = (new_meta[:process_contents] || :strict).to_sym
          return if old_process == new_process

          old_rank = PROCESS_CONTENTS_RANK[old_process]
          new_rank = PROCESS_CONTENTS_RANK[new_process]
          if old_rank && new_rank && new_rank > old_rank
            add(:wildcard_widened, :widening, path: path,
                                              before: old_process, after: new_process,
                                              message: "wildcard processContents relaxed")
          elsif old_rank && new_rank && new_rank < old_rank
            add(:wildcard_narrowed, :narrowing, path: path,
                                                before: old_process, after: new_process,
                                                message: "wildcard processContents tightened")
          else
            add(:wildcard_changed, :unknown, path: path,
                                             before: old_process, after: new_process,
                                             message: "wildcard processContents changed")
          end
        end

        def compare_xml_identities(old_identities, new_identities, path,
                                   schema_path)
          old_map = xml_identity_map(old_identities)
          new_map = xml_identity_map(new_identities)
          (old_map.keys | new_map.keys).sort.each do |key|
            old_identity = old_map[key]
            new_identity = new_map[key]
            if old_identity.nil?
              add(:identity_added, :narrowing, path: path,
                                               schema_path: schema_path, after: new_identity.to_h,
                                               message: "identity constraint '#{key.last}' added")
            elsif new_identity.nil?
              add(:identity_removed, :widening, path: path,
                                                schema_path: schema_path, before: old_identity.to_h,
                                                message: "identity constraint '#{key.last}' removed")
            elsif old_identity != new_identity
              add(:identity_changed, :unknown, path: path,
                                               schema_path: schema_path, before: old_identity.to_h,
                                               after: new_identity.to_h,
                                               message: "identity constraint '#{key.last}' changed")
            end
          end
        end

        def xml_identity_map(identities)
          identities.to_h do |identity|
            [[identity.kind, identity.name.to_s], identity]
          end
        end

        def escape(value)
          value.to_s.gsub("~", "~0").gsub("/", "~1")
        end

        def add(kind, impact, path:, schema_path: nil, before: nil, after: nil,
                message: nil, keyword: nil)
          @changes << Change.new(
            kind: kind, impact: impact, path: path,
            schema_path: schema_path, before: before, after: after,
            message: message, keyword: keyword
          )
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
