# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName, Naming/PredicateMethod

module Canon
  module Schema
    module AwareMerge
      # Schema-aware three-way merge over the typed JSON/YAML/TOML
      # instance model. Objects/tables are unordered maps, arrays are
      # ordered, keyed arrays align by schema identities or match_by,
      # and scalar comparisons use ValueComparator typed value spaces.
      class InstanceMerge
        include Helpers

        Outcome = Struct.new(:value, :present, :schema_node, keyword_init: true)
        Hunk = Struct.new(:start, :stop, :items)
        Elementwise = Struct.new(:start, :base, :ours, :theirs)

        IDENTITY_KINDS = %i[key_hint unique_hint key unique id xml_id].freeze
        ANCHOR_IDENTITY_FIELDS = %w[$anchor @anchor].freeze
        JOIN_KEY_SEPARATOR = "\u0000"
        ARRAY_MERGE_CELL_BUDGET = 4_000_000

        class UnionFind
          def initialize(length)
            @parent = (0...length).to_a
          end

          def find(index)
            root = index
            root = @parent[root] while @parent[root] != root
            current = index
            while @parent[current] != root
              nxt = @parent[current]
              @parent[current] = root
              current = nxt
            end
            root
          end

          def union(left, right)
            left_root = find(left)
            right_root = find(right)
            return if left_root == right_root

            if left_root < right_root
              @parent[right_root] = left_root
            else
              @parent[left_root] = right_root
            end
          end
        end

        def initialize(ir, options)
          @ir = ir
          @format = options[:format]
          @tolerance = options[:tolerance]
          @unicode_normalization = options[:unicode_normalization]
          @match_by_spec = options[:match_by_spec]
          @yaml_schema = options[:yaml_schema]
          @classifier = options[:classifier]
        end

        def merge(base, ours, theirs)
          base_doc = build_doc(base)
          ours_doc = build_doc(ours)
          theirs_doc = build_doc(theirs)
          conflicts = []
          root_outcome = merge_nodes(
            base_doc.root, ours_doc.root, theirs_doc.root,
            path: "", schema_node: @ir.root, conflicts: conflicts,
            identity_key: nil, required: false
          )
          merged_value = root_outcome.present ? root_outcome.value : nil
          merged_value = nil if absent?(merged_value)
          validate_merged(merged_value, base_doc, ours_doc, theirs_doc,
                          conflicts)
          conflicts = sort_and_uniquify_conflicts(conflicts)
          Canon::Merge::Result.new(
            merged: render_merged(merged_value),
            conflicts: conflicts,
            format: @format,
            schema: @ir,
          )
        end

        private

        def build_doc(document)
          AwareMerge.build_typed(document, @format, @ir,
                                 yaml_schema: @yaml_schema)
        end

        def render_merged(value)
          case @format
          when :json then Canon::Json::JCS.serialize(value)
          when :toml then Canon::Patch.render(value, :toml)
          else Canon::Patch.render(value, :yaml)
          end
        end

        def effective_schema(node)
          return nil unless node
          return @ir.resolve_ref(node.ref) || node if
            node.kind == :ref && node.ref

          node
        end

        def node_value(node)
          return absent if node.nil?

          node.value
        end

        def explicit?(node)
          !node.nil? && node.present
        end

        def map_node?(node)
          value = node_value(node)
          !absent?(value) && value.is_a?(Hash)
        end

        def array_node?(node)
          value = node_value(node)
          !absent?(value) && value.is_a?(Array)
        end

        def same_value?(left, right, schema)
          return true if left.nil? && right.nil?
          return false if left.nil? || right.nil?

          left_value = left.value
          right_value = right.value
          if left_value.is_a?(Hash) && right_value.is_a?(Hash)
            return same_map_value?(left, right, schema)
          end
          if left_value.is_a?(Array) && right_value.is_a?(Array)
            return same_array_value?(left, right, schema)
          end
          return left_value == right_value if
            left_value.is_a?(Hash) || right_value.is_a?(Hash) ||
              left_value.is_a?(Array) || right_value.is_a?(Array)

          scalar_compare(left_value, right_value,
                         schema || left.schema_node || right.schema_node,
                         lexical: false).equivalent?
        end

        def same_map_value?(left, right, schema)
          left_props = left.properties
          right_props = right.properties
          keys = left_props.keys | right_props.keys
          keys.all? do |key|
            child_schema = child_schema_for(schema, key, left_props[key],
                                            right_props[key])
            same_value?(left_props[key], right_props[key], child_schema)
          end
        end

        def same_array_value?(left, right, schema)
          return false unless left.children.length == right.children.length

          item_schema = item_schema_for(schema, left, right)
          left.children.zip(right.children).all? do |left_child, right_child|
            same_value?(left_child, right_child, item_schema)
          end
        end

        def child_schema_for(schema, key, *nodes)
          schema = effective_schema(schema)
          found = schema&.properties&.[](key.to_s)
          return effective_schema(found) if found

          schema&.pattern_properties&.each do |pattern, child|
            return effective_schema(child) if Regexp.new(pattern).match?(key.to_s)
          rescue RegexpError
            next
          end
          nodes.compact.each do |node|
            return effective_schema(node.schema_node) if node.schema_node
          end
          additional = schema&.additional_properties
          return nil if additional.nil? || additional.never?

          effective_schema(additional)
        end

        def item_schema_for(schema, *nodes)
          schema = effective_schema(schema)
          return effective_schema(schema.items) if schema&.items
          return effective_schema(schema.prefix_items.first) if
            schema&.prefix_items&.any?

          nodes.compact.each do |node|
            child = node.children.first
            return effective_schema(child.schema_node) if child&.schema_node
          end
          nil
        end

        def merge_nodes(base, ours, theirs, path:, schema_node:, conflicts:,
                        identity_key:, required: false)
          schema = effective_schema(
            schema_node || base&.schema_node || ours&.schema_node ||
              theirs&.schema_node,
          )
          enforce_fixed(schema, base, ours, theirs, path, conflicts,
                        identity_key)
          outcome = if map_node?(base) && map_node?(ours) && map_node?(theirs)
                      merge_map(base, ours, theirs, path: path,
                                                    schema: schema,
                                                    conflicts: conflicts,
                                                    identity_key: identity_key)
                    elsif array_node?(base) && array_node?(ours) &&
                        array_node?(theirs)
                      merge_array(base, ours, theirs, path: path,
                                                      schema: schema,
                                                      conflicts: conflicts,
                                                      identity_key: identity_key)
                    elsif same_value?(ours, theirs, schema)
                      outcome_from_node(ours, base, ours, theirs, schema)
                    elsif same_value?(ours, base, schema)
                      outcome_from_node(theirs, base, ours, theirs, schema)
                    elsif same_value?(theirs, base, schema)
                      outcome_from_node(ours, base, ours, theirs, schema)
                    else
                      merge_changed(base, ours, theirs, path: path,
                                                        schema: schema, conflicts: conflicts,
                                                        identity_key: identity_key)
                    end
          enforce_required(outcome, base, ours, theirs, path: path,
                                                        schema: schema, conflicts: conflicts,
                                                        identity_key: identity_key, required: required)
        end

        def outcome_from_node(chosen, base, ours, theirs, schema)
          value = node_value(chosen)
          present = if same_value?(chosen, base, schema)
                      merge_presence(explicit?(base), explicit?(ours),
                                     explicit?(theirs))
                    else
                      explicit?(chosen)
                    end
          present = false if absent?(value)
          Outcome.new(value: value, present: present, schema_node: schema)
        end

        def merge_changed(base, ours, theirs, path:, schema:, conflicts:,
                          identity_key:)
          base_value = node_value(base)
          ours_value = node_value(ours)
          theirs_value = node_value(theirs)
          if absent?(base_value)
            return merge_both_added(base, ours, theirs, path: path,
                                                        schema: schema, conflicts: conflicts,
                                                        identity_key: identity_key)
          end

          if absent?(ours_value) || absent?(theirs_value)
            add_conflict(
              conflicts, path: path, base: base_value, ours: ours_value,
                         theirs: theirs_value, reason: :modify_delete,
                         schema_node: schema, change_kind: :modify_delete,
                         identity_key: identity_key,
                         message: "one side modified the value while the other deleted it"
            )
            return Outcome.new(value: ours_value,
                               present: !absent?(ours_value),
                               schema_node: schema)
          end

          if base_value.is_a?(Hash) && ours_value.is_a?(Hash) &&
              theirs_value.is_a?(Hash)
            return merge_map(base, ours, theirs, path: path, schema: schema,
                                                 conflicts: conflicts,
                                                 identity_key: identity_key)
          end

          if base_value.is_a?(Array) && ours_value.is_a?(Array) &&
              theirs_value.is_a?(Array)
            return merge_array(base, ours, theirs, path: path, schema: schema,
                                                   conflicts: conflicts,
                                                   identity_key: identity_key)
          end

          if type_conflict?(base_value, ours_value, theirs_value)
            add_conflict(
              conflicts, path: path, base: base_value, ours: ours_value,
                         theirs: theirs_value, reason: :value,
                         schema_node: schema, change_kind: :type_mismatch,
                         identity_key: identity_key,
                         message: "typed value kind differs between base and sides"
            )
          else
            add_conflict(
              conflicts, path: path, base: base_value, ours: ours_value,
                         theirs: theirs_value, reason: :value,
                         schema_node: schema,
                         change_kind: scalar_conflict_kind(schema, base_value,
                                                           ours_value, theirs_value),
                         identity_key: identity_key,
                         message: "both sides changed the value differently"
            )
          end
          Outcome.new(value: ours_value, present: explicit?(ours),
                      schema_node: schema)
        end

        def value_class(value)
          case value
          when Hash then :map
          when Array then :array
          when nil then :null
          when TrueClass, FalseClass then :boolean
          when Integer then :integer
          when Float then :number
          when String then :string
          else value.class
          end
        end

        def type_conflict?(base_value, ours_value, theirs_value)
          return false if [base_value, ours_value, theirs_value].all?(Numeric)

          value_class(base_value) != value_class(ours_value) ||
            value_class(base_value) != value_class(theirs_value)
        end

        def scalar_conflict_kind(schema, _base, _ours, _theirs)
          space = schema&.value_space || schema&.datatype&.value_space
          return :typed_value if space && space.kind != :any

          :value
        end

        def merge_both_added(_base, ours, theirs, path:, schema:, conflicts:,
                             identity_key:)
          ours_value = node_value(ours)
          theirs_value = node_value(theirs)
          add_conflict(
            conflicts, path: path, base: absent, ours: ours_value,
                       theirs: theirs_value, reason: :add_add, schema_node: schema,
                       change_kind: :add_add, identity_key: identity_key,
                       message: "both sides added the value differently"
          )
          Outcome.new(value: ours_value, present: explicit?(ours),
                      schema_node: schema)
        end

        # --- maps ---------------------------------------------------------------

        def merge_map(base, ours, theirs, path:, schema:, conflicts:,
                      identity_key:)
          base_props = properties_of(base)
          ours_props = properties_of(ours)
          theirs_props = properties_of(theirs)
          keys = ordered_keys(base_props, ours_props, theirs_props)
          merged = {}
          keys.each do |key|
            base_child = base_props[key]
            ours_child = ours_props[key]
            theirs_child = theirs_props[key]
            child_schema = child_schema_for(schema, key, base_child,
                                            ours_child, theirs_child)
            required = schema&.required&.include?(key.to_s) || false
            outcome = merge_nodes(
              base_child, ours_child, theirs_child,
              path: pointer_child(path, key), schema_node: child_schema,
              conflicts: conflicts, identity_key: identity_key,
              required: required
            )
            if outcome.present && !absent?(outcome.value)
              merged[key.to_s] = outcome.value
            end
          end
          check_required_properties(schema, keys, merged, path, conflicts)
          Outcome.new(value: merged, present: true, schema_node: schema)
        end

        def properties_of(node)
          return {} if node.nil?
          return node.properties if node.value.is_a?(Hash)

          {}
        end

        def ordered_keys(*maps)
          keys = []
          seen = {}
          maps.each do |map|
            map.each_key do |key|
              next if seen.key?(key.to_s)

              seen[key.to_s] = true
              keys << key.to_s
            end
          end
          keys
        end

        def check_required_properties(schema, keys, merged, path, conflicts)
          return unless schema

          schema.required.each do |name|
            next if keys.include?(name) || merged.key?(name)

            child_schema = effective_schema(schema.properties[name])
            add_conflict(
              conflicts, path: pointer_child(path, name), base: nil,
                         ours: nil, theirs: nil, reason: :required,
                         schema_node: child_schema, schema_required: true,
                         change_kind: :missing_required,
                         message: "required property '#{name}' is missing"
            )
          end
        end

        def enforce_required(outcome, base, ours, theirs, path:, schema:,
                             conflicts:, identity_key:, required:)
          return outcome unless required

          emitted = outcome.present && !absent?(outcome.value)
          return outcome if emitted

          base_value = node_value(base)
          ours_value = node_value(ours)
          theirs_value = node_value(theirs)
          if absent?(base_value) && absent?(ours_value) && absent?(theirs_value)
            return outcome
          end

          add_conflict(
            conflicts, path: path, base: base_value, ours: ours_value,
                       theirs: theirs_value, reason: :required, schema_node: schema,
                       schema_required: true, change_kind: :missing_required,
                       identity_key: identity_key,
                       message: "required property or element is missing"
          )
          return outcome if absent?(ours_value) || !explicit?(ours)

          Outcome.new(value: ours_value, present: true, schema_node: schema)
        end

        # --- fixed / const ------------------------------------------------------

        def enforce_fixed(schema, base, ours, theirs, path, conflicts,
                          identity_key)
          return unless schema && (schema.fixed? || schema.const?)

          fixed = schema.fixed? ? schema.fixed_value : schema.const_value
          values = [node_value(base), node_value(ours), node_value(theirs)]
          return if values.all? { |value| absent?(value) }
          return if values.all? do |value|
            absent?(value) || typed_equivalent?(value, fixed, schema)
          end

          add_conflict(
            conflicts, path: path, base: values[0], ours: values[1],
                       theirs: values[2], reason: :fixed_violation,
                       schema_node: schema, change_kind: :fixed_violation,
                       identity_key: identity_key,
                       message: "value violates the schema fixed value #{fixed.inspect}"
          )
        end

        def typed_equivalent?(left, right, schema)
          return true if left == right
          if left.is_a?(Hash) && right.is_a?(Hash)
            return canonical_value_key(left) == canonical_value_key(right)
          end
          if left.is_a?(Array) && right.is_a?(Array)
            return canonical_value_key(left) == canonical_value_key(right)
          end

          scalar_compare(left, right, schema, lexical: false).equivalent?
        end

        def canonical_value_key(value)
          case value
          when Hash
            value.keys.map(&:to_s).sort.map do |key|
              [key, canonical_value_key(value[key] || value[key.to_sym])]
            end
          when Array
            value.map { |item| canonical_value_key(item) }
          else
            value
          end
        end

        # --- arrays -------------------------------------------------------------

        def merge_array(base, ours, theirs, path:, schema:, conflicts:,
                        identity_key:)
          schema = effective_schema(schema)
          item_schema = item_schema_for(schema, base, ours, theirs)
          identity = array_identity(schema, base, ours, theirs)
          base_children = base.children
          ours_children = ours.children
          theirs_children = theirs.children
          if identity && all_keyed?(identity, base_children, ours_children,
                                    theirs_children)
            return merge_keyed_array(
              base_children, ours_children, theirs_children,
              path: path, schema: schema, item_schema: item_schema,
              identity: identity, conflicts: conflicts
            )
          end

          merge_positional_array(
            base_children, ours_children, theirs_children,
            path: path, schema: schema, item_schema: item_schema,
            conflicts: conflicts, identity_key: identity_key
          )
        end

        def array_identity(schema, base, ours, theirs)
          if @match_by_spec&.key?
            return {
              fields: [@match_by_spec.segments],
              display_field: @match_by_spec.display,
              unordered: @match_by_spec.unordered,
              source: :match_by,
              name: @match_by_spec.display,
            }
          end

          candidates = []
          schema_candidates = [
            schema, effective_schema(schema&.items),
            base.children.first&.schema_node,
            ours.children.first&.schema_node,
            theirs.children.first&.schema_node
          ].compact
          schema_candidates.each do |node|
            node.identities.each do |identity|
              next unless IDENTITY_KINDS.include?(identity.kind)
              next if identity.fields.empty?

              candidates << [node, identity]
            end
          end
          return nil if candidates.empty?

          node, identity = candidates.min_by do |_, id|
            id.kind.to_s.include?("unique") ? 1 : 0
          end
          fields = identity.fields.map { |field| split_field(field) }
          {
            fields: fields,
            display_field: identity.fields.join(","),
            unordered: false,
            source: :schema,
            name: identity.name,
            schema_node: node,
          }
        end

        def split_field(field)
          text = field.to_s
          if text.start_with?("/")
            text.delete_prefix("/").split("/").map do |token|
              token.gsub("~1", "/").gsub("~0", "~")
            end
          else
            text.split(/[.\/]/)
          end
        end

        def all_keyed?(identity, *arrays)
          arrays.all? do |array|
            array.all? { |node| node_identity(node, identity) }
          end
        end

        def node_identity(node, identity)
          return nil unless node.value.is_a?(Hash)

          values = identity[:fields].map do |segments|
            field = segments.is_a?(Array) ? segments.join("/") : segments.to_s
            if ANCHOR_IDENTITY_FIELDS.include?(field)
              node.yaml_anchor
            else
              field_value(node.value, segments)
            end
          end
          return nil if values.any?(&:nil?)

          key = values.map { |item| identity_scalar_key(item) }.join(JOIN_KEY_SEPARATOR)
          display = values.map { |item| identity_display(item) }.join(",")
          [key, display]
        end

        def field_value(value, segments)
          current = value
          segments.each do |segment|
            return nil unless current.is_a?(Hash)

            current = if current.key?(segment)
                        current[segment]
                      elsif current.key?(segment.to_sym)
                        current[segment.to_sym]
                      end
          end
          current
        end

        def identity_scalar_key(value)
          case value
          when Numeric then "num:#{value.to_r}"
          when TrueClass, FalseClass then "bool:#{value}"
          when String then "str:#{value}"
          when nil then "nil"
          else "json:#{canonical_value_key(value)}"
          end
        end

        def identity_display(value)
          case value
          when nil then "nil"
          when String then value
          when Numeric, TrueClass, FalseClass then value.to_s
          else value.to_s
          end
        end

        def identity_label(identity, display)
          "#{identity[:display_field]}=#{display}"
        end

        def item_path(path, identity, display)
          "#{path}/#{identity[:display_field]}=#{display}"
        end

        def indexed_entries(children, identity, path, conflicts, _schema)
          entries = {}
          children.each_with_index do |node, index|
            found = node_identity(node, identity)
            if found.nil?
              key = "\u0000unkeyed:#{index}"
              entries[key] = {
                index: index, key: key, display: index.to_s,
                node: node, label: nil
              }
            else
              key, display = found
              if entries.key?(key)
                add_conflict(
                  conflicts, path: item_path(path, identity, display),
                             base: node.value, ours: node.value, theirs: node.value,
                             reason: :identity_violation,
                             schema_node: identity[:schema_node] || node.schema_node,
                             change_kind: :duplicate_identity,
                             message: "duplicate identity key #{identity_label(identity, display)}"
                )
              else
                entries[key] = {
                  index: index, key: key, display: display,
                  node: node, label: identity_label(identity, display)
                }
              end
            end
          end
          entries
        end

        def merge_keyed_array(base_children, ours_children, theirs_children,
                              path:, schema:, item_schema:, identity:,
                              conflicts:)
          base_entries = indexed_entries(base_children, identity, path,
                                         conflicts, schema)
          ours_entries = indexed_entries(ours_children, identity, path,
                                         conflicts, schema)
          theirs_entries = indexed_entries(theirs_children, identity, path,
                                           conflicts, schema)
          merged = {}
          displays = {}
          process_keys = (base_entries.keys + ours_entries.keys +
            theirs_entries.keys).uniq
          process_keys.each do |key|
            base_entry = base_entries[key]
            ours_entry = ours_entries[key]
            theirs_entry = theirs_entries[key]
            display = (ours_entry || theirs_entry || base_entry)[:display]
            displays[key] = display
            label = (ours_entry || theirs_entry || base_entry)[:label] ||
              identity_label(identity, display)
            item_path_value = if identity[:display_field]
                                item_path(path, identity, display)
                              else
                                pointer_child(path, display)
                              end
            outcome = merge_keyed_entry(
              base_entry, ours_entry, theirs_entry,
              path: item_path_value, item_schema: item_schema,
              label: label, conflicts: conflicts
            )
            next if outcome.nil?

            if outcome.present && !absent?(outcome.value)
              merged[key] = outcome.value
            end
          end
          survivors = merged.keys
          order = merged_key_order(base_entries.keys, ours_entries.keys,
                                   theirs_entries.keys, survivors, displays,
                                   path, conflicts, schema, identity)
          values = order.map { |key| merged[key] }
          Outcome.new(value: values, present: true, schema_node: schema)
        end

        def merge_keyed_entry(base_entry, ours_entry, theirs_entry,
                              path:, item_schema:, label:, conflicts:)
          if base_entry.nil?
            if ours_entry && theirs_entry
              outcome = merge_nodes(
                nil, ours_entry[:node], theirs_entry[:node],
                path: path, schema_node: item_schema, conflicts: conflicts,
                identity_key: label
              )
              return outcome
            end
            entry = ours_entry || theirs_entry
            return Outcome.new(value: entry[:node].value, present: true,
                               schema_node: item_schema)
          end

          if ours_entry.nil? && theirs_entry.nil?
            return nil
          end

          if ours_entry.nil?
            unchanged = same_value?(theirs_entry[:node], base_entry[:node],
                                    item_schema)
            if unchanged
              return nil
            end

            add_conflict(
              conflicts, path: path, base: base_entry[:node].value,
                         ours: nil, theirs: theirs_entry[:node].value,
                         reason: :modify_delete, schema_node: item_schema,
                         change_kind: :modify_delete, identity_key: label,
                         message: "keyed item #{label} was modified and deleted"
            )
            return nil
          end
          if theirs_entry.nil?
            unchanged = same_value?(ours_entry[:node], base_entry[:node],
                                    item_schema)
            return nil if unchanged

            add_conflict(
              conflicts, path: path, base: base_entry[:node].value,
                         ours: ours_entry[:node].value, theirs: nil,
                         reason: :modify_delete, schema_node: item_schema,
                         change_kind: :modify_delete, identity_key: label,
                         message: "keyed item #{label} was modified and deleted"
            )
            return Outcome.new(value: ours_entry[:node].value, present: true,
                               schema_node: item_schema)
          end

          merge_nodes(
            base_entry[:node], ours_entry[:node], theirs_entry[:node],
            path: path, schema_node: item_schema, conflicts: conflicts,
            identity_key: label
          )
        end

        def merged_key_order(base_order, ours_order, theirs_order, survivors,
                             displays, path, conflicts, schema, identity)
          base_keys = base_order & survivors
          ours_base = ours_order.select { |key| base_keys.include?(key) }
          theirs_base = theirs_order.select { |key| base_keys.include?(key) }
          chosen = if identity[:unordered]
                     base_keys.dup
                   elsif ours_base == base_keys && theirs_base == base_keys
                     base_keys.dup
                   elsif ours_base == base_keys
                     theirs_order & survivors
                   elsif theirs_base == base_keys
                     ours_order & survivors
                   elsif ours_base == theirs_base
                     ours_order & survivors
                   else
                     add_conflict(
                       conflicts, path: path,
                                  base: base_order.map { |key| displays[key] || key },
                                  ours: ours_order.map { |key| displays[key] || key },
                                  theirs: theirs_order.map { |key| displays[key] || key },
                                  reason: :sequence_overlap, schema_node: schema,
                                  change_kind: :sequence_overlap,
                                  message: "keyed array order changed differently on both sides"
                     )
                     ours_order & survivors
                   end
          chosen = insert_missing_order(chosen, ours_order, survivors)
          insert_missing_order(chosen, theirs_order, survivors)
        end

        def insert_missing_order(order, reference, survivors)
          (reference & survivors).each do |key|
            next if order.include?(key)

            ref_index = reference.index(key)
            predecessor = reference[0...ref_index].reverse.find do |item|
              order.include?(item)
            end
            position = predecessor ? order.index(predecessor) + 1 : 0
            order.insert(position, key)
          end
          order
        end

        # --- positional sequences ----------------------------------------------

        def merge_positional_array(base, ours, theirs, path:, schema:,
                                   item_schema:, conflicts:, identity_key:)
          if sequence_equal?(base, ours, item_schema) &&
              sequence_equal?(base, theirs, item_schema)
            return Outcome.new(value: ours.map(&:value), present: true,
                               schema_node: schema)
          end

          ours_hunks = side_hunks(base, ours, item_schema)
          theirs_hunks = side_hunks(base, theirs, item_schema)
          paired, union_find = pair_hunks(ours_hunks, theirs_hunks,
                                          item_schema)
          plan = []
          ours_hunks.each_with_index do |hunk, index|
            plan << hunk if paired[index]
          end
          groups = group_unpaired_hunks(ours_hunks, theirs_hunks, paired,
                                        union_find)
          groups.each do |group|
            plan.concat(resolve_group(group, base, item_schema, path,
                                      schema, conflicts, identity_key))
          end
          values = assemble_plan(plan, base, item_schema, path, schema,
                                 conflicts, identity_key)
          Outcome.new(value: values, present: true, schema_node: schema)
        end

        def side_hunks(base, side, schema)
          return [] if sequence_equal?(base, side, schema)
          return [Hunk.new(0, 0, side.dup)] if base.empty?
          return [Hunk.new(0, base.length, [])] if side.empty?

          if base.length * side.length > ARRAY_MERGE_CELL_BUDGET
            return [Hunk.new(0, base.length, side.dup)]
          end

          base_keys = base.map { |node| sequence_key(node, schema) }
          side_keys = side.map { |node| sequence_key(node, schema) }
          hunks_from_pairs(base, side, lcs_pairs(base_keys, side_keys))
        end

        def sequence_equal?(left, right, schema)
          return false unless left.length == right.length

          left.each_with_index.all? do |node, index|
            same_value?(node, right[index], schema)
          end
        end

        def hunks_from_pairs(base, side, pairs)
          hunks = []
          next_base = 0
          next_side = 0
          pairs.each do |(base_index, side_index)|
            if next_base < base_index || next_side < side_index
              hunks << Hunk.new(next_base, base_index,
                                side[next_side...side_index])
            end
            next_base = base_index + 1
            next_side = side_index + 1
          end
          if next_base < base.length || next_side < side.length
            hunks << Hunk.new(next_base, base.length, side[next_side..] || [])
          end
          hunks
        end

        def lcs_pairs(base_keys, side_keys)
          base_len = base_keys.length
          side_len = side_keys.length
          width = side_len + 1
          table = Array.new((base_len + 1) * width, 0)
          (base_len - 1).downto(0) do |base_index|
            (side_len - 1).downto(0) do |side_index|
              cell = (base_index * width) + side_index
              table[cell] = if base_keys[base_index] == side_keys[side_index]
                              table[((base_index + 1) * width) + side_index + 1] + 1
                            else
                              [
                                table[((base_index + 1) * width) + side_index],
                                table[(base_index * width) + side_index + 1],
                              ].max
                            end
            end
          end
          pairs = []
          base_index = 0
          side_index = 0
          while base_index < base_len && side_index < side_len
            if base_keys[base_index] == side_keys[side_index]
              pairs << [base_index, side_index]
              base_index += 1
              side_index += 1
            elsif table[((base_index + 1) * width) + side_index] >=
                table[(base_index * width) + side_index + 1]
              base_index += 1
            else
              side_index += 1
            end
          end
          pairs
        end

        def pair_hunks(ours_hunks, theirs_hunks, schema)
          ours_count = ours_hunks.length
          total = ours_count + theirs_hunks.length
          paired = Array.new(total, false)
          union_find = UnionFind.new(total)
          ours_hunks.each_with_index do |ours_hunk, ours_index|
            theirs_hunks.each_with_index do |theirs_hunk, theirs_index|
              if hunks_equal?(ours_hunk, theirs_hunk, schema)
                paired[ours_index] = true
                paired[ours_count + theirs_index] = true
                break
              end
              next unless hunks_overlap?(ours_hunk, theirs_hunk)

              union_find.union(ours_index, ours_count + theirs_index)
            end
          end
          [paired, union_find]
        end

        def hunks_equal?(left, right, schema)
          return false unless left.start == right.start &&
            left.stop == right.stop

          sequence_equal?(left.items, right.items, schema)
        end

        def hunks_overlap?(left, right)
          case [left.start == left.stop, right.start == right.stop]
          when [false, false]
            left.start < right.stop && right.start < left.stop
          when [true, false]
            right.start < left.start && left.start < right.stop
          when [false, true]
            left.start < right.start && right.start < left.stop
          else
            left.start == right.start
          end
        end

        def group_unpaired_hunks(ours_hunks, theirs_hunks, paired, union_find)
          ours_count = ours_hunks.length
          groups = {}
          (ours_count + theirs_hunks.length).times do |index|
            next if paired[index]

            root = union_find.find(index)
            group = (groups[root] ||= { ours: [], theirs: [] })
            if index < ours_count
              group[:ours] << ours_hunks[index]
            else
              group[:theirs] << theirs_hunks[index - ours_count]
            end
          end
          ranked = groups.keys.sort.map do |root|
            group = groups[root]
            hunks = group[:ours] + group[:theirs]
            start = hunks.map(&:start).min
            stop = hunks.map(&:stop).max
            [start, stop, root, group]
          end
          ranked.sort_by { |row| [row[0], row[1], row[2]] }.map(&:last)
        end

        def resolve_group(group, base, item_schema, path, schema, conflicts,
                          identity_key)
          return group[:theirs] if group[:ours].empty?
          return group[:ours] if group[:theirs].empty?

          hunks = group[:ours] + group[:theirs]
          span_start = hunks.map(&:start).min
          span_stop = hunks.map(&:stop).max
          ours_result = splice_component(base, span_start, span_stop,
                                         group[:ours])
          theirs_result = splice_component(base, span_start, span_stop,
                                           group[:theirs])
          base_slice = base[span_start...span_stop]
          if sequence_equal?(ours_result, theirs_result, item_schema)
            [Hunk.new(span_start, span_stop, ours_result)]
          elsif !base_slice.empty? &&
              ours_result.length == base_slice.length &&
              theirs_result.length == base_slice.length
            [Elementwise.new(span_start, base_slice, ours_result,
                             theirs_result)]
          else
            add_conflict(
              conflicts, path: path,
                         base: base_slice.map(&:value),
                         ours: ours_result.map(&:value),
                         theirs: theirs_result.map(&:value),
                         reason: :sequence_overlap, schema_node: schema,
                         change_kind: :sequence_overlap,
                         identity_key: identity_key,
                         message: "array edits overlap and cannot be merged"
            )
            [Hunk.new(span_start, span_stop, ours_result)]
          end
        end

        def splice_component(base, span_start, span_stop, hunks)
          items = []
          cursor = span_start
          hunks.sort_by { |hunk| [hunk.start, hunk.stop] }.each do |hunk|
            items.concat(base[cursor...hunk.start])
            items.concat(hunk.items)
            cursor = hunk.stop
          end
          items.concat(base[cursor...span_stop])
          items
        end

        def assemble_plan(plan, base, item_schema, path, _schema, conflicts,
                          identity_key)
          output = []
          cursor = 0
          indexed = plan.each_with_index.to_a
          sorted = indexed.sort_by do |entry, index|
            key = if entry.is_a?(Hunk)
                    [entry.start, entry.stop]
                  else
                    [entry.start, entry.start + entry.base.length]
                  end
            [key, index]
          end.map(&:first)
          sorted.each do |entry|
            output.concat(base[cursor...entry.start].map(&:value))
            if entry.is_a?(Hunk)
              output.concat(entry.items.map(&:value))
              cursor = entry.stop
            else
              entry.base.each_with_index do |base_node, index|
                outcome = merge_nodes(
                  base_node, entry.ours[index], entry.theirs[index],
                  path: pointer_child(path, (entry.start + index).to_s),
                  schema_node: item_schema, conflicts: conflicts,
                  identity_key: identity_key
                )
                output << outcome.value unless absent?(outcome.value)
              end
              cursor = entry.start + entry.base.length
            end
          end
          output.concat((base[cursor..] || []).map(&:value))
          output
        end

        def sequence_key(node, schema)
          value = node.value
          if value.is_a?(Hash)
            return [:map, node.properties.keys.sort.map do |key|
              child = node.properties[key]
              [:pair, key,
               sequence_key(child,
                            child_schema_for(schema, key, child))]
            end]
          end
          if value.is_a?(Array)
            return [:array, node.children.map do |child|
              sequence_key(child, item_schema_for(schema, node))
            end]
          end

          scalar_sequence_key(value, schema || node.schema_node)
        end

        def scalar_sequence_key(value, schema)
          space = schema&.value_space || schema&.datatype&.value_space
          if space && space.kind != :any
            canonical = ValueComparator.canonicalize(value, space)
            return canonical.ok ? [:canonical, canonical.kind, canonical.value] : [:invalid, value.class.name, value.to_s]
          end
          [:raw, value.class.name, value]
        end

        # --- final schema validation -------------------------------------------

        def validate_merged(merged_value, base_doc, ours_doc, theirs_doc,
                            conflicts)
          document = TypedDocument.build(merged_value, @ir, format: @format)
          document.violations.each do |violation|
            keyword = violation.keyword
            reason = violation_reason(keyword)
            change_kind = violation_change_kind(keyword)
            next if conflict_exists?(conflicts, violation.path, reason,
                                     change_kind)
            next if keyword.to_sym == :required &&
              required_conflict_exists?(conflicts, violation)

            schema_node = schema_node_for_path(violation.schema_path)
            base_value = value_at_doc(base_doc, violation.path)
            ours_value = value_at_doc(ours_doc, violation.path)
            theirs_value = value_at_doc(theirs_doc, violation.path)
            add_conflict(
              conflicts, path: violation.path, base: base_value,
                         ours: ours_value, theirs: theirs_value, reason: reason,
                         schema_node: schema_node, schema_path: violation.schema_path,
                         change_kind: change_kind,
                         message: "schema violation: #{violation.message}"
            )
          end
        end

        def conflict_exists?(conflicts, path, reason, change_kind)
          conflicts.any? do |conflict|
            conflict[:path] == path &&
              (conflict[:reason] == reason ||
                conflict[:schema_change_kind] == change_kind)
          end
        end

        def required_conflict_exists?(conflicts, violation)
          match = violation.message.match(/'([^']+)'/)
          return false unless match

          child_path = pointer_child(violation.path, match[1])
          conflicts.any? do |conflict|
            conflict[:path] == child_path &&
              conflict[:schema_change_kind] == :missing_required
          end
        end

        def schema_node_for_path(schema_path)
          return @ir.root if schema_path.nil? || schema_path.empty?

          @ir.node_at(schema_path)
        rescue Canon::Error
          nil
        end

        def value_at_doc(doc, path)
          node = doc.node_at(path)
          node&.value
        rescue Canon::Error, TypeError
          nil
        end

        def violation_reason(keyword)
          case keyword.to_sym
          when :required then :required
          when :fixed, :const then :fixed_violation
          when :type then :type_mismatch
          else :facet_violation
          end
        end

        def violation_change_kind(keyword)
          case keyword.to_sym
          when :required then :missing_required
          when :fixed, :const then :fixed_violation
          when :type then :type_mismatch
          else :facet_violation
          end
        end

        def add_conflict(conflicts, **options)
          conflicts << conflict_entry(**options)
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName, Naming/PredicateMethod
