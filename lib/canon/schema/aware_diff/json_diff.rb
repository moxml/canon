# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Naming/MethodParameterName

module Canon
  module Schema
    module AwareDiff
      # Schema-aware diff over typed JSON/YAML/TOML instances.
      #
      # Objects/tables are unordered, arrays ordered; keyed arrays align
      # by schema identity hints (x-key/x-primary-key/x-identity/
      # x-identities/x-unique) or the manual +match_by+ override, and
      # +uniqueItems+ arrays align by canonical value. Choice/union,
      # defaults/fixed/null and typed value spaces are handled from the
      # governing Schema IR node.
      class JSONDiff
        include Helpers
        include Canon::Schema::AwareDiff::Helpers

        JOIN_KEY_SEPARATOR = "\u0000"
        IDENTITY_KINDS = %i[key_hint unique_hint key unique id xml_id].freeze
        ANCHOR_IDENTITY_FIELDS = %w[$anchor @anchor].freeze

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
          if expected.format == :yaml &&
              (yaml_stream?(expected) || yaml_stream?(received))
            compare_yaml_streams(expected, received, differences)
          else
            compare_nodes(expected.root, received.root, path: "",
                                                        differences: differences,
                                                        identity_key: nil)
          end
        end

        def yaml_stream?(document)
          document.is_a?(Canon::Schema::YAMLNative::TypedStream)
        end

        def yaml_documents(document)
          yaml_stream?(document) ? document.documents : [document]
        end

        def compare_yaml_streams(expected, received, differences)
          left_docs = yaml_documents(expected)
          right_docs = yaml_documents(received)
          schema_node = expected.schema.root
          if left_docs.length != right_docs.length
            differences << make_diff(
              path: "/",
              dimension: :document_count,
              reason: "YAML stream document count differs " \
                      "(#{left_docs.length} vs #{right_docs.length})",
              before: left_docs.length,
              after: right_docs.length,
              schema_node: schema_node,
              change_kind: :document_count,
              node1: expected,
              node2: received,
            )
          end
          max = [left_docs.length, right_docs.length].max
          (0...max).each do |index|
            left_doc = left_docs[index]
            right_doc = right_docs[index]
            prefix = yaml_document_prefix(index, left_docs.length,
                                          right_docs.length)
            if left_doc && right_doc
              compare_nodes(left_doc.root, right_doc.root, path: prefix,
                                                           differences: differences,
                                                           identity_key: nil)
            elsif left_doc
              emit_document_orphan(left_doc, nil, prefix, differences,
                                   schema_node, :missing_document)
            else
              emit_document_orphan(nil, right_doc, prefix, differences,
                                   schema_node, :unexpected_document)
            end
          end
        end

        def yaml_document_prefix(index, left_count, right_count)
          return "" if left_count == 1 && right_count == 1

          "/documents/#{index}"
        end

        def emit_document_orphan(left_doc, right_doc, path, differences,
                                 schema_node, kind)
          direction = kind == :missing_document ? "expected" : "received"
          differences << make_diff(
            path: path,
            dimension: :document,
            reason: "YAML #{direction} document is missing",
            before: left_doc&.root&.value,
            after: right_doc&.root&.value,
            schema_node: schema_node,
            schema_required: false,
            change_kind: kind,
            node1: left_doc,
            node2: right_doc,
          )
        end

        private

        def compare_nodes(left, right, path:, differences:, identity_key:)
          schema = left.schema_node || right.schema_node
          compare_yaml_tag(left, right, path, differences, identity_key,
                           schema)
          left_value = left.value
          right_value = right.value

          if left_value.nil? || right_value.nil?
            return compare_nil(left, right, path, differences, identity_key,
                               schema)
          end

          if left_value.is_a?(Hash) && right_value.is_a?(Hash)
            compare_objects(left, right, path, differences, identity_key)
          elsif left_value.is_a?(Array) && right_value.is_a?(Array)
            compare_arrays(left, right, path, differences, identity_key)
          elsif container?(left_value) || container?(right_value)
            emit_type_mismatch(left, right, path, differences, identity_key,
                               schema)
          else
            compare_scalars(left, right, path, differences, identity_key,
                            schema)
          end
        end

        def container?(value)
          value.is_a?(Hash) || value.is_a?(Array)
        end

        def compare_yaml_tag(left, right, path, differences, identity_key,
                             schema)
          left_tag = left.yaml_tag
          right_tag = right.yaml_tag
          return if left_tag.nil? || right_tag.nil?
          return if yaml_tags_equivalent?(left_tag, right_tag)

          differences << make_diff(
            path: path,
            dimension: :yaml_tag,
            reason: "YAML tag differs (#{left_tag} vs #{right_tag})",
            before: left_tag,
            after: right_tag,
            schema_node: schema,
            identity_key: identity_key,
            change_kind: :yaml_tag,
            node1: left,
            node2: right,
          )
        end

        def yaml_tags_equivalent?(left_tag, right_tag)
          return true if left_tag == right_tag

          numeric = %w[!!int !!float]
          numeric.include?(left_tag) && numeric.include?(right_tag)
        end

        def compare_nil(left, right, path, differences, identity_key, schema)
          return if left.value.nil? && right.value.nil?

          differences << make_diff(
            path: path,
            dimension: :nil_mismatch,
            reason: "nil differs from non-nil value " \
                    "(#{display_value(left.value)} vs #{display_value(right.value)})",
            before: left.value,
            after: right.value,
            schema_node: schema,
            identity_key: identity_key,
            change_kind: :nil_mismatch,
            node1: left,
            node2: right,
          )
        end

        def emit_type_mismatch(left, right, path, differences, identity_key,
                               schema)
          differences << make_diff(
            path: path,
            dimension: :node_type,
            reason: "typed node kind differs " \
                    "(#{left.tag || left.value.class} vs " \
                    "#{right.tag || right.value.class})",
            before: left.value,
            after: right.value,
            schema_node: schema,
            identity_key: identity_key,
            change_kind: :type_mismatch,
            node1: left,
            node2: right,
          )
        end

        def compare_scalars(left, right, path, differences, identity_key,
                            schema)
          result = compare_scalar(left.value, right.value,
                                  schema_node: schema, lexical: false)
          return if result.equivalent?

          differences << make_diff(
            path: path,
            dimension: scalar_dimension(result),
            reason: scalar_reason(result, left.value, right.value),
            before: raw_value(left),
            after: raw_value(right),
            schema_node: schema,
            identity_key: identity_key,
            change_kind: scalar_change_kind(result),
            node1: left,
            node2: right,
          )
        end

        def raw_value(node)
          return node.value if node.raw_value.equal?(Canon::Schema::UNDEFINED)

          node.raw_value
        end

        # --- objects ------------------------------------------------------------

        def compare_objects(left, right, path, differences, identity_key)
          schema = left.schema_node || right.schema_node
          keys = (left.properties.keys | right.properties.keys)
          keys.each do |key|
            left_child = left.properties[key]
            right_child = right.properties[key]
            child_path = pointer_child(path, key)
            child_schema = left_child&.schema_node ||
              right_child&.schema_node ||
              schema&.properties&.[](key)
            required = required_property?(schema, key, child_schema)
            if left_child.nil? || right_child.nil?
              emit_missing_property(left_child, right_child, key, child_path,
                                    differences, child_schema, required,
                                    identity_key)
            else
              compare_nodes(left_child, right_child, path: child_path,
                                                     differences: differences,
                                                     identity_key: identity_key)
            end
          end
        end

        def required_property?(schema, key, child_schema)
          return true if schema&.required&.include?(key)
          return true if child_schema&.cardinality&.required?

          false
        end

        def emit_missing_property(left, right, key, path, differences,
                                  schema, required, identity_key)
          present = left || right
          missing_side = left.nil? ? "expected" : "received"
          change = if required
                     :missing_required
                   elsif left.nil?
                     :unexpected_property
                   else
                     :missing_property
                   end
          dimension = required ? :required_property : :property
          differences << make_diff(
            path: path,
            dimension: dimension,
            reason: "property '#{key}' is missing in #{missing_side}",
            before: left&.value,
            after: right&.value,
            schema_node: schema || present&.schema_node,
            schema_required: required,
            identity_key: identity_key,
            change_kind: change,
            node1: left,
            node2: right,
          )
        end

        # --- arrays -------------------------------------------------------------

        def compare_arrays(left, right, path, differences, identity_key)
          schema = left.schema_node || right.schema_node
          item_schema = schema&.items || schema&.prefix_items&.first ||
            left.children.first&.schema_node || right.children.first&.schema_node
          identity = array_identity(schema, left, right)
          if identity
            compare_keyed_array(left, right, path, differences, identity_key,
                                identity, item_schema)
          elsif schema&.facets&.[](:uniqueItems)
            compare_unique_array(left, right, path, differences, identity_key,
                                 schema, item_schema)
          else
            compare_positional_array(left, right, path, differences,
                                     identity_key, item_schema)
          end
        end

        def array_identity(schema, left, right)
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
          [schema, schema&.items, left.children.first&.schema_node,
           right.children.first&.schema_node].compact.each do |node|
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
          {
            fields: identity.fields.map { |field| split_field(field) },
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

        def compare_keyed_array(left, right, path, differences, identity_key,
                                identity, item_schema)
          left_keys = identity_keys(left, identity)
          right_keys = identity_keys(right, identity)
          emit_duplicate_identity_diffs(left, identity, left_keys, path,
                                        differences)
          emit_duplicate_identity_diffs(right, identity, right_keys, path,
                                        differences)

          if left_keys.any? && right_keys.any?
            compare_keyed_items(left, right, path, differences, identity_key,
                                identity, item_schema, left_keys, right_keys)
          else
            compare_positional_array(left, right, path, differences,
                                     identity_key, item_schema)
          end
        end

        def identity_keys(node, identity)
          node.children.each_with_index.map do |child, index|
            key = object_identity(child, identity[:fields])
            [index, key ? key[0] : nil, key ? key[1] : nil, child]
          end
        end

        def object_identity(node, fields)
          value = node.value
          return nil unless value.is_a?(Hash)

          values = fields.map do |segments|
            field = segments.is_a?(Array) ? segments.join("/") : segments.to_s
            if ANCHOR_IDENTITY_FIELDS.include?(field)
              node.yaml_anchor
            else
              field_value(value, segments)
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
          when Numeric
            "num:#{value.to_r}"
          when TrueClass, FalseClass
            "bool:#{value}"
          when String
            "str:#{value}"
          when nil
            "nil"
          else
            "json:#{canonical_key(value)}"
          end
        end

        def identity_display(value)
          case value
          when nil then "nil"
          when String then value
          when Numeric, TrueClass, FalseClass then value.to_s
          else display_value(value)
          end
        end

        def emit_duplicate_identity_diffs(_node, identity, entries, path,
                                          differences)
          seen = {}
          entries.each do |index, key, display, child|
            next if key.nil?

            if seen[key]
              differences << make_diff(
                path: item_path(path, index, identity, display),
                dimension: :schema_identity,
                reason: "duplicate identity key #{identity[:display_field]}=#{display}",
                before: child.value,
                after: child.value,
                schema_node: identity[:schema_node] || child.schema_node,
                identity_key: identity_label(identity, display),
                change_kind: :duplicate_identity,
                node1: child,
                node2: child,
              )
            else
              seen[key] = true
            end
          end
        end

        def compare_keyed_items(left, right, path, differences, identity_key,
                                identity, item_schema, left_keys, right_keys)
          left_by_key = key_index(left_keys)
          right_by_key = key_index(right_keys)
          common_keys = left_by_key.keys & right_by_key.keys
          (left_by_key.keys - right_by_key.keys).each do |key|
            left_entry = left_by_key[key].first
            emit_array_orphan(left_entry, nil, path, differences, identity,
                              item_schema, identity_key, :key_missing,
                              "missing")
          end
          (right_by_key.keys - left_by_key.keys).each do |key|
            right_entry = right_by_key[key].first
            emit_array_orphan(nil, right_entry, path, differences, identity,
                              item_schema, identity_key, :key_added,
                              "unexpected")
          end

          common_keys.each do |key|
            left_entry = left_by_key[key].first
            right_entry = right_by_key[key].first
            left_node = left_entry[3]
            right_node = right_entry[3]
            display = left_entry[2]
            child_path = item_path(path, right_entry[0], identity, display)
            compare_nodes(left_node, right_node, path: child_path,
                                                 differences: differences,
                                                 identity_key: identity_label(identity, display))
          end

          return if identity[:unordered] || schema_unordered?(left.schema_node)

          check_order(left_by_key, right_by_key, left, right, path,
                      differences, identity, identity_key)
        end

        def key_index(entries)
          entries.each_with_object({}) do |entry, out|
            next if entry[1].nil?

            (out[entry[1]] ||= []) << entry
          end
        end

        def emit_array_orphan(left_entry, right_entry, path, differences,
                              identity, item_schema, _identity_key, kind, verb)
          entry = left_entry || right_entry
          node = entry[3]
          display = entry[2]
          label = identity_label(identity, display)
          differences << make_diff(
            path: item_path(path, entry[0], identity, display),
            dimension: :array_item,
            reason: "keyed item #{label} is #{verb}",
            before: left_entry ? node.value : nil,
            after: right_entry ? node.value : nil,
            schema_node: item_schema || node.schema_node,
            schema_required: false,
            identity_key: label,
            change_kind: kind,
            node1: left_entry ? node : nil,
            node2: right_entry ? node : nil,
          )
        end

        def check_order(left_by_key, right_by_key, left, right, path,
                        differences, identity, identity_key)
          common = left_by_key.keys & right_by_key.keys
          left_order = common.sort_by { |key| left_by_key[key].first[0] }
          right_order = common.sort_by { |key| right_by_key[key].first[0] }
          return if left_order == right_order

          moved = common.reject do |key|
            left_by_key[key].first[0] == right_by_key[key].first[0]
          end
          if @algorithm == :semantic
            moved.each do |key|
              left_pos = left_by_key[key].first[0]
              right_pos = right_by_key[key].first[0]
              display = left_by_key[key].first[2]
              differences << make_diff(
                path: item_path(path, right_pos, identity, display),
                dimension: :moved,
                reason: "keyed item #{identity_label(identity, display)} " \
                        "moved from position #{left_pos} to #{right_pos}",
                before: left_by_key[key].first[3].value,
                after: right_by_key[key].first[3].value,
                schema_node: left.schema_node || right.schema_node,
                identity_key: identity_label(identity, display),
                change_kind: :moved,
                node1: left_by_key[key].first[3],
                node2: right_by_key[key].first[3],
              )
            end
          else
            differences << make_diff(
              path: path,
              dimension: :element_order,
              reason: "array order differs for keyed items " \
                      "(#{left_order.length} keyed items reordered)",
              before: left_order.map { |k| left_by_key[k].first[2] },
              after: right_order.map { |k| right_by_key[k].first[2] },
              schema_node: left.schema_node || right.schema_node,
              identity_key: identity_key,
              change_kind: :order,
              node1: left,
              node2: right,
            )
          end
        end

        def schema_unordered?(schema)
          schema && (schema.ordering == :unordered || schema.unordered?)
        end

        def compare_unique_array(left, right, path, differences, identity_key,
                                 schema, item_schema)
          right_entries = right.children.each_with_index.map do |child, index|
            [canonical_key(child.value), index, child]
          end
          used_right = {}
          matched = []
          left.children.each_with_index do |child, index|
            key = canonical_key(child.value)
            match = right_entries.find do |entry|
              !used_right[entry[1]] && entry[0] == key
            end
            if match
              used_right[match[1]] = true
              matched << [index, match[1], child, match[2], key]
              compare_nodes(child, match[2], path: pointer_child(path, index.to_s),
                                             differences: differences,
                                             identity_key: identity_key)
            end
          end
          matched_left = matched.map(&:first)
          matched_right = used_right.keys
          left.children.each_with_index do |child, index|
            next if matched_left.include?(index)

            differences << make_diff(
              path: pointer_child(path, index.to_s),
              dimension: :array_item,
              reason: "array item is missing in received",
              before: child.value,
              after: nil,
              schema_node: item_schema || child.schema_node,
              schema_required: false,
              identity_key: identity_key,
              change_kind: :missing_item,
              node1: child,
              node2: nil,
            )
          end
          right.children.each_with_index do |child, index|
            next if matched_right.include?(index)

            differences << make_diff(
              path: pointer_child(path, index.to_s),
              dimension: :array_item,
              reason: "array item is unexpected",
              before: nil,
              after: child.value,
              schema_node: item_schema || child.schema_node,
              schema_required: false,
              identity_key: identity_key,
              change_kind: :unexpected_item,
              node1: nil,
              node2: child,
            )
          end
          return if schema_unordered?(schema)

          left_seq = matched.sort_by(&:first).map { |entry| entry[4] }
          right_seq = matched.sort_by { |entry| entry[1] }.map { |entry| entry[4] }
          return if left_seq == right_seq

          if @algorithm == :semantic
            matched.each do |left_idx, right_idx, lnode, rnode, _key|
              next if left_idx == right_idx

              differences << make_diff(
                path: pointer_child(path, right_idx.to_s),
                dimension: :moved,
                reason: "uniqueItems array item moved from position " \
                        "#{left_idx} to #{right_idx}",
                before: lnode.value,
                after: rnode.value,
                schema_node: item_schema || lnode.schema_node,
                identity_key: identity_key,
                change_kind: :moved,
                node1: lnode,
                node2: rnode,
              )
            end
          else
            differences << make_diff(
              path: path,
              dimension: :element_order,
              reason: "uniqueItems array order differs",
              before: left_seq,
              after: right_seq,
              schema_node: schema,
              identity_key: identity_key,
              change_kind: :order,
              node1: left,
              node2: right,
            )
          end
        end

        def compare_positional_array(left, right, path, differences,
                                     identity_key, item_schema)
          max = [left.children.length, right.children.length].max
          (0...max).each do |index|
            left_child = left.children[index]
            right_child = right.children[index]
            child_path = pointer_child(path, index.to_s)
            if left_child && right_child
              compare_nodes(left_child, right_child, path: child_path,
                                                     differences: differences,
                                                     identity_key: identity_key)
            elsif left_child
              differences << make_diff(
                path: child_path,
                dimension: :array_item,
                reason: "array item at position #{index} is missing in received",
                before: left_child.value,
                after: nil,
                schema_node: item_schema || left_child.schema_node,
                schema_required: false,
                identity_key: identity_key,
                change_kind: :missing_item,
                node1: left_child,
                node2: nil,
              )
            else
              differences << make_diff(
                path: child_path,
                dimension: :array_item,
                reason: "array item at position #{index} is unexpected",
                before: nil,
                after: right_child.value,
                schema_node: item_schema || right_child.schema_node,
                schema_required: false,
                identity_key: identity_key,
                change_kind: :unexpected_item,
                node1: nil,
                node2: right_child,
              )
            end
          end
        end

        def canonical_key(value)
          case value
          when Hash
            body = value.keys.map(&:to_s).uniq.sort.map do |key|
              item = if value.key?(key)
                       value[key]
                     else
                       value[key.to_sym]
                     end
              "#{key.inspect}:#{canonical_key(item)}"
            end.join(",")
            "{#{body}}"
          when Array
            body = value.map { |item| canonical_key(item) }.join(",")
            "[#{body}]"
          when Numeric
            "num:#{value.to_r}"
          when String
            "str:#{value}"
          else
            "#{value.class}:#{value.inspect}"
          end
        end

        def identity_label(identity, display)
          "#{identity[:display_field]}=#{display}"
        end

        def item_path(path, index, identity, display)
          if identity
            base = path.empty? ? "" : path
            "#{base}/#{identity[:display_field]}=#{display}"
          else
            pointer_child(path, index.to_s)
          end
        end

        def pointer_child(path, token)
          escaped = token.to_s.gsub("~", "~0").gsub("/", "~1")
          "#{path}/#{escaped}"
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Naming/MethodParameterName
