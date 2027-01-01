# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName

module Canon
  module Schema
    module AwareMerge
      # Shared schema-aware merge helpers: conflict construction and
      # classification, schema annotation extraction, value
      # normalization and tolerance/normalization accessors used by both
      # the instance (JSON/YAML/TOML) and XML merge engines.
      module Helpers
        private

        def absent
          Canon::Merge::ABSENT
        end

        def absent?(value)
          value.equal?(absent)
        end

        def schema_type_name(node)
          return nil unless node

          metadata = node.metadata || {}
          type = metadata[:type] || metadata[:type_local]
          return type.to_s if type.is_a?(String) && !type.empty?

          datatype = node.datatype
          if datatype&.name && !datatype.name.empty?
            return datatype.name
          end

          types = node.types
          return types.join("|") unless types.empty?

          kind = node.kind.to_s
          kind == "schema" ? nil : kind
        end

        def schema_required?(node, fallback: nil)
          return fallback unless fallback.nil?
          return false unless node

          node.cardinality.required?
        end

        def conflict_entry(path:, base:, ours:, theirs:, reason:,
                           schema_node: nil, schema_required: nil,
                           change_kind: nil, identity_key: nil,
                           message: nil, schema_path: nil,
                           schema_type: nil)
          entry = {
            path: path,
            base: normalize_conflict_value(base),
            ours: normalize_conflict_value(ours),
            theirs: normalize_conflict_value(theirs),
            reason: reason,
          }
          entry[:message] = message if message
          if schema_node || schema_path || schema_type
            entry[:schema_path] = schema_path || schema_node&.path
            entry[:schema_type] = schema_type || schema_type_name(schema_node)
            entry[:schema_required] =
              schema_required?(schema_node, fallback: schema_required)
            entry[:schema_change_kind] = change_kind || reason
          end
          entry[:identity_key] = identity_key if identity_key
          apply_classifier(entry)
          entry
        end

        def normalize_conflict_value(value)
          return nil if value.nil? || absent?(value)

          case value
          when Hash
            value.each_with_object({}) do |(key, item), out|
              out[key.to_s] = normalize_conflict_value(item)
            end
          when Array
            value.map { |item| normalize_conflict_value(item) }
          when Symbol, Date, Time, DateTime
            value.to_s
          when String
            value.dup
          else
            if defined?(Canon::Toml::Datetime) &&
                value.is_a?(Canon::Toml::Datetime)
              value.to_s
            else
              value
            end
          end
        end

        def apply_classifier(entry)
          return unless @classifier

          unless @classifier.is_a?(Proc) || @classifier.is_a?(Method)
            raise Canon::Error,
                  "conflict classifier must be a Proc or Method, " \
                  "got #{@classifier.class}"
          end
          result = @classifier.call(entry)
          return if result.nil?

          entry[:classification] =
            result.is_a?(Hash) ? normalize_conflict_value(result) : result
        end

        def merge_presence(base_present, ours_present, theirs_present)
          return ours_present if ours_present == theirs_present
          return theirs_present if ours_present == base_present
          return ours_present if theirs_present == base_present

          ours_present
        end

        def scalar_compare(left, right, schema_node, lexical: false)
          Canon::Schema::ValueComparator.compare(
            left, right,
            node: schema_node,
            tolerance: @tolerance,
            unicode_normalization: @unicode_normalization,
            lexical: lexical
          )
        end

        def declared_ordering(node)
          return :ordered unless node

          return :unordered if node.unordered?
          return :ordered if node.ordered?

          :ordered
        end

        def pointer_child(path, token)
          escaped = token.to_s.gsub("~", "~0").gsub("/", "~1")
          "#{path}/#{escaped}"
        end

        def sort_and_uniquify_conflicts(conflicts)
          indexed = conflicts.each_with_index.to_a
          seen = {}
          ordered = []
          indexed.sort_by { |(conflict, index)| [conflict[:path].to_s, index] }
            .each do |conflict, _index|
            key = [
              conflict[:path], conflict[:reason],
              conflict[:schema_change_kind], conflict[:identity_key]
            ]
            next if seen[key]

            seen[key] = true
            ordered << conflict
          end
          ordered
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName
