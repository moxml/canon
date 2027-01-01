# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists

module Canon
  module Schema
    module AwareDiff
      # Schema-aware diff over typed XML instances (XSD, DTD, RELAX NG).
      #
      # Driven by schema content models: xs:sequence ordered, xs:all /
      # RELAX NG interleave unordered, xs:choice alternatives,
      # substitution groups and xsi:type; schema identities (xs:key,
      # xs:unique, xs:field selectors, ID/xml:id) or the manual match_by
      # attribute align repeated elements by key. Sequence order changes
      # are reported as order (DOM) or moved (semantic) diffs.
      class XMLDiff
        include Canon::Schema::AwareDiff::Helpers

        JOIN_SEPARATOR = "\u0000"
        ATTRIBUTE_IDENTITY_KINDS = %i[id xml_id].freeze
        ELEMENT_IDENTITY_KINDS = %i[id xml_id key_hint unique_hint].freeze
        SCHEMA_IDENTITY_KINDS = %i[key unique keyref key_hint unique_hint].freeze
        PREFERRED_IDENTITY_KINDS = %i[id xml_id key key_hint].freeze

        def initialize(options)
          @options = options
          @tolerance = options[:tolerance]
          @unicode_normalization = options[:unicode_normalization]
          @semantic_types = options[:semantic_types]
          @algorithm = options[:algorithm]
          @match_by_spec = options[:match_by_spec]
          @format = options[:format]
        end

        def compare_documents(expected, received, differences)
          compare_elements(expected.root, received.root,
                           path: expected.root.path,
                           differences: differences,
                           identity_key: nil,
                           required: true)
        end

        private

        def compare_elements(left, right, path:, differences:, identity_key:,
                             required:, alternative: false)
          schema_l = left.schema_node
          schema_r = right.schema_node
          schema = schema_l || schema_r

          if left.name != right.name && !alternative
            differences << make_diff(
              path: path,
              dimension: :element_name,
              reason: "element name differs ('#{left.name}' vs '#{right.name}')",
              before: left.name,
              after: right.name,
              schema_node: schema,
              schema_required: required,
              identity_key: identity_key,
              change_kind: :element_name,
              node1: left,
              node2: right,
            )
            return
          end

          if left.namespace_uri != right.namespace_uri
            differences << make_diff(
              path: path,
              dimension: :namespace,
              reason: "element namespace differs " \
                      "(#{left.namespace_uri.inspect} vs " \
                      "#{right.namespace_uri.inspect})",
              before: left.namespace_uri,
              after: right.namespace_uri,
              schema_node: schema,
              schema_required: required,
              identity_key: identity_key,
              change_kind: :namespace,
              node1: left,
              node2: right,
            )
          end

          identity_key = element_identity_label(left, right, schema,
                                                identity_key)
          if left.xsi_type != right.xsi_type
            differences << make_diff(
              path: path,
              dimension: :schema_type_change,
              reason: "xsi:type differs (#{left.xsi_type.inspect} vs " \
                      "#{right.xsi_type.inspect})",
              before: left.xsi_type,
              after: right.xsi_type,
              schema_node: schema,
              schema_required: required,
              identity_key: identity_key,
              change_kind: :type_change,
              node1: left,
              node2: right,
            )
          end

          compare_attributes(left, right, path, differences, identity_key)

          if left.nilled? || right.nilled?
            compare_nilled(left, right, path, differences, identity_key,
                           schema, required)
            return
          end

          compare_content(left, right, path, differences, identity_key,
                          required)
        end

        def compare_nilled(left, right, path, differences, identity_key,
                           schema, required)
          return if left.nilled? && right.nilled?

          differences << make_diff(
            path: path,
            dimension: :nil_mismatch,
            reason: "xsi:nil differs (#{left.nilled?} vs #{right.nilled?})",
            before: left.raw_value,
            after: right.raw_value,
            schema_node: schema,
            schema_required: required,
            identity_key: identity_key,
            change_kind: :nil_mismatch,
            node1: left,
            node2: right,
          )
        end

        # --- attributes --------------------------------------------------------

        def compare_attributes(left, right, path, differences, identity_key)
          names = left.attributes.keys | right.attributes.keys
          names.each do |name|
            left_attr = left.attributes[name]
            right_attr = right.attributes[name]
            attr_schema = left_attr&.schema_node ||
              right_attr&.schema_node ||
              left.schema_node&.properties&.[](name)
            attr_required = attr_schema ? attr_schema.cardinality.required? : false
            attr_path = "#{path}/@#{name}"
            attr_key = attribute_identity_label(left_attr, right_attr, name,
                                                attr_schema, identity_key)
            if left_attr.nil? || right_attr.nil?
              emit_attribute_orphan(left_attr, right_attr, name, attr_path,
                                    differences, attr_schema, attr_required,
                                    attr_key)
            else
              compare_attribute_values(left_attr, right_attr, name, attr_path,
                                       differences, attr_schema, attr_required,
                                       attr_key, left.namespaces)
            end
          end
        end

        def emit_attribute_orphan(left_attr, right_attr, name, path,
                                  differences, schema, required, identity_key)
          missing_side = left_attr.nil? ? "expected" : "received"
          change = left_attr.nil? ? :missing_attribute : :unexpected_attribute
          differences << make_diff(
            path: path,
            dimension: :attribute_presence,
            reason: "attribute '@#{name}' is missing in #{missing_side}",
            before: left_attr&.raw_value,
            after: right_attr&.raw_value,
            schema_node: schema,
            schema_required: required,
            identity_key: identity_key,
            change_kind: change,
            node1: left_attr,
            node2: right_attr,
          )
        end

        def compare_attribute_values(left_attr, right_attr, name, path,
                                     differences, schema, required,
                                     identity_key, namespaces)
          schema ||= left_attr.schema_node || right_attr.schema_node
          result = compare_scalar(left_attr.raw_value, right_attr.raw_value,
                                  schema_node: schema, lexical: true,
                                  namespaces: namespaces)
          return if result.equivalent?

          differences << make_diff(
            path: path,
            dimension: scalar_dimension(result),
            reason: "attribute '@#{name}': " \
                    "#{scalar_reason(result, left_attr.raw_value, right_attr.raw_value)}",
            before: left_attr.raw_value,
            after: right_attr.raw_value,
            schema_node: schema,
            schema_required: required,
            identity_key: identity_key,
            change_kind: scalar_change_kind(result),
            node1: left_attr,
            node2: right_attr,
          )
        end

        def attribute_identity_label(left_attr, right_attr, name, schema,
                                     inherited)
          return inherited unless schema

          identity = schema.identities.find do |item|
            ATTRIBUTE_IDENTITY_KINDS.include?(item.kind)
          end
          return inherited unless identity

          value = left_attr&.raw_value || right_attr&.raw_value
          return inherited if value.nil? || value.empty?

          "@#{name}=#{value}"
        end

        def element_identity_label(left, right, schema, inherited)
          return inherited unless inherited.nil?
          return nil unless schema

          identity = schema.identities.find do |item|
            ELEMENT_IDENTITY_KINDS.include?(item.kind) &&
              !item.fields.empty?
          end
          return nil unless identity

          field = identity.fields.first
          value = xml_identity_field_value(left, field) ||
            xml_identity_field_value(right, field)
          return nil if value.nil? || value.empty?

          "#{field}=#{value}"
        end

        # --- content -----------------------------------------------------------

        def compare_content(left, right, path, differences, identity_key,
                            required)
          if left.children.empty? && right.children.empty?
            compare_scalar_element(left, right, path, differences, identity_key,
                                   required)
            return
          end

          if left.children.empty? || right.children.empty?
            # Mixed simple/element content: emit the missing or unexpected
            # children through compare_children (which handles empty groups).
          end

          compare_children(left, right, path, differences, identity_key,
                           required)
          return unless left.mixed? || right.mixed?

          compare_text(left, right, path, differences, identity_key,
                       left.schema_node || right.schema_node, required)
        end

        def compare_scalar_element(left, right, path, differences, identity_key,
                                   required)
          schema = left.schema_node || right.schema_node
          left_level = left.raw_value.nil? ? left.text.to_s : left.raw_value
          right_level = right.raw_value.nil? ? right.text.to_s : right.raw_value
          result = compare_scalar(left_level, right_level, schema_node: schema,
                                                           lexical: true,
                                                           namespaces: left.namespaces)
          return if result.equivalent?

          differences << make_diff(
            path: path,
            dimension: scalar_dimension(result),
            reason: scalar_reason(result, left_level, right_level),
            before: left.raw_value.nil? ? left.text : left.raw_value,
            after: right.raw_value.nil? ? right.text : right.raw_value,
            schema_node: schema,
            schema_required: required,
            identity_key: identity_key,
            change_kind: scalar_change_kind(result),
            node1: left,
            node2: right,
          )
        end

        def compare_text(left, right, path, differences, identity_key, schema,
                         required)
          return if left.text.to_s == right.text.to_s

          result = compare_scalar(left.text.to_s, right.text.to_s,
                                  schema_node: Canon::Schema::Node.new(kind: :string,
                                                                       path: schema&.path),
                                  lexical: true,
                                  namespaces: left.namespaces)
          return if result.equivalent?

          differences << make_diff(
            path: "#{path}/text()",
            dimension: :text_content,
            reason: "mixed text content differs (#{left.text.inspect} vs " \
                    "#{right.text.inspect})",
            before: left.text,
            after: right.text,
            schema_node: schema,
            schema_required: required,
            identity_key: identity_key,
            change_kind: :text_content,
            node1: left,
            node2: right,
          )
        end

        # --- children ----------------------------------------------------------

        def compare_children(left, right, path, differences, identity_key,
                             _required)
          schema_l = left.schema_node
          schema_r = right.schema_node
          entries = flatten_entries(schema_l) + flatten_entries(schema_r)
          entries_by_name = entries.group_by { |entry| entry[:name] }

          left_groups = group_children(left.children, entries_by_name)
          right_groups = group_children(right.children, entries_by_name)
          names = left_groups.keys | right_groups.keys
          choice_pairs = pair_choice_alternatives(names, entries_by_name,
                                                  left_groups, right_groups)
          processed = choice_pairs.flat_map { |pair| [pair[0], pair[1]] }
          emit_choice_pairs(choice_pairs, left_groups, right_groups, path,
                            differences, schema_l, identity_key)

          edges = []
          left_positions = child_positions(left.children)
          right_positions = child_positions(right.children)
          names.each do |name|
            next if processed.include?(name)

            left_group = left_groups[name] || []
            right_group = right_groups[name] || []
            entry = (entries_by_name[name] || []).first
            child_schema = left_group.first&.schema_node ||
              right_group.first&.schema_node || entry&.fetch(:node, nil)
            group_required = entry ? entry[:cardinality].required? : false
            identity = xml_group_identity(schema_l, schema_r, name,
                                          left_group, right_group,
                                          child_schema)
            if identity && keyed_group?(identity, left_group, right_group)
              compare_keyed_group(left_group, right_group, name, path,
                                  differences, identity_key, identity,
                                  child_schema, group_required, entries_by_name,
                                  edges, left_positions, right_positions)
            else
              compare_positional_group(left_group, right_group, name, path,
                                       differences, identity_key, entry,
                                       child_schema, group_required,
                                       entries_by_name, edges,
                                       left_positions, right_positions)
            end
          end

          check_sequence_order(edges, left, right, path, differences,
                               identity_key, schema_l)
        end

        def group_children(children, entries_by_name)
          children.group_by { |child| slot_name(child, entries_by_name) }
        end

        def slot_name(child, entries_by_name)
          head = child.substitution_head
          return head if head && entries_by_name.key?(head)

          child.name
        end

        def child_positions(children)
          positions = children.each_with_index.to_h { |child, index| [child, index] }
          positions.compare_by_identity
        end

        def pair_choice_alternatives(names, entries_by_name, left_groups,
                                     right_groups)
          left_only = names.select do |name|
            left_groups[name] && right_groups[name].nil?
          end
          right_only = names.select do |name|
            right_groups[name] && left_groups[name].nil?
          end
          pairs = []
          left_only.each do |left_name|
            left_entry = (entries_by_name[left_name] || []).find { |e| e[:choice_id] }
            next unless left_entry

            right_name = right_only.find do |candidate|
              (entries_by_name[candidate] || []).any? do |entry|
                entry[:choice_id] == left_entry[:choice_id]
              end
            end
            next unless right_name

            pairs << [left_name, right_name, left_entry]
            right_only.delete(right_name)
          end
          pairs
        end

        def emit_choice_pairs(pairs, left_groups, right_groups, path,
                              differences, schema, identity_key)
          pairs.each do |left_name, right_name, entry|
            left_node = left_groups[left_name].first
            right_node = right_groups[right_name].first
            differences << make_diff(
              path: path,
              dimension: :choice_mismatch,
              reason: "choice alternative differs ('#{left_name}' vs " \
                      "'#{right_name}')",
              before: left_name,
              after: right_name,
              schema_node: entry[:node] || schema,
              schema_path: "#{schema&.path}/choice",
              schema_type: [declared_type(left_node.schema_node),
                            declared_type(right_node.schema_node)]
                .compact.join("|"),
              identity_key: identity_key,
              change_kind: :choice_mismatch,
              node1: left_node,
              node2: right_node,
            )
          end
        end

        def compare_positional_group(left_group, right_group, name, path,
                                     differences, identity_key, entry,
                                     child_schema, required,
                                     entries_by_name, edges,
                                     left_positions, right_positions)
          max = [left_group.length, right_group.length].max
          (0...max).each do |index|
            left_node = left_group[index]
            right_node = right_group[index]
            child_path = xml_child_path(path, name, index + 1)
            item_key = identity_key
            if left_node && right_node
              edge_key = compare_matched_nodes(
                left_node, right_node, child_path, differences,
                identity_key: item_key, required: required,
                name: name, entries_by_name: entries_by_name
              )
              edges << [
                left_positions[left_node],
                right_positions[right_node],
                left_node, right_node, item_key, edge_key
              ]
            elsif left_node
              emit_element_orphan(left_node, nil, name, child_path,
                                  differences, entry, child_schema, required,
                                  item_key, :missing, left_group.length,
                                  right_group.length)
            else
              emit_element_orphan(nil, right_node, name, child_path,
                                  differences, entry, child_schema, required,
                                  item_key, :unexpected, left_group.length,
                                  right_group.length)
            end
          end
        end

        def compare_matched_nodes(left_node, right_node, child_path,
                                  differences, identity_key:, required:, name:,
                                  entries_by_name:)
          edge_key = identity_key
          if left_node.name == right_node.name
            compare_elements(left_node, right_node, path: child_path,
                                                    differences: differences,
                                                    identity_key: identity_key,
                                                    required: required)
          else
            alternative = left_node.substitution_head == name ||
              right_node.substitution_head == name ||
              entries_by_name.key?(left_node.substitution_head.to_s) ||
              entries_by_name.key?(right_node.substitution_head.to_s)
            if alternative
              emit_substitution_diff(left_node, right_node, child_path,
                                     differences, identity_key)
            end
            compare_elements(left_node, right_node, path: child_path,
                                                    differences: differences,
                                                    identity_key: identity_key,
                                                    required: required,
                                                    alternative: alternative)
          end
          edge_key
        end

        def emit_substitution_diff(left_node, right_node, path, differences,
                                   identity_key)
          differences << make_diff(
            path: path,
            dimension: :schema_alternative,
            reason: "substitution group alternatives differ ('#{left_node.name}' " \
                    "vs '#{right_node.name}')",
            before: left_node.name,
            after: right_node.name,
            schema_node: left_node.schema_node || right_node.schema_node,
            identity_key: identity_key,
            change_kind: :substitution,
            node1: left_node,
            node2: right_node,
          )
        end

        def emit_element_orphan(left_node, right_node, name, path, differences,
                                entry, child_schema, _required, identity_key,
                                direction, left_count, right_count)
          if direction == :missing
            required_node = entry ? entry[:cardinality].required? : false
            change = required_node ? :missing_required : :missing_element
            dimension = required_node ? :required_element : :missing_node
            reason = "element '#{name}' is missing in received"
          else
            required_node = false
            change = :unexpected_element
            dimension = :unexpected_node
            reason = "element '#{name}' is unexpected"
          end
          schema_node = entry&.fetch(:node, nil) ||
            left_node&.schema_node || right_node&.schema_node || child_schema
          differences << make_diff(
            path: path,
            dimension: dimension,
            reason: "#{reason} (#{left_count} vs #{right_count} occurrences)",
            before: left_node ? (left_node.raw_value || left_node.text) : nil,
            after: right_node ? (right_node.raw_value || right_node.text) : nil,
            schema_node: schema_node,
            schema_required: required_node,
            identity_key: identity_key,
            change_kind: change,
            node1: left_node,
            node2: right_node,
          )
        end

        def xml_child_path(parent_path, name, index, display: nil)
          suffix = display ? "[#{display}]" : "[#{index}]"
          "#{parent_path}/#{name}#{suffix}"
        end

        # --- schema identities -------------------------------------------------

        def xml_group_identity(schema_l, schema_r, name, left_group, right_group,
                               child_schema)
          if @match_by_spec&.attribute?
            identity = {
              kind: :match_by,
              fields: ["@#{@match_by_spec.name}"],
              display_field: @match_by_spec.display,
              unordered: @match_by_spec.unordered,
              source: :match_by,
            }
            return identity if any_identity_value?(identity, left_group, right_group)
          end

          parent_identity = [schema_l, schema_r].compact.flat_map do |schema|
            schema.identities.select do |identity|
              SCHEMA_IDENTITY_KINDS.include?(identity.kind) &&
                !identity.fields.empty? &&
                selector_name(identity.selector) == name
            end
          end.compact.first
          if parent_identity
            identity = {
              kind: parent_identity.kind,
              fields: parent_identity.fields,
              display_field: parent_identity.fields.join(","),
              name: parent_identity.name,
              unordered: false,
              source: :schema,
            }
            return identity if any_identity_value?(identity, left_group, right_group)
          end

          child_identity = child_identities(child_schema)
          return nil unless child_identity

          identity = {
            kind: child_identity.kind,
            fields: child_identity.fields,
            display_field: child_identity.fields.join(","),
            name: child_identity.name,
            unordered: false,
            source: :schema,
          }
          any_identity_value?(identity, left_group, right_group) ? identity : nil
        end

        def child_identities(schema)
          return nil unless schema

          preferred = %i[id xml_id key key_hint unique unique_hint]
          candidates = schema.identities.select do |identity|
            preferred.include?(identity.kind) && !identity.fields.empty? &&
              identity.selector.nil?
          end
          candidates.min_by do |identity|
            PREFERRED_IDENTITY_KINDS.include?(identity.kind) ? 0 : 1
          end
        end

        def any_identity_value?(identity, left_group, right_group)
          (left_group + right_group).any? do |node|
            identity_values(node, identity[:fields]).none?(&:nil?)
          end
        end

        def keyed_group?(identity, left_group, right_group)
          any_identity_value?(identity, left_group, right_group)
        end

        def identity_values(node, fields)
          fields.map { |field| xml_identity_field_value(node, field) }
        end

        def xml_identity_field_value(node, field)
          text = field.to_s.strip
          return nil if text.empty?
          return attribute_identity_value(node, text) if text.start_with?("@")

          segments = text.split("/")
          current = node
          segments.each do |segment|
            if segment.start_with?("@")
              name = local_part(segment.delete_prefix("@"))
              attr = current.attributes[name]
              return attr&.raw_value
            end
            child = current.children.find do |item|
              item.name == local_part(segment)
            end
            return nil unless child

            current = child
          end
          value = current.raw_value.nil? ? current.text.to_s : current.raw_value.to_s
          value = value.strip
          value.empty? ? nil : value
        end

        def attribute_identity_value(node, text)
          name = local_part(text.delete_prefix("@"))
          attr = node.attributes[name]
          return nil unless attr

          value = attr.raw_value.to_s
          value.empty? ? nil : value
        end

        def selector_name(selector)
          return nil if selector.nil? || selector.strip.empty?

          text = selector.to_s.strip
          text = text.delete_prefix(".//").delete_prefix("//")
          last = text.split("/").last.to_s
          return "*" if last == "*"

          local_part(last)
        end

        def identity_entry(node, identity)
          values = identity_values(node, identity[:fields])
          return nil if values.any?(&:nil?)

          key = values.join(JOIN_SEPARATOR)
          display = values.join(",")
          label = "#{identity[:display_field]}=#{display}"
          [key, display, label]
        end

        def compare_keyed_group(left_group, right_group, name, path,
                                differences, identity_key, identity,
                                child_schema, required, entries_by_name, edges,
                                left_positions, right_positions)
          left_entries = keyed_entries(left_group, identity)
          right_entries = keyed_entries(right_group, identity)
          emit_xml_duplicate_identity(left_group, identity, path, differences,
                                      name, child_schema, identity_key)
          emit_xml_duplicate_identity(right_group, identity, path, differences,
                                      name, child_schema, identity_key)
          left_by_key = key_entries(left_entries)
          right_by_key = key_entries(right_entries)
          entry = (entries_by_name[name] || []).first
          common = left_by_key.keys & right_by_key.keys

          (left_by_key.keys - right_by_key.keys).each do |key|
            left_node, _display, label = left_by_key[key]
            child_path = xml_child_path(path, name, 0, display: label)
            emit_element_orphan(left_node, nil, name, child_path, differences,
                                entry, child_schema, required, label, :missing,
                                left_group.length, right_group.length)
          end
          (right_by_key.keys - left_by_key.keys).each do |key|
            right_node, _display, label = right_by_key[key]
            child_path = xml_child_path(path, name, 0, display: label)
            emit_element_orphan(nil, right_node, name, child_path, differences,
                                entry, child_schema, required, label,
                                :unexpected, left_group.length,
                                right_group.length)
          end

          common.each do |key|
            left_node, _, label = left_by_key[key]
            right_node, _right_display, _right_label = right_by_key[key]
            child_path = xml_child_path(path, name, 0, display: label)
            compare_matched_nodes(
              left_node, right_node, child_path, differences,
              identity_key: label, required: required, name: name,
              entries_by_name: entries_by_name
            )
            edges << [
              left_positions[left_node],
              right_positions[right_node],
              left_node, right_node, label, label
            ]
          end

          left_unkeyed = left_group.reject { |node| identity_entry(node, identity) }
          right_unkeyed = right_group.reject { |node| identity_entry(node, identity) }
          return if left_unkeyed.empty? && right_unkeyed.empty?

          compare_positional_group(left_unkeyed, right_unkeyed, name, path,
                                   differences, identity_key, entry,
                                   child_schema, required, entries_by_name,
                                   edges, left_positions, right_positions)
        end

        def keyed_entries(group, identity)
          group.each_with_index.filter_map do |node, index|
            entry = identity_entry(node, identity)
            next unless entry

            [index, entry[0], entry[1], entry[2], node]
          end
        end

        def key_entries(entries)
          entries.each_with_object({}) do |entry, out|
            key = entry[1]
            out[key] ||= [entry[4], entry[2], entry[3]]
          end
        end

        def emit_xml_duplicate_identity(group, identity, path, differences,
                                        name, child_schema, identity_key)
          seen = {}
          group.each do |node|
            entry = identity_entry(node, identity)
            next unless entry

            if seen[entry[0]]
              differences << make_diff(
                path: xml_child_path(path, name, 0, display: entry[2]),
                dimension: :schema_identity,
                reason: "duplicate identity key #{entry[2]}",
                before: node.raw_value || node.text,
                after: node.raw_value || node.text,
                schema_node: child_schema || node.schema_node,
                identity_key: entry[2],
                change_kind: :duplicate_identity,
                node1: node,
                node2: node,
              )
            else
              seen[entry[0]] = true
            end
          end
          _ = [identity, identity_key]
        end

        # --- ordering ----------------------------------------------------------

        def check_sequence_order(edges, left, right, path, differences,
                                 identity_key, schema)
          return if edges.length < 2
          return if unordered_content_model?(schema)

          ordered_by_left = edges.sort_by { |edge| edge[0] }
          right_positions = ordered_by_left.map { |edge| edge[1] }
          return if right_positions == right_positions.sort

          if @algorithm == :semantic
            inverted = {}
            ordered_by_left.each_with_index do |first, i|
              ordered_by_left[(i + 1)..].each do |second|
                next unless first[1] > second[1]

                inverted[[first[0], first[1]]] = first
                inverted[[second[0], second[1]]] = second
              end
            end
            inverted.each_value do |edge|
              left_node = edge[2]
              right_node = edge[3]
              label = edge[5] || identity_key
              differences << make_diff(
                path: xml_child_path(path, right_node.name, edge[1] + 1),
                dimension: :moved,
                reason: "element '#{left_node.name}' moved from position " \
                        "#{edge[0] + 1} to #{edge[1] + 1}",
                before: left_node.raw_value || left_node.text,
                after: right_node.raw_value || right_node.text,
                schema_node: left.schema_node || right.schema_node,
                identity_key: label,
                change_kind: :moved,
                node1: left_node,
                node2: right_node,
              )
            end
          else
            differences << make_diff(
              path: path,
              dimension: :element_order,
              reason: "element order differs (sequence content model)",
              before: ordered_by_left.map { |edge| edge[2].name },
              after: edges.sort_by { |edge| edge[1] }.map { |edge| edge[3].name },
              schema_node: left.schema_node || right.schema_node,
              identity_key: identity_key,
              change_kind: :order,
              node1: left,
              node2: right,
            )
          end
        end

        def unordered_content_model?(schema)
          return schema.unordered? if schema&.ordering == :unordered
          return false unless schema&.content_model

          model = schema.content_model
          model.kind == :all
        end

        # --- flattening --------------------------------------------------------

        def flatten_entries(schema)
          return [] unless schema&.content_model

          entries = []
          counter = [0]
          flatten_model(schema.content_model, entries, counter, nil, false,
                        schema.content_model.cardinality)
          entries
        end

        def flatten_model(model, entries, counter, choice_id, unordered,
                          inherited_cardinality)
          return unless model

          unordered ||= model.kind == :all
          if model.kind == :choice
            cid = choice_id || begin
              counter[0] += 1
              "choice-#{counter[0]}"
            end
            model.children.each do |child|
              flatten_child(child, entries, counter, cid, unordered,
                            model.cardinality)
            end
          else
            model.children.each do |child|
              flatten_child(child, entries, counter, choice_id, unordered,
                            inherited_cardinality)
            end
          end
        end

        def flatten_child(child, entries, counter, choice_id, unordered,
                          inherited_cardinality)
          if child.is_a?(ContentModel)
            flatten_model(child, entries, counter, choice_id, unordered,
                          inherited_cardinality)
            return
          end
          case child.kind
          when :group, :group_ref, :mixed
            model = child.content_model
            return unless model

            flatten_model(model, entries, counter, choice_id,
                          unordered || model.kind == :all, child.cardinality)
          when :element
            entries << {
              name: child.name,
              node: child,
              cardinality: effective_cardinality(child.cardinality,
                                                 inherited_cardinality),
              order: entries.length,
              choice_id: choice_id,
              unordered: unordered,
            }
          end
        end

        def effective_cardinality(element_card, group_card)
          return element_card unless group_card
          return element_card if group_card.min <= 1 &&
            group_card.max == 1

          min = element_card.min
          max = if element_card.max.nil? || group_card.max.nil?
                  nil
                else
                  element_card.max * group_card.max
                end
          Cardinality.new(min: min, max: max)
        end

        def local_part(name)
          name.to_s.split(":").last
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists
