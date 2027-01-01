# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity

module Canon
  module Schema
    module Compatibility
      # Structural compatibility comparer for JSON Schema 2020-12 IRs.
      #
      # The comparer walks both schema trees and emits granular
      # {Change} records with conservative impacts. Where containment
      # between two subschemas cannot be decided soundly, the change is
      # recorded with impact :unknown rather than guessed.
      class JSONSchemaComparer
        ALL_TYPES = %i[object array string number integer boolean null].freeze
        WIDENING_IMPACTS = %i[widening neutral].freeze
        NARROWING_IMPACTS = %i[narrowing neutral].freeze

        def compare(old_ir, new_ir)
          @old_ir = old_ir
          @new_ir = new_ir
          @changes = []
          @active = {}
          compare_node(old_ir.root, new_ir.root, path: "", depth: 0)
          @changes.uniq.sort_by do |change|
            [change.path, change.kind.to_s, change.message.to_s,
             change.schema_path.to_s]
          end
        end

        private

        def compare_node(old_raw, new_raw, path:, depth:)
          return if depth > 60

          old_node = resolve_node(old_raw, @old_ir, path, depth)
          new_node = resolve_node(new_raw, @new_ir, path, depth)
          return if old_node.nil? || new_node.nil?

          pair = [old_node.object_id, new_node.object_id]
          return if @active[pair]

          @active[pair] = true
          begin
            if old_node.never? || new_node.never?
              compare_never_and_universal(old_node, new_node, path)
              return
            end
            compare_types(old_node, new_node, path)
            compare_value_set(old_node, new_node, path)
            compare_numeric_facets(old_node, new_node, path)
            compare_string_facets(old_node, new_node, path)
            compare_object(old_node, new_node, path, depth)
            compare_array(old_node, new_node, path, depth)
            compare_combinators(old_node, new_node, path, depth)
            compare_identities(old_node, new_node, path)
          ensure
            @active.delete(pair)
          end
        end

        def resolve_node(node, schema_ir, path, _depth)
          return nil if node.nil?

          if node.reference?
            begin
              target = schema_ir.resolve_node(node)
              return target if target

              add(:unresolved_reference, :unknown, path: path,
                                                   schema_path: node.path, keyword: :$ref,
                                                   message: "unresolved schema reference #{node.ref.inspect}")
              return nil
            rescue RemoteRefError, InvalidSchemaError => e
              add(:unresolved_reference, :unknown, path: path,
                                                   schema_path: node.path, keyword: :$ref,
                                                   message: e.message)
              return nil
            end
          end
          node
        end

        def compare_never_and_universal(old_node, new_node, path)
          if old_node.never? && new_node.never?
            nil
          elsif old_node.never?
            add(:schema_widened, :widening, path: path,
                                            schema_path: new_node.path, before: :never,
                                            after: effective_type_set(new_node),
                                            message: "schema no longer rejects every value")
            nil
          elsif new_node.never?
            add(:schema_narrowed, :narrowing, path: path,
                                              schema_path: old_node.path,
                                              before: effective_type_set(old_node), after: :never,
                                              message: "new schema rejects every value")
            nil
          end
        end

        def effective_type_set(node)
          if node.types.any?
            return node.types
          end

          case node.kind
          when :object, :array, :string, :number, :integer, :boolean, :null
            [node.kind]
          when :union
            node.types
          end
        end

        def unconstrained?(node)
          return false unless node.kind == :any

          node.types.empty? && node.enum.nil? && !node.const? &&
            !node.fixed? && node.facets.empty? &&
            node.properties.empty? && node.pattern_properties.empty? &&
            node.additional_properties.nil? &&
            node.unevaluated_properties.nil? && node.property_names.nil? &&
            node.required.empty? && node.items.nil? &&
            node.prefix_items.empty? && node.contains.nil? &&
            node.any_of.empty? && node.one_of.empty? &&
            node.all_of.empty? && node.not_schema.nil? &&
            node.dependent_required.empty? &&
            node.dependent_schemas.empty? && node.identities.empty?
        end

        def compare_types(old_node, new_node, path)
          old_set = effective_type_set(old_node)
          new_set = effective_type_set(new_node)
          return if old_set.nil? && new_set.nil?

          if old_set.nil?
            return if new_set.nil? || covers_all?(new_set)

            add(:type_narrowed, :narrowing, path: path,
                                            schema_path: new_node.path, before: :any, after: new_set,
                                            keyword: :type,
                                            message: "unconstrained type narrowed to #{new_set.inspect}")
          elsif new_set.nil?
            return if covers_all?(old_set)

            add(:type_widened, :widening, path: path,
                                          schema_path: old_node.path, before: old_set, after: :any,
                                          keyword: :type,
                                          message: "declared type widened to any value")
          else
            old_in_new = old_set.all? { |type| type_member?(type, new_set) }
            new_in_old = new_set.all? { |type| type_member?(type, old_set) }
            return if old_in_new && new_in_old

            if old_in_new
              add(:type_widened, :widening, path: path,
                                            schema_path: old_node.path, before: old_set,
                                            after: new_set, keyword: :type,
                                            message: "accepted type set widened")
            elsif new_in_old
              add(:type_narrowed, :narrowing, path: path,
                                              schema_path: new_node.path, before: old_set,
                                              after: new_set, keyword: :type,
                                              message: "accepted type set narrowed")
            else
              add(:type_changed, :incompatible, path: path,
                                                schema_path: new_node.path, before: old_set,
                                                after: new_set, keyword: :type,
                                                message: "accepted type sets are disjoint")
            end
          end
        end

        def covers_all?(types)
          ALL_TYPES.all? { |type| type_member?(type, types) }
        end

        def type_member?(type, set)
          set.include?(type) || (type == :integer && set.include?(:number))
        end

        def compare_value_set(old_node, new_node, path)
          old_const = old_node.const?
          new_const = new_node.const?
          old_values = allowed_values(old_node)
          new_values = allowed_values(new_node)
          if old_const && new_const
            unless values_equal?(old_node.const_value, new_node.const_value)
              add(:const_changed, :incompatible, path: path,
                                                 schema_path: new_node.path, before: old_node.const_value,
                                                 after: new_node.const_value, keyword: :const,
                                                 message: "const value changed")
            end
            return
          end
          return if old_values.nil? && new_values.nil?

          if old_values.nil?
            add(:enum_added, :narrowing, path: path,
                                         schema_path: new_node.path, before: nil,
                                         after: new_values, keyword: new_const ? :const : :enum,
                                         message: "value set restricted")
            return
          end
          if new_values.nil?
            add(:enum_removed, :widening, path: path,
                                          schema_path: old_node.path, before: old_values,
                                          after: nil, keyword: old_const ? :const : :enum,
                                          message: "value set no longer restricted")
            return
          end

          added = new_values.reject do |value|
            old_values.any? { |candidate| values_equal?(candidate, value) }
          end
          removed = old_values.reject do |value|
            new_values.any? { |candidate| values_equal?(candidate, value) }
          end
          return if added.empty? && removed.empty?

          if added.any?
            add(:enum_widened, :widening, path: path,
                                          schema_path: old_node.path, before: old_values,
                                          after: new_values, keyword: :enum,
                                          message: "value set widened")
          end
          if removed.any?
            add(:enum_narrowed, :narrowing, path: path,
                                            schema_path: new_node.path, before: old_values,
                                            after: new_values, keyword: :enum,
                                            message: "value set narrowed")
          end
        end

        def allowed_values(node)
          if node.const?
            [node.const_value]
          elsif node.enum
            node.enum
          end
        end

        def values_equal?(left, right)
          left == right
        end

        def compare_numeric_facets(old_node, new_node, path)
          compare_lower_bound(lower_bound(old_node), lower_bound(new_node),
                              path, new_node.path, :minimum, :minimum)
          compare_upper_bound(upper_bound(old_node), upper_bound(new_node),
                              path, new_node.path, :maximum, :maximum)
          compare_multiple_of(old_node.facets[:multipleOf],
                              new_node.facets[:multipleOf], path,
                              new_node.path)
        end

        def lower_bound(node)
          facets = node.facets
          candidates = []
          if facets[:minimum].is_a?(Numeric)
            candidates << { value: facets[:minimum], exclusive: false,
                            keyword: :minimum }
          end
          if facets[:exclusiveMinimum].is_a?(Numeric)
            candidates << { value: facets[:exclusiveMinimum], exclusive: true,
                            keyword: :exclusiveMinimum }
          end
          candidates.max_by do |bound|
            [bound[:value], bound[:exclusive] ? 1 : 0]
          end
        end

        def upper_bound(node)
          facets = node.facets
          candidates = []
          if facets[:maximum].is_a?(Numeric)
            candidates << { value: facets[:maximum], exclusive: false,
                            keyword: :maximum }
          end
          if facets[:exclusiveMaximum].is_a?(Numeric)
            candidates << { value: facets[:exclusiveMaximum], exclusive: true,
                            keyword: :exclusiveMaximum }
          end
          candidates.min_by do |bound|
            [bound[:value], bound[:exclusive] ? 0 : 1]
          end
        end

        def compare_lower_bound(old_bound, new_bound, path, schema_path,
                                kind_base, keyword)
          if old_bound.nil? && new_bound.nil?
            return
          elsif old_bound.nil?
            add(:"#{kind_base}_tightened", :narrowing, path: path,
                                                       schema_path: schema_path, after: bound_value(new_bound),
                                                       keyword: new_bound[:keyword],
                                                       message: "#{new_bound[:keyword]} constraint added")
            return
          elsif new_bound.nil?
            add(:"#{kind_base}_relaxed", :widening, path: path,
                                                    schema_path: schema_path, before: bound_value(old_bound),
                                                    keyword: old_bound[:keyword],
                                                    message: "#{old_bound[:keyword]} constraint removed")
            return
          end

          cmp = compare_numbers(new_bound[:value], old_bound[:value])
          if cmp.nil?
            add(:"#{kind_base}_changed", :unknown, path: path,
                                                   schema_path: schema_path, before: bound_value(old_bound),
                                                   after: bound_value(new_bound),
                                                   message: "#{keyword} bounds not comparable")
            return
          end
          if cmp.positive? || (cmp.zero? && new_bound[:exclusive] &&
              !old_bound[:exclusive])
            add(:"#{kind_base}_tightened", :narrowing, path: path,
                                                       schema_path: schema_path, before: bound_value(old_bound),
                                                       after: bound_value(new_bound),
                                                       keyword: new_bound[:keyword],
                                                       message: "#{keyword} bound tightened")
          elsif cmp.negative? || (cmp.zero? && !new_bound[:exclusive] &&
              old_bound[:exclusive])
            add(:"#{kind_base}_relaxed", :widening, path: path,
                                                    schema_path: schema_path, before: bound_value(old_bound),
                                                    after: bound_value(new_bound),
                                                    keyword: new_bound[:keyword],
                                                    message: "#{keyword} bound relaxed")
          end
        end

        def compare_upper_bound(old_bound, new_bound, path, schema_path,
                                kind_base, keyword)
          if old_bound.nil? && new_bound.nil?
            return
          elsif old_bound.nil?
            add(:"#{kind_base}_tightened", :narrowing, path: path,
                                                       schema_path: schema_path, after: bound_value(new_bound),
                                                       keyword: new_bound[:keyword],
                                                       message: "#{new_bound[:keyword]} constraint added")
            return
          elsif new_bound.nil?
            add(:"#{kind_base}_relaxed", :widening, path: path,
                                                    schema_path: schema_path, before: bound_value(old_bound),
                                                    keyword: old_bound[:keyword],
                                                    message: "#{old_bound[:keyword]} constraint removed")
            return
          end

          cmp = compare_numbers(new_bound[:value], old_bound[:value])
          if cmp.nil?
            add(:"#{kind_base}_changed", :unknown, path: path,
                                                   schema_path: schema_path, before: bound_value(old_bound),
                                                   after: bound_value(new_bound),
                                                   message: "#{keyword} bounds not comparable")
            return
          end
          if cmp.negative? || (cmp.zero? && new_bound[:exclusive] &&
              !old_bound[:exclusive])
            add(:"#{kind_base}_tightened", :narrowing, path: path,
                                                       schema_path: schema_path, before: bound_value(old_bound),
                                                       after: bound_value(new_bound),
                                                       keyword: new_bound[:keyword],
                                                       message: "#{keyword} bound tightened")
          elsif cmp.positive? || (cmp.zero? && !new_bound[:exclusive] &&
              old_bound[:exclusive])
            add(:"#{kind_base}_relaxed", :widening, path: path,
                                                    schema_path: schema_path, before: bound_value(old_bound),
                                                    after: bound_value(new_bound),
                                                    keyword: new_bound[:keyword],
                                                    message: "#{keyword} bound relaxed")
          end
        end

        def bound_value(bound)
          bound[:value]
        end

        def compare_numbers(left, right)
          left <=> right
        rescue StandardError
          nil
        end

        def compare_multiple_of(old_value, new_value, path, schema_path)
          if old_value.nil? && new_value.nil?
            return
          elsif old_value.nil?
            add(:multiple_of_tightened, :narrowing, path: path,
                                                    schema_path: schema_path, after: new_value,
                                                    keyword: :multipleOf,
                                                    message: "multipleOf constraint added")
            return
          elsif new_value.nil?
            add(:multiple_of_relaxed, :widening, path: path,
                                                 schema_path: schema_path, before: old_value,
                                                 keyword: :multipleOf,
                                                 message: "multipleOf constraint removed")
            return
          end
          return if old_value == new_value

          unless old_value.is_a?(Numeric) && new_value.is_a?(Numeric) &&
              old_value.positive? && new_value.positive?
            add(:multiple_of_changed, :unknown, path: path,
                                                schema_path: schema_path, before: old_value,
                                                after: new_value, keyword: :multipleOf,
                                                message: "multipleOf relation unknown")
            return
          end
          if divisible?(new_value, old_value)
            add(:multiple_of_tightened, :narrowing, path: path,
                                                    schema_path: schema_path, before: old_value,
                                                    after: new_value, keyword: :multipleOf,
                                                    message: "multipleOf tightened")
          elsif divisible?(old_value, new_value)
            add(:multiple_of_relaxed, :widening, path: path,
                                                 schema_path: schema_path, before: old_value,
                                                 after: new_value, keyword: :multipleOf,
                                                 message: "multipleOf relaxed")
          else
            add(:multiple_of_changed, :unknown, path: path,
                                                schema_path: schema_path, before: old_value,
                                                after: new_value, keyword: :multipleOf,
                                                message: "multipleOf relation unknown")
          end
        end

        def divisible?(multiple, step)
          (multiple.to_r % step.to_r).zero?
        rescue StandardError
          false
        end

        def compare_string_facets(old_node, new_node, path)
          compare_min_length(old_node.facets[:minLength],
                             new_node.facets[:minLength], path,
                             new_node.path)
          compare_max_length(old_node.facets[:maxLength],
                             new_node.facets[:maxLength], path,
                             new_node.path)
          compare_pattern(old_node.facets[:pattern],
                          new_node.facets[:pattern], path, new_node.path)
          compare_annotation_facets(old_node, new_node, path)
        end

        def compare_min_length(old_value, new_value, path, schema_path)
          old_min = old_value || 0
          new_min = new_value || 0
          return if old_min == new_min

          if new_min > old_min
            add(:min_length_tightened, :narrowing, path: path,
                                                   schema_path: schema_path, before: old_min, after: new_min,
                                                   keyword: :minLength,
                                                   message: "minLength tightened")
          else
            add(:min_length_relaxed, :widening, path: path,
                                                schema_path: schema_path, before: old_min, after: new_min,
                                                keyword: :minLength,
                                                message: "minLength relaxed")
          end
        end

        def compare_max_length(old_value, new_value, path, schema_path)
          if old_value.nil? && new_value.nil?
            nil
          elsif old_value.nil?
            add(:max_length_tightened, :narrowing, path: path,
                                                   schema_path: schema_path, after: new_value,
                                                   keyword: :maxLength,
                                                   message: "maxLength constraint added")
          elsif new_value.nil?
            add(:max_length_relaxed, :widening, path: path,
                                                schema_path: schema_path, before: old_value,
                                                keyword: :maxLength,
                                                message: "maxLength constraint removed")
          elsif new_value < old_value
            add(:max_length_tightened, :narrowing, path: path,
                                                   schema_path: schema_path, before: old_value,
                                                   after: new_value, keyword: :maxLength,
                                                   message: "maxLength tightened")
          elsif new_value > old_value
            add(:max_length_relaxed, :widening, path: path,
                                                schema_path: schema_path, before: old_value,
                                                after: new_value, keyword: :maxLength,
                                                message: "maxLength relaxed")
          end
        end

        def compare_pattern(old_value, new_value, path, schema_path)
          if old_value.nil? && new_value.nil?
            nil
          elsif old_value.nil?
            add(:pattern_tightened, :narrowing, path: path,
                                                schema_path: schema_path, after: new_value,
                                                keyword: :pattern, message: "pattern constraint added")
          elsif new_value.nil?
            add(:pattern_relaxed, :widening, path: path,
                                             schema_path: schema_path, before: old_value,
                                             keyword: :pattern, message: "pattern constraint removed")
          elsif old_value != new_value
            add(:pattern_changed, :unknown, path: path,
                                            schema_path: schema_path, before: old_value,
                                            after: new_value, keyword: :pattern,
                                            message: "pattern language containment unknown")
          end
        end

        def compare_annotation_facets(old_node, new_node, path)
          %i[format contentEncoding contentMediaType].each do |key|
            old_value = old_node.facets[key]
            new_value = new_node.facets[key]
            next if old_value == new_value
            next if old_value.nil? && new_value.nil?

            add(:format_changed, :unknown, path: path,
                                           schema_path: new_node.path, before: old_value,
                                           after: new_value, keyword: key,
                                           message: "#{key} semantics change is not decidable")
          end
        end

        def compare_object(old_node, new_node, path, depth)
          compare_required(old_node, new_node, path)
          compare_properties(old_node, new_node, path, depth)
          compare_pattern_properties(old_node, new_node, path, depth)
          compare_additional(old_node, new_node, path, depth)
          compare_property_names(old_node, new_node, path, depth)
          compare_dependent_required(old_node, new_node, path)
          compare_dependent_schemas(old_node, new_node, path, depth)
          compare_min_properties(old_node.facets[:minProperties],
                                 new_node.facets[:minProperties], path,
                                 new_node.path)
          compare_max_properties(old_node.facets[:maxProperties],
                                 new_node.facets[:maxProperties], path,
                                 new_node.path)
        end

        def compare_required(old_node, new_node, path)
          added = new_node.required - old_node.required
          removed = old_node.required - new_node.required
          added.sort.each do |name|
            add(:required_added, :narrowing, path: path,
                                             schema_path: new_node.path, after: name,
                                             keyword: :required,
                                             message: "required property '#{name}' added")
          end
          removed.sort.each do |name|
            add(:required_removed, :widening, path: path,
                                              schema_path: old_node.path, before: name,
                                              keyword: :required,
                                              message: "required property '#{name}' removed")
          end
        end

        def compare_properties(old_node, new_node, path, depth)
          names = (old_node.properties.keys | new_node.properties.keys).sort
          names.each do |name|
            old_property = old_node.properties[name]
            new_property = new_node.properties[name]
            child_path = join_path(path, name)
            if old_property && new_property
              compare_node(old_property, new_property, path: child_path,
                                                       depth: depth + 1)
            elsif new_property
              compare_added_property(old_node, new_node, name, new_property,
                                     child_path, depth)
            else
              compare_removed_property(old_node, new_node, name, old_property,
                                       child_path, depth)
            end
          end
        end

        def compare_added_property(old_node, new_node, name, new_property,
                                   child_path, depth)
          effective = effective_property_schema(old_node, name)
          if effective == :unknown_pattern
            add(:property_added, :unknown, path: child_path,
                                           schema_path: new_node.path, after: name,
                                           keyword: :properties,
                                           message: "property '#{name}' added with overlapping " \
                                                    "patternProperties")
            return
          end
          compare_node(effective, new_property, path: child_path,
                                                depth: depth + 1)
          add(:property_added, :neutral, path: child_path,
                                         schema_path: new_node.path, after: name,
                                         keyword: :properties,
                                         message: "property '#{name}' added")
        end

        def compare_removed_property(old_node, new_node, name, old_property,
                                     child_path, depth)
          effective = effective_property_schema(new_node, name)
          if effective == :unknown_pattern
            add(:property_removed, :unknown, path: child_path,
                                             schema_path: old_node.path, before: name,
                                             keyword: :properties,
                                             message: "property '#{name}' removed with overlapping " \
                                                      "patternProperties")
            return
          end
          compare_node(old_property, effective, path: child_path,
                                                depth: depth + 1)
          add(:property_removed, :neutral, path: child_path,
                                           schema_path: old_node.path, before: name,
                                           keyword: :properties,
                                           message: "property '#{name}' removed")
        end

        def effective_property_schema(node, name)
          pattern_properties = node.pattern_properties
          unless pattern_properties.empty?
            pattern_properties.each_key do |pattern|
              return :unknown_pattern if Regexp.new(pattern).match?(name)
            rescue RegexpError
              return :unknown_pattern
            end
          end
          additional = node.additional_properties ||
            node.unevaluated_properties
          additional || Node.new(kind: :any, path: "#{node.path}/additionalProperties")
        end

        def compare_pattern_properties(old_node, new_node, path, depth)
          old_patterns = old_node.pattern_properties
          new_patterns = new_node.pattern_properties
          return if old_patterns.empty? && new_patterns.empty?

          old_keys = old_patterns.keys.sort
          new_keys = new_patterns.keys.sort
          if old_keys == new_keys
            old_keys.each do |key|
              compare_node(old_patterns[key], new_patterns[key],
                           path: "#{path}/#{escape_segment(key)}",
                           depth: depth + 1)
            end
            return
          end

          if old_keys.empty? && new_keys.length == 1
            key = new_keys.first
            old_effective = effective_property_schema(old_node, "__canon__")
            if old_effective == :unknown_pattern
              add(:pattern_property_added, :unknown, path: path,
                                                     schema_path: new_node.path, after: key,
                                                     keyword: :patternProperties,
                                                     message: "patternProperty '#{key}' added with " \
                                                              "overlapping patterns")
              return
            end
            compare_node(old_effective, new_patterns[key],
                         path: "#{path}/#{escape_segment(key)}",
                         depth: depth + 1)
            add(:pattern_property_added, :neutral, path: path,
                                                   schema_path: new_node.path, after: key,
                                                   keyword: :patternProperties,
                                                   message: "patternProperty '#{key}' added")
          elsif new_keys.empty? && old_keys.length == 1
            key = old_keys.first
            new_effective = effective_property_schema(new_node, "__canon__")
            if new_effective == :unknown_pattern
              add(:pattern_property_removed, :unknown, path: path,
                                                       schema_path: old_node.path, before: key,
                                                       keyword: :patternProperties,
                                                       message: "patternProperty '#{key}' removed with " \
                                                                "overlapping patterns")
              return
            end
            compare_node(old_patterns[key], new_effective,
                         path: "#{path}/#{escape_segment(key)}",
                         depth: depth + 1)
            add(:pattern_property_removed, :neutral, path: path,
                                                     schema_path: old_node.path, before: key,
                                                     keyword: :patternProperties,
                                                     message: "patternProperty '#{key}' removed")
          else
            add(:pattern_properties_changed, :unknown, path: path,
                                                       schema_path: new_node.path, before: old_keys,
                                                       after: new_keys, keyword: :patternProperties,
                                                       message: "patternProperties language containment unknown")
          end
        end

        def compare_additional(old_node, new_node, path, depth)
          old_schema = old_node.additional_properties
          new_schema = new_node.additional_properties
          return if old_schema.nil? && new_schema.nil?

          old_effective = old_schema || Node.new(kind: :any,
                                                 path: "#{old_node.path}/additionalProperties")
          new_effective = new_schema || Node.new(kind: :any,
                                                 path: "#{new_node.path}/additionalProperties")
          compare_node(old_effective, new_effective,
                       path: "#{path}/additionalProperties", depth: depth + 1)

          old_unevaluated = old_node.unevaluated_properties
          new_unevaluated = new_node.unevaluated_properties
          return if old_unevaluated.nil? && new_unevaluated.nil?

          old_uneval_node = old_unevaluated ||
            Node.new(kind: :any,
                     path: "#{old_node.path}/unevaluatedProperties")
          new_uneval_node = new_unevaluated ||
            Node.new(kind: :any,
                     path: "#{new_node.path}/unevaluatedProperties")
          compare_node(old_uneval_node, new_uneval_node,
                       path: "#{path}/unevaluatedProperties", depth: depth + 1)
        end

        def compare_property_names(old_node, new_node, path, depth)
          old_schema = old_node.property_names
          new_schema = new_node.property_names
          if old_schema.nil? && new_schema.nil?
            nil
          elsif old_schema.nil?
            add(:property_names_added, :narrowing, path: path,
                                                   schema_path: new_node.path, keyword: :propertyNames,
                                                   message: "propertyNames constraint added")
          elsif new_schema.nil?
            add(:property_names_removed, :widening, path: path,
                                                    schema_path: old_node.path, keyword: :propertyNames,
                                                    message: "propertyNames constraint removed")
          else
            compare_node(old_schema, new_schema,
                         path: "#{path}/propertyNames", depth: depth + 1)
          end
        end

        def compare_dependent_required(old_node, new_node, path)
          triggers = (old_node.dependent_required.keys |
            new_node.dependent_required.keys).sort
          triggers.each do |trigger|
            old_required = old_node.dependent_required[trigger] || []
            new_required = new_node.dependent_required[trigger] || []
            added = new_required - old_required
            removed = old_required - new_required
            added.sort.each do |name|
              add(:dependent_required_added, :narrowing, path: path,
                                                         schema_path: new_node.path, after: [trigger, name],
                                                         keyword: :dependentRequired,
                                                         message: "property '#{name}' now required when " \
                                                                  "'#{trigger}' is present")
            end
            removed.sort.each do |name|
              add(:dependent_required_removed, :widening, path: path,
                                                          schema_path: old_node.path, before: [trigger, name],
                                                          keyword: :dependentRequired,
                                                          message: "dependency '#{name}' on '#{trigger}' removed")
            end
          end
        end

        def compare_dependent_schemas(old_node, new_node, path, depth)
          triggers = (old_node.dependent_schemas.keys |
            new_node.dependent_schemas.keys).sort
          triggers.each do |trigger|
            old_schema = old_node.dependent_schemas[trigger]
            new_schema = new_node.dependent_schemas[trigger]
            if old_schema && new_schema
              compare_node(old_schema, new_schema,
                           path: join_path(path, trigger), depth: depth + 1)
            elsif new_schema
              if unconstrained?(new_schema)
                add(:dependent_schema_added, :neutral, path: path,
                                                       schema_path: new_node.path, after: trigger,
                                                       keyword: :dependentSchemas,
                                                       message: "unconstrained dependent schema '#{trigger}' added")
              else
                add(:dependent_schema_added, :narrowing, path: path,
                                                         schema_path: new_node.path, after: trigger,
                                                         keyword: :dependentSchemas,
                                                         message: "dependent schema '#{trigger}' added")
              end
            elsif old_schema && !unconstrained?(old_schema)
              add(:dependent_schema_removed, :widening, path: path,
                                                        schema_path: old_node.path, before: trigger,
                                                        keyword: :dependentSchemas,
                                                        message: "dependent schema '#{trigger}' removed")
            end
          end
        end

        def compare_min_properties(old_value, new_value, path, schema_path)
          old_min = old_value || 0
          new_min = new_value || 0
          return if old_min == new_min

          if new_min > old_min
            add(:min_properties_tightened, :narrowing, path: path,
                                                       schema_path: schema_path, before: old_min, after: new_min,
                                                       keyword: :minProperties,
                                                       message: "minProperties tightened")
          else
            add(:min_properties_relaxed, :widening, path: path,
                                                    schema_path: schema_path, before: old_min, after: new_min,
                                                    keyword: :minProperties,
                                                    message: "minProperties relaxed")
          end
        end

        def compare_max_properties(old_value, new_value, path, schema_path)
          if old_value.nil? && new_value.nil?
            nil
          elsif old_value.nil?
            add(:max_properties_tightened, :narrowing, path: path,
                                                       schema_path: schema_path, after: new_value,
                                                       keyword: :maxProperties,
                                                       message: "maxProperties constraint added")
          elsif new_value.nil?
            add(:max_properties_relaxed, :widening, path: path,
                                                    schema_path: schema_path, before: old_value,
                                                    keyword: :maxProperties,
                                                    message: "maxProperties constraint removed")
          elsif new_value < old_value
            add(:max_properties_tightened, :narrowing, path: path,
                                                       schema_path: schema_path, before: old_value,
                                                       after: new_value, keyword: :maxProperties,
                                                       message: "maxProperties tightened")
          elsif new_value > old_value
            add(:max_properties_relaxed, :widening, path: path,
                                                    schema_path: schema_path, before: old_value,
                                                    after: new_value, keyword: :maxProperties,
                                                    message: "maxProperties relaxed")
          end
        end

        def compare_array(old_node, new_node, path, depth)
          compare_array_items(old_node, new_node, path, depth)
          compare_prefix_items(old_node, new_node, path, depth)
          compare_contains(old_node, new_node, path, depth)
          compare_min_items(old_node.facets[:minItems],
                            new_node.facets[:minItems], path, new_node.path)
          compare_max_items(old_node.facets[:maxItems],
                            new_node.facets[:maxItems], path, new_node.path)
          compare_unique_items(old_node.facets[:uniqueItems],
                               new_node.facets[:uniqueItems], path,
                               new_node.path)
        end

        def compare_array_items(old_node, new_node, path, depth)
          old_items = old_node.items
          new_items = new_node.items
          return if old_items.nil? && new_items.nil?
          return if old_node.prefix_items.any? || new_node.prefix_items.any?

          old_effective = old_items || Node.new(kind: :any,
                                                path: "#{old_node.path}/items")
          new_effective = new_items || Node.new(kind: :any,
                                                path: "#{new_node.path}/items")
          compare_node(old_effective, new_effective,
                       path: "#{path}/items", depth: depth + 1)
        end

        def compare_prefix_items(old_node, new_node, path, depth)
          old_prefix = old_node.prefix_items
          new_prefix = new_node.prefix_items
          return if old_prefix.empty? && new_prefix.empty?

          max_length = [old_prefix.length, new_prefix.length].max
          max_length.times do |index|
            old_schema = old_prefix[index] || old_node.items ||
              Node.new(kind: :any, path: "#{old_node.path}/items")
            new_schema = new_prefix[index] || new_node.items ||
              Node.new(kind: :any, path: "#{new_node.path}/items")
            compare_node(old_schema, new_schema,
                         path: "#{path}/#{index}", depth: depth + 1)
          end
        end

        def compare_contains(old_node, new_node, path, depth)
          old_contains = old_node.contains
          new_contains = new_node.contains
          if old_contains.nil? && new_contains.nil?
            nil
          elsif old_contains.nil?
            effective_min = new_node.facets[:minContains] || 1
            if effective_min.zero? && new_node.facets[:maxContains].nil?
              return
            end

            add(:contains_added, :narrowing, path: path,
                                             schema_path: new_node.path, keyword: :contains,
                                             message: "contains constraint added")
          elsif new_contains.nil?
            old_min = old_node.facets[:minContains] || 1
            return if old_min.zero? && old_node.facets[:maxContains].nil?

            add(:contains_removed, :widening, path: path,
                                              schema_path: old_node.path, keyword: :contains,
                                              message: "contains constraint removed")
          else
            compare_node(old_contains, new_contains,
                         path: "#{path}/contains", depth: depth + 1)
            compare_min_contains(old_node.facets[:minContains] || 1,
                                 new_node.facets[:minContains] || 1, path,
                                 new_node.path)
            compare_max_contains(old_node.facets[:maxContains],
                                 new_node.facets[:maxContains], path,
                                 new_node.path)
          end
        end

        def compare_min_contains(old_value, new_value, path, schema_path)
          return if old_value == new_value

          if new_value > old_value
            add(:min_contains_tightened, :narrowing, path: path,
                                                     schema_path: schema_path, before: old_value,
                                                     after: new_value, keyword: :minContains,
                                                     message: "minContains tightened")
          else
            add(:min_contains_relaxed, :widening, path: path,
                                                  schema_path: schema_path, before: old_value,
                                                  after: new_value, keyword: :minContains,
                                                  message: "minContains relaxed")
          end
        end

        def compare_max_contains(old_value, new_value, path, schema_path)
          if old_value.nil? && new_value.nil?
            nil
          elsif old_value.nil?
            add(:max_contains_tightened, :narrowing, path: path,
                                                     schema_path: schema_path, after: new_value,
                                                     keyword: :maxContains,
                                                     message: "maxContains constraint added")
          elsif new_value.nil?
            add(:max_contains_relaxed, :widening, path: path,
                                                  schema_path: schema_path, before: old_value,
                                                  keyword: :maxContains,
                                                  message: "maxContains constraint removed")
          elsif new_value < old_value
            add(:max_contains_tightened, :narrowing, path: path,
                                                     schema_path: schema_path, before: old_value,
                                                     after: new_value, keyword: :maxContains,
                                                     message: "maxContains tightened")
          elsif new_value > old_value
            add(:max_contains_relaxed, :widening, path: path,
                                                  schema_path: schema_path, before: old_value,
                                                  after: new_value, keyword: :maxContains,
                                                  message: "maxContains relaxed")
          end
        end

        def compare_min_items(old_value, new_value, path, schema_path)
          old_min = old_value || 0
          new_min = new_value || 0
          return if old_min == new_min

          if new_min > old_min
            add(:min_items_tightened, :narrowing, path: path,
                                                  schema_path: schema_path, before: old_min, after: new_min,
                                                  keyword: :minItems, message: "minItems tightened")
          else
            add(:min_items_relaxed, :widening, path: path,
                                               schema_path: schema_path, before: old_min, after: new_min,
                                               keyword: :minItems, message: "minItems relaxed")
          end
        end

        def compare_max_items(old_value, new_value, path, schema_path)
          if old_value.nil? && new_value.nil?
            nil
          elsif old_value.nil?
            add(:max_items_tightened, :narrowing, path: path,
                                                  schema_path: schema_path, after: new_value,
                                                  keyword: :maxItems, message: "maxItems constraint added")
          elsif new_value.nil?
            add(:max_items_relaxed, :widening, path: path,
                                               schema_path: schema_path, before: old_value,
                                               keyword: :maxItems, message: "maxItems constraint removed")
          elsif new_value < old_value
            add(:max_items_tightened, :narrowing, path: path,
                                                  schema_path: schema_path, before: old_value,
                                                  after: new_value, keyword: :maxItems,
                                                  message: "maxItems tightened")
          elsif new_value > old_value
            add(:max_items_relaxed, :widening, path: path,
                                               schema_path: schema_path, before: old_value,
                                               after: new_value, keyword: :maxItems,
                                               message: "maxItems relaxed")
          end
        end

        def compare_unique_items(old_value, new_value, path, schema_path)
          old_unique = old_value == true
          new_unique = new_value == true
          return if old_unique == new_unique

          if new_unique
            add(:unique_items_tightened, :narrowing, path: path,
                                                     schema_path: schema_path, after: true, keyword: :uniqueItems,
                                                     message: "uniqueItems constraint added")
          else
            add(:unique_items_relaxed, :widening, path: path,
                                                  schema_path: schema_path, before: true,
                                                  keyword: :uniqueItems,
                                                  message: "uniqueItems constraint removed")
          end
        end

        def compare_combinators(old_node, new_node, path, depth)
          compare_any_of(old_node, new_node, path, depth)
          compare_one_of(old_node, new_node, path, depth)
          compare_all_of(old_node, new_node, path, depth)
          compare_not(old_node, new_node, path, depth)
        end

        def compare_any_of(old_node, new_node, path, depth)
          old_branches = old_node.any_of
          new_branches = new_node.any_of
          if old_branches.empty? && new_branches.empty?
            nil
          elsif old_branches.empty?
            return if new_branches.any? { |branch| unconstrained?(branch) }

            add(:any_of_added, :narrowing, path: path,
                                           schema_path: new_node.path, after: new_branches.length,
                                           keyword: :anyOf, message: "anyOf constraint added")
          elsif new_branches.empty?
            add(:any_of_removed, :widening, path: path,
                                            schema_path: old_node.path, before: old_branches.length,
                                            keyword: :anyOf, message: "anyOf constraint removed")
          else
            old_in_new = union_subset_state(old_branches, @old_ir,
                                            new_branches, @new_ir, depth)
            new_in_old = union_subset_state(new_branches, @new_ir,
                                            old_branches, @old_ir, depth)
            if old_in_new == :yes && new_in_old == :yes
              nil
            elsif old_in_new == :yes && new_in_old == :no
              add(:any_of_widened, :widening, path: path,
                                              schema_path: old_node.path, keyword: :anyOf,
                                              message: "anyOf accepted set widened")
            elsif old_in_new == :no && new_in_old == :yes
              add(:any_of_narrowed, :narrowing, path: path,
                                                schema_path: new_node.path, keyword: :anyOf,
                                                message: "anyOf accepted set narrowed")
            elsif old_in_new == :no && new_in_old == :no
              add(:any_of_changed, :incompatible, path: path,
                                                  schema_path: new_node.path, keyword: :anyOf,
                                                  message: "anyOf branch sets are incompatible")
            else
              add(:any_of_changed, :unknown, path: path,
                                             schema_path: new_node.path, keyword: :anyOf,
                                             message: "anyOf branch containment unknown")
            end
          end
        end

        def compare_one_of(old_node, new_node, path, depth)
          old_branches = old_node.one_of
          new_branches = new_node.one_of
          if old_branches.empty? && new_branches.empty?
            nil
          elsif old_branches.empty?
            add(:one_of_added, :narrowing, path: path,
                                           schema_path: new_node.path, after: new_branches.length,
                                           keyword: :oneOf, message: "oneOf constraint added")
          elsif new_branches.empty?
            add(:one_of_removed, :widening, path: path,
                                            schema_path: old_node.path, before: old_branches.length,
                                            keyword: :oneOf, message: "oneOf constraint removed")
          elsif same_branch_sets?(old_branches, @old_ir, new_branches, @new_ir,
                                  depth)
            nil
          else
            add(:one_of_changed, :unknown, path: path,
                                           schema_path: new_node.path, keyword: :oneOf,
                                           message: "oneOf branch semantics changed")
          end
        end

        def same_branch_sets?(old_branches, old_ir, new_branches, new_ir, depth)
          return false unless old_branches.length == new_branches.length

          remaining = new_branches.dup
          old_branches.each do |old_branch|
            index = remaining.index do |new_branch|
              subset?(old_branch, old_ir, new_branch, new_ir, depth + 1) &&
                subset?(new_branch, new_ir, old_branch, old_ir, depth + 1)
            end
            return false unless index

            remaining.delete_at(index)
          end
          remaining.empty?
        end

        def compare_all_of(old_node, new_node, path, depth)
          old_branches = old_node.all_of
          new_branches = new_node.all_of
          if old_branches.empty? && new_branches.empty?
            nil
          elsif old_branches.empty?
            return if new_branches.all? { |branch| unconstrained?(branch) }

            add(:all_of_added, :narrowing, path: path,
                                           schema_path: new_node.path, after: new_branches.length,
                                           keyword: :allOf, message: "allOf constraint added")
          elsif new_branches.empty?
            return if old_branches.all? { |branch| unconstrained?(branch) }

            add(:all_of_removed, :widening, path: path,
                                            schema_path: old_node.path, before: old_branches.length,
                                            keyword: :allOf, message: "allOf constraint removed")
          elsif old_branches.length == new_branches.length
            changes = []
            old_branches.each_with_index do |old_branch, index|
              new_branch = new_branches[index]
              probe_changes(old_branch, @old_ir, new_branch, @new_ir,
                            depth + 1).each { |change| changes << change }
            end
            impacts = changes.map(&:impact).uniq
            if impacts.empty? || changes.all?(&:neutral?)
              nil
            elsif impacts.all? { |impact| WIDENING_IMPACTS.include?(impact) }
              add(:all_of_widened, :widening, path: path,
                                              schema_path: old_node.path, keyword: :allOf,
                                              message: "allOf branches widened")
            elsif impacts.all? { |impact| NARROWING_IMPACTS.include?(impact) }
              add(:all_of_narrowed, :narrowing, path: path,
                                                schema_path: new_node.path, keyword: :allOf,
                                                message: "allOf branches narrowed")
            else
              add(:all_of_changed, :unknown, path: path,
                                             schema_path: new_node.path, keyword: :allOf,
                                             message: "allOf branch changes are not comparable")
            end
          else
            old_minus_new, new_minus_old = branch_set_difference(
              old_branches, @old_ir, new_branches, @new_ir, depth
            )
            if new_minus_old.empty? && old_minus_new.any?
              add(:all_of_widened, :widening, path: path,
                                              schema_path: old_node.path, keyword: :allOf,
                                              message: "allOf constraints reduced")
            elsif old_minus_new.empty? && new_minus_old.any?
              add(:all_of_narrowed, :narrowing, path: path,
                                                schema_path: new_node.path, keyword: :allOf,
                                                message: "allOf constraints added")
            elsif old_minus_new.empty? && new_minus_old.empty?
              nil
            else
              add(:all_of_changed, :unknown, path: path,
                                             schema_path: new_node.path, keyword: :allOf,
                                             message: "allOf constraints changed")
            end
          end
        end

        def branch_set_difference(old_branches, old_ir, new_branches, new_ir,
                                  depth)
          old_remaining = old_branches.reject do |old_branch|
            new_branches.any? do |new_branch|
              equivalent_branches?(old_branch, old_ir, new_branch, new_ir,
                                   depth)
            end
          end
          new_remaining = new_branches.reject do |new_branch|
            old_branches.any? do |old_branch|
              equivalent_branches?(old_branch, old_ir, new_branch, new_ir,
                                   depth)
            end
          end
          [old_remaining, new_remaining]
        end

        def equivalent_branches?(left, left_ir, right, right_ir, depth)
          subset?(left, left_ir, right, right_ir, depth + 1) &&
            subset?(right, right_ir, left, left_ir, depth + 1)
        end

        def compare_not(old_node, new_node, path, depth)
          old_not = old_node.not_schema
          new_not = new_node.not_schema
          if old_not.nil? && new_not.nil?
            nil
          elsif old_not.nil?
            return if new_not.never?

            add(:not_added, :narrowing, path: path,
                                        schema_path: new_node.path, keyword: :not,
                                        message: "not constraint added")
          elsif new_not.nil?
            return if old_not.never?

            add(:not_removed, :widening, path: path,
                                         schema_path: old_node.path, keyword: :not,
                                         message: "not constraint removed")
          else
            old_in_new = subset?(old_not, @old_ir, new_not, @new_ir, depth + 1)
            new_in_old = subset?(new_not, @new_ir, old_not, @old_ir, depth + 1)
            if old_in_new && new_in_old
              nil
            elsif old_in_new
              add(:not_changed, :narrowing, path: path,
                                            schema_path: new_node.path, keyword: :not,
                                            message: "not target widened, rejecting more values")
            elsif new_in_old
              add(:not_changed, :widening, path: path,
                                           schema_path: old_node.path, keyword: :not,
                                           message: "not target narrowed, rejecting fewer values")
            else
              add(:not_changed, :unknown, path: path,
                                          schema_path: new_node.path, keyword: :not,
                                          message: "not target containment unknown")
            end
          end
        end

        def subset?(subset_node, subset_ir, superset_node, superset_ir, depth)
          subset_state(subset_node, subset_ir, superset_node, superset_ir,
                       depth) == :yes
        end

        # Three-valued containment: :yes, :no or :unknown.
        def subset_state(subset_node, subset_ir, superset_node, superset_ir,
                         depth)
          return :unknown if depth > 30

          changes = probe_changes(subset_node, subset_ir, superset_node,
                                  superset_ir, depth)
          return :unknown if changes.any?(&:unknown?)
          return :no if changes.any? do |change|
            change.narrowing? || change.incompatible?
          end

          :yes
        end

        def union_subset_state(left_branches, left_ir, right_branches,
                               right_ir, depth)
          states = left_branches.map do |left_branch|
            branch_states = right_branches.map do |right_branch|
              subset_state(left_branch, left_ir, right_branch, right_ir,
                           depth + 1)
            end
            if branch_states.include?(:yes)
              :yes
            elsif branch_states.include?(:unknown)
              :unknown
            else
              :no
            end
          end
          return :no if states.include?(:no)
          return :unknown if states.include?(:unknown)

          :yes
        end

        def probe_changes(old_node, old_ir, new_node, new_ir, depth)
          saved = [@old_ir, @new_ir, @changes, @active]
          @old_ir = old_ir
          @new_ir = new_ir
          @changes = []
          @active = {}
          begin
            compare_node(old_node, new_node, path: "", depth: depth)
            @changes.dup
          ensure
            @old_ir, @new_ir, @changes, @active = saved
          end
        end

        def compare_identities(old_node, new_node, path)
          old_map = identity_map(old_node.identities)
          new_map = identity_map(new_node.identities)
          (old_map.keys | new_map.keys).sort.each do |key|
            old_identity = old_map[key]
            new_identity = new_map[key]
            if old_identity.nil?
              add(:identity_added, :neutral, path: path,
                                             schema_path: new_node.path, after: new_identity.to_h,
                                             keyword: :identities,
                                             message: "identity hint '#{key.last}' added")
            elsif new_identity.nil?
              add(:identity_removed, :neutral, path: path,
                                               schema_path: old_node.path, before: old_identity.to_h,
                                               keyword: :identities,
                                               message: "identity hint '#{key.last}' removed")
            elsif old_identity != new_identity
              add(:identity_changed, :neutral, path: path,
                                               schema_path: new_node.path, before: old_identity.to_h,
                                               after: new_identity.to_h, keyword: :identities,
                                               message: "identity hint '#{key.last}' changed")
            end
          end
        end

        def identity_map(identities)
          identities.to_h do |identity|
            [[identity.kind, identity.name.to_s], identity]
          end
        end

        def join_path(path, segment)
          "#{path}/#{escape_segment(segment)}"
        end

        def escape_segment(segment)
          segment.to_s.gsub("~", "~0").gsub("/", "~1")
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
