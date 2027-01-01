# frozen_string_literal: true

module Canon
  class Cli
    # Normalised, serialisation-ready view of one comparison result
    # (moxml/canon#453). Turns both difference shapes the comparison
    # pipeline produces — DiffNode objects (XML/HTML) and legacy Hash
    # entries (JSON/YAML) — into uniform entries shared by the JSON and
    # SARIF renderers.
    module DiffDocument
      # Preview length for legacy hash values in messages.
      PREVIEW_LENGTH = 40

      # Dimension names for the legacy comparison-result codes (JSON/YAML
      # leaf and structural differences).
      DIFF_CODE_DIMENSIONS = {
        Canon::Comparison::MISSING_ATTRIBUTE => "attribute",
        Canon::Comparison::MISSING_NODE => "structure",
        Canon::Comparison::UNEQUAL_ATTRIBUTES => "attribute_values",
        Canon::Comparison::UNEQUAL_COMMENTS => "comments",
        Canon::Comparison::UNEQUAL_DOCUMENTS => "document",
        Canon::Comparison::UNEQUAL_ELEMENTS => "structure",
        Canon::Comparison::UNEQUAL_NODES_TYPES => "node_type",
        Canon::Comparison::UNEQUAL_TEXT_CONTENTS => "text_content",
        Canon::Comparison::MISSING_HASH_KEY => "missing_key",
        Canon::Comparison::UNEQUAL_HASH_VALUES => "hash_value",
        Canon::Comparison::UNEQUAL_HASH_KEY_ORDER => "key_order",
        Canon::Comparison::UNEQUAL_ARRAY_LENGTHS => "array_length",
        Canon::Comparison::UNEQUAL_ARRAY_ELEMENTS => "array_element",
        Canon::Comparison::UNEQUAL_TYPES => "value_type",
        Canon::Comparison::UNEQUAL_PRIMITIVES => "value",
        Canon::Comparison::MOVED_NODE => "element_position",
      }.freeze

      module_function

      # Convert the differences of a comparison result into entries.
      #
      # @param result [Canon::Comparison::ComparisonResult] the result
      # @return [Array<Hash>] one normalised entry per difference
      def entries(result)
        result.differences.map { |diff| entry(diff) }
      end

      # Convert one difference (DiffNode or legacy Hash) into an entry.
      #
      # @param diff [Canon::Diff::DiffNode, Hash] the difference
      # @return [Hash] { dimension:, severity:, path:, message:,
      #   before:, after: }
      def entry(diff)
        if diff.is_a?(Canon::Diff::DiffNode)
          node_entry(diff)
        else
          hash_entry(diff)
        end
      end

      # Normalise a DiffNode.
      #
      # @param node [Canon::Diff::DiffNode] the difference node
      # @return [Hash] the entry
      def node_entry(node)
        entry = {
          dimension: node.dimension.to_s,
          severity: severity(node),
          path: node.path,
          message: node.reason.to_s,
          before: node.serialized_before,
          after: node.serialized_after,
        }
        entry[:schema] = node.schema_annotations if node.schema_annotated?
        entry
      end

      # Normalise a legacy comparison Hash.
      #
      # @param hash [Hash] { path:, diff_code:, value1:, value2: }
      # @return [Hash] the entry
      def hash_entry(hash)
        {
          dimension: hash_dimension(hash),
          severity: "normative",
          path: hash[:path],
          message: hash_message(hash),
          before: hash[:value1],
          after: hash[:value2],
        }
      end

      # The severity tier of a DiffNode: "normative", "informative" or
      # "formatting".
      #
      # @param node [Canon::Diff::DiffNode] the difference node
      # @return [String] the severity
      def severity(node)
        return "formatting" if node.formatting?
        return "informative" if node.informative?

        "normative"
      end

      # The dimension name of a legacy difference, derived from its
      # comparison code ("primitives differ" -> "value"); a supplied
      # description still wins and is snake-cased.
      #
      # @param hash [Hash] the legacy difference
      # @return [String] the dimension name
      def hash_dimension(hash)
        unless hash[:diff_code_description]
          mapped = DIFF_CODE_DIMENSIONS[hash[:diff_code]]
          return mapped if mapped
        end
        label = hash[:diff_code_description] ||
          Canon::Comparison.code_label(hash[:diff_code])
        label.to_s.downcase.tr(" ", "_")
      end

      # Human-readable message for a legacy difference.
      #
      # @param hash [Hash] the legacy difference
      # @return [String] the message
      def hash_message(hash)
        text = hash_dimension(hash).tr("_", " ")
        text = "#{text} at #{hash[:path]}" if hash[:path]
        if hash.key?(:value1) || hash.key?(:value2)
          text = "#{text} (#{preview(hash[:value1])} vs " \
                 "#{preview(hash[:value2])})"
        end
        text
      end

      def preview(value)
        text = value.nil? ? "null" : value.to_s
        return text if text.length <= PREVIEW_LENGTH

        "#{text[0, PREVIEW_LENGTH - 3]}..."
      end
    end
  end
end
