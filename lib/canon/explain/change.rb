# frozen_string_literal: true

module Canon
  module Explain
    # One deterministic change record derived from a canon diff entry
    # (a {Canon::Diff::DiffNode}, a legacy JSON/YAML difference Hash, or a
    # Symbol diff entry).
    #
    # +kind+ is one of {KINDS}: +:added+ (present only in the second
    # document), +:removed+ (present only in the first), +:changed+
    # (different content), +:reordered+ (order-only change), or
    # +:formatting+ (formatting-only diff).
    class Change
      # The closed set of change kinds.
      KINDS = %i[added removed changed reordered formatting].freeze

      # Dimensions whose diff reason names the changed items more precisely
      # than their serialized before/after content.
      REASON_DIMENSIONS = %i[attribute_presence].freeze

      # Order-sensitive dimensions.
      REORDER_DIMENSIONS = %i[attribute_order element_position key_order].freeze

      # Human-readable subject for each diff dimension / legacy diff code
      # mapping.
      SUBJECTS = {
        text_content: "text content",
        text: "text",
        attribute_values: "attribute values",
        attribute_presence: "attributes",
        attribute_order: "attribute order",
        comments: "comment",
        element_structure: "element structure",
        element_hierarchy: "element hierarchy",
        element_position: "element position",
        structural_whitespace: "structural whitespace",
        whitespace_adjacency: "whitespace",
        namespace_declarations: "namespace declarations",
        namespace_uri: "namespace URI",
        schema_validation: "schema validation",
        key_order: "key order",
        key_presence: "key",
        value: "value",
        value_type: "value type",
        array_length: "array length",
        array_element: "array element",
        document: "document",
      }.freeze

      KIND_VERBS = {
        added: "Added",
        removed: "Removed",
        changed: "Changed",
        reordered: "Reordered",
      }.freeze

      MAX_PREVIEW_LENGTH = 100
      NULL_PREVIEW = "null"

      attr_reader :path, :kind, :dimension, :before, :after, :reason,
                  :description

      # @param path [String] change location (diff path, "(root)" at root)
      # @param kind [Symbol] one of {KINDS}
      # @param dimension [Symbol, nil] diff dimension
      # @param before [Object, nil] value/content in the first document
      # @param after [Object, nil] value/content in the second document
      # @param reason [String, nil] the diff's own reason
      # @param normative [Boolean] whether the change affects equivalence
      # @param formatting [Boolean] whether the change is formatting-only
      # @param description [String] deterministic human-readable sentence
      def initialize(path:, kind:, description:, dimension: nil, before: nil,
                     after: nil, reason: nil, normative: true,
                     formatting: false)
        @path = path
        @kind = kind
        @dimension = dimension
        @before = before
        @after = after
        @reason = reason
        @normative = normative
        @formatting = formatting
        @description = description
      end

      # Whether the change affects equivalence.
      def normative?
        @normative == true && !formatting?
      end

      # Whether the change is formatting-only.
      def formatting?
        @formatting == true
      end

      # Whether the change is tracked but does not affect equivalence.
      def informative?
        !normative? && !formatting?
      end

      # @return [Hash] the JSON-ready change shape (Symbol keys)
      def to_h
        {
          path: path,
          kind: kind,
          dimension: dimension,
          normative: normative?,
          formatting: formatting?,
          before: before,
          after: after,
          reason: reason,
          description: description,
        }
      end

      class << self
        # Build a {Change} from any diff entry canon produces.
        #
        # @param diff [Canon::Diff::DiffNode, Hash, Symbol] the diff entry
        # @param presence [Canon::Explain::Presence, nil] document presence
        #   helper used to disambiguate null-valued key diffs
        # @return [Canon::Explain::Change]
        def from_difference(diff, presence: nil)
          case diff
          when Canon::Diff::DiffNode
            from_diff_node(diff)
          when Hash
            from_hash_diff(diff, presence: presence)
          when Symbol
            from_symbol_diff(diff)
          else
            raise Canon::Error,
                  "Unsupported diff entry: #{diff.class}"
          end
        end

        # Build a {Change} from an XML/HTML/semantic {Canon::Diff::DiffNode}.
        def from_diff_node(node)
          path = location(node.path)
          before = node.serialized_before
          after = node.serialized_after
          kind = node_kind(node, before, after)
          informative = node.normative != true && node.formatting != true
          detail = node_detail(node, kind, before, after)
          new(
            path: path, kind: kind, dimension: node.dimension,
            before: before, after: after, reason: node.reason,
            normative: node.normative == true,
            formatting: node.formatting == true,
            description: sentence(path: path, kind: kind,
                                  dimension: node.dimension, detail: detail,
                                  informative: informative)
          )
        end

        # Build a {Change} from a legacy JSON/YAML difference Hash
        # (+:path+, +:value1+, +:value2+, +:diff_code+).
        def from_hash_diff(diff, presence: nil)
          path = location(diff[:path])
          before = diff[:value1]
          after = diff[:value2]
          code = diff[:diff_code]
          kind, dimension = hash_kind_and_dimension(
            code, before, after, path, presence
          )
          detail = hash_detail(dimension, kind, before, after)
          new(
            path: path, kind: kind, dimension: dimension,
            before: before, after: after,
            reason: Canon::Comparison.code_label(code),
            normative: true, formatting: false,
            description: sentence(path: path, kind: kind, dimension: dimension,
                                  detail: detail, informative: false)
          )
        end

        # Build a {Change} from a bare Symbol diff entry (e.g. +:different+
        # for +:string+ format comparisons).
        def from_symbol_diff(symbol)
          path = "(root)"
          reason = symbol.to_s
          new(
            path: path, kind: :changed, dimension: :document,
            before: nil, after: nil, reason: reason,
            normative: true, formatting: false,
            description: sentence(path: path, kind: :changed,
                                  dimension: :document, detail: reason,
                                  informative: false)
          )
        end

        private

        # Root paths display as "(root)".
        def location(path)
          text = path.to_s
          text.empty? ? "(root)" : text
        end

        # Classify a {Canon::Diff::DiffNode}.
        def node_kind(node, before, after)
          return :formatting if node.formatting == true
          return :reordered if REORDER_DIMENSIONS.include?(node.dimension)

          if node.dimension == :attribute_presence
            attribute_presence_kind(node) || :changed
          else
            presence_kind(before, after) || :changed
          end
        end

        # Added vs removed from the attribute key sets, when the comparator
        # recorded them.
        def attribute_presence_kind(node)
          attrs_before = node.attributes_before
          attrs_after = node.attributes_after
          return nil unless attrs_before.is_a?(Hash) && attrs_after.is_a?(Hash)

          added = attrs_after.keys - attrs_before.keys
          removed = attrs_before.keys - attrs_after.keys
          return :added if added.any? && removed.empty?
          return :removed if removed.any? && added.empty?

          nil
        end

        # Added vs removed from the presence of serialized content.
        def presence_kind(before, after)
          return :added if before.nil? && !after.nil?
          return :removed if !before.nil? && after.nil?

          nil
        end

        # The detail fragment of a DiffNode sentence.
        def node_detail(node, kind, before, after)
          if REASON_DIMENSIONS.include?(node.dimension) && node.reason
            return node.reason
          end

          case kind
          when :added
            after.nil? ? node.reason : preview(after)
          when :removed
            before.nil? ? node.reason : preview(before)
          else
            changed_detail(before, after, node.reason)
          end
        end

        # The detail fragment of a changed/reordered/formatting sentence.
        def changed_detail(before, after, reason)
          if (before.nil? && after.nil?) || (before == after && reason)
            reason
          elsif before.nil?
            "absent → #{preview(after)}"
          elsif after.nil?
            "#{preview(before)} → absent"
          else
            "#{preview(before)} → #{preview(after)}"
          end
        end

        # Kind and dimension for a legacy JSON/YAML diff code.
        def hash_kind_and_dimension(code, before, after, path, presence)
          case code
          when Canon::Comparison::MISSING_HASH_KEY
            [missing_key_kind(before, after, path, presence), :key_presence]
          when Canon::Comparison::UNEQUAL_HASH_KEY_ORDER
            %i[reordered key_order]
          when Canon::Comparison::UNEQUAL_HASH_VALUES
            %i[changed value]
          when Canon::Comparison::UNEQUAL_ARRAY_LENGTHS
            %i[changed array_length]
          when Canon::Comparison::UNEQUAL_ARRAY_ELEMENTS
            %i[changed array_element]
          when Canon::Comparison::MOVED_NODE
            %i[reordered element_position]
          when Canon::Comparison::UNEQUAL_TYPES
            %i[changed value_type]
          else
            %i[changed value]
          end
        end

        # Added vs removed for a missing-key diff. A nil value on both
        # sides is ambiguous (a null-valued member was added or removed);
        # the document presence index resolves it when available.
        def missing_key_kind(before, after, path, presence)
          return :added if before.nil? && !after.nil?
          return :removed if !before.nil? && after.nil?
          return :changed unless presence&.available?

          in_first = presence.include?(path, 0)
          in_second = presence.include?(path, 1)
          return :added if in_second && !in_first
          return :removed if in_first && !in_second

          :changed
        end

        # The detail fragment of a legacy JSON/YAML diff sentence.
        def hash_detail(dimension, kind, before, after)
          return null_member_detail(kind, before, after) if dimension == :key_presence

          "#{preview(before)} → #{preview(after)}"
        end

        # Detail for a missing-key diff (nil renders as JSON null here: the
        # member exists on the side it was found on).
        def null_member_detail(kind, before, after)
          case kind
          when :added then preview(after)
          when :removed then preview(before)
          else "null-valued key added or removed"
          end
        end

        # The full deterministic sentence for a change.
        def sentence(path:, kind:, dimension:, detail:, informative:)
          subject = SUBJECTS.fetch(dimension, "difference")
          head = if kind == :formatting
                   "Formatting-only change in #{subject} at #{path}"
                 else
                   "#{KIND_VERBS.fetch(kind)} #{subject} at #{path}"
                 end
          head = "#{head}: #{detail}" if detail && !detail.empty?
          head = "#{head} (informative)" if informative
          "#{head}."
        end

        # A compact deterministic preview of a value; nil renders as the
        # JSON null literal.
        def preview(value)
          return NULL_PREVIEW if value.nil?

          text = render(value)
          if text.length > MAX_PREVIEW_LENGTH
            "#{text[0, MAX_PREVIEW_LENGTH]}…"
          else
            text
          end
        end

        # JSON rendering of a value, falling back to to_s for values that
        # are not JSON-representable (e.g. YAML dates).
        def render(value)
          Canon::JsonParsing.generate(value)
        rescue StandardError
          value.to_s
        end
      end
    end
  end
end
