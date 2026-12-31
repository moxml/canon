# frozen_string_literal: true

module Canon
  module Redline
    # One structure-aware change entry in a redline report.
    #
    # Entries are built from three sources:
    #
    # * {.from_diff_node} - a DiffNode produced by the DOM or semantic
    #   comparator (XML, HTML, semantic JSON/YAML). The path is the
    #   element-level path carried by the node (e.g.
    #   +"/#document[0]/root[0]/item[0]"+).
    # * {.from_legacy} - a legacy hash difference produced by the JSON and
    #   YAML comparators (+{path:, value1:, value2:, diff_code:}+). The path
    #   is rendered as an RFC 6901 JSON Pointer ({PointerPath}).
    # * {.from_operation} - a semantic tree-diff MOVE operation, annotated
    #   with its old and new paths.
    #
    # Every entry carries word-level change marks ({MarkSet}) computed from
    # its before/after text, so a renderer can emit inline
    # +<del>+/+<ins>+ markup without recomputing the diff.
    class ChangeEntry
      KINDS = %i[insert delete update move structure].freeze

      attr_reader :path, :kind, :dimension, :reason, :before, :after, :marks,
                  :key, :source, :word_diff

      # @param path [String] display path (element path or JSON Pointer)
      # @param kind [Symbol] one of {KINDS}
      # @param dimension [String, nil] match dimension or difference label
      # @param reason [String, nil] human-readable reason
      # @param normative [Boolean] whether the change affects equivalence
      # @param formatting [Boolean] whether the change is formatting-only
      # @param before [String, nil] before-side text/value
      # @param after [String, nil] after-side text/value
      # @param marks [MarkSet, nil] word-level change marks
      # @param word_diff [MarkSet, nil] token-level spans carried by the
      #   DiffNode (text and attribute-value changes)
      # @param key [String, nil] keyed member or element name
      # @param source [Symbol] :diff_node, :legacy, or :operation
      # rubocop:disable-next Metrics/ParameterLists
      def initialize(path:, kind:, dimension: nil, reason: nil, normative: true,
                     formatting: false, before: nil, after: nil, marks: nil,
                     word_diff: nil, key: nil, source: :diff_node)
        unless KINDS.include?(kind)
          raise ArgumentError, "Unknown change kind: #{kind.inspect}"
        end

        @path = path.to_s
        @kind = kind
        @dimension = dimension
        @reason = reason
        @normative = normative == true
        @formatting = formatting == true
        @before = before
        @after = after
        @marks = marks
        @word_diff = word_diff
        @key = key
        @source = source
        freeze
      end

      # @return [Boolean] true when the change affects equivalence
      def normative?
        @normative
      end

      # @return [Boolean] true when the change is formatting-only
      def formatting?
        @formatting
      end

      # @return [Boolean] true when the change is tracked but does not
      #   affect equivalence and is not formatting-only
      def informative?
        !@normative && !@formatting
      end

      # @return [Boolean] true when this entry is a moved block
      def moved?
        @kind == :move
      end

      # @return [Boolean] true when the entry carries word-level marks
      def marks?
        !@marks.nil?
      end

      # @return [Boolean] true when the entry carries DiffNode word-level
      #   spans (text / attribute-value changes)
      def word_diff?
        !@word_diff.nil?
      end

      # @return [Hash] plain hash representation
      def to_h
        {
          path: @path,
          kind: @kind,
          dimension: @dimension,
          reason: @reason,
          key: @key,
          normative: @normative,
          formatting: @formatting,
          before: @before,
          after: @after,
          source: @source,
          segments: @marks&.segments&.map(&:to_h),
          word_diff: @word_diff&.to_h,
        }
      end

      # @param other [Object] object to compare
      # @return [Boolean] true when every field is equal
      def ==(other)
        other.is_a?(ChangeEntry) &&
          path == other.path &&
          kind == other.kind &&
          dimension == other.dimension &&
          reason == other.reason &&
          normative? == other.normative? &&
          formatting? == other.formatting? &&
          before == other.before &&
          after == other.after &&
          marks == other.marks &&
          word_diff == other.word_diff &&
          key == other.key &&
          source == other.source
      end

      class << self
        # Build an entry from a DiffNode.
        #
        # @param node [Canon::Diff::DiffNode] the difference node
        # @param format [Symbol, nil] document format
        # @return [ChangeEntry] the entry
        def from_diff_node(node, format: nil)
          before = presence(node.serialized_before)
          after = presence(node.serialized_after)
          path = node.path.to_s
          path = "(#{node.dimension})" if path.empty?

          new(
            path: path,
            kind: kind_for(before, after),
            dimension: dimension_for(node),
            reason: node.reason,
            normative: node.normative?,
            formatting: node.formatting?,
            before: before,
            after: after,
            marks: marks_for(before, after),
            word_diff: node.word_diff,
            key: key_for_diff_node(node, path, format),
            source: :diff_node,
          )
        end

        # Build an entry from a legacy comparator difference hash.
        #
        # @param diff [Hash] legacy difference with :path, :value1,
        #   :value2 and :diff_code keys
        # @return [ChangeEntry] the entry
        def from_legacy(diff)
          raw_path = diff[:path].to_s
          before = format_value(diff[:value1])
          after = format_value(diff[:value2])
          code = diff[:diff_code]
          label = Canon::Comparison::CODE_LABELS[code] || "value"

          new(
            path: PointerPath.to_pointer(raw_path),
            kind: legacy_kind(code, diff[:value1]),
            dimension: label,
            reason: label,
            normative: true,
            formatting: false,
            before: before,
            after: after,
            marks: marks_for(before, after),
            key: PointerPath.key_for(raw_path),
            source: :legacy,
          )
        end

        # Build a moved-block entry from a semantic MOVE operation.
        #
        # @param operation [Canon::TreeDiff::Operations::Operation] move
        # @return [ChangeEntry] the entry
        def from_operation(operation)
          old_path = operation[:old_path].to_s
          new_path = operation[:new_path].to_s
          path = move_path(old_path, new_path)

          new(
            path: path,
            kind: :move,
            dimension: "move",
            reason: move_reason(old_path, new_path),
            normative: true,
            formatting: false,
            before: nil,
            after: nil,
            marks: nil,
            key: element_key_for(old_path.empty? ? new_path : old_path),
            source: :operation,
          )
        end

        # The keyed member or element name for an XML/HTML element path.
        #
        # Text nodes report the containing element name so the keyed
        # element is identified rather than the generic "text()" segment.
        #
        # @param path [String] element-level path
        # @return [String, nil] element name with the ordinal stripped
        def element_key_for(path)
          segments = path.to_s.split("/").reject(&:empty?)
          return nil if segments.empty?

          last = strip_ordinal(segments.last)
          if %w[text() #text].include?(last) && segments.length > 1
            strip_ordinal(segments[-2])
          else
            last
          end
        end

        # Strip a trailing +[N]+ ordinal from a path segment.
        #
        # @param segment [String] path segment
        # @return [String] segment without the ordinal
        def strip_ordinal(segment)
          segment.to_s.sub(/\[\d+\]\z/, "")
        end

        # @return [Boolean] true when the format uses JSON Pointer paths
        def pointer_format?(format)
          %i[json yaml].include?(format)
        end

        private

        # Treat nil and empty strings as "no text".
        def presence(value)
          return nil if value.nil?

          text = value.to_s
          text.empty? ? nil : text
        end

        def marks_for(before, after)
          return nil if before.nil? && after.nil?

          MarkSet.from(before.to_s, after.to_s)
        end

        def kind_for(before, after)
          if before && after
            :update
          elsif before
            :delete
          elsif after
            :insert
          else
            :structure
          end
        end

        def dimension_for(node)
          node.dimension&.to_s
        end

        def legacy_kind(code, before_value)
          if code == Canon::Comparison::MISSING_HASH_KEY
            before_value.nil? ? :insert : :delete
          else
            :update
          end
        end

        def format_value(value)
          case value
          when nil then nil
          when String then value
          when Numeric, TrueClass, FalseClass, Symbol then value.to_s
          else value.inspect
          end
        end

        def key_for_diff_node(node, path, format)
          if pointer_format?(format)
            attributes = node.attributes_before
            if attributes.is_a?(Hash) && attributes.key?("key")
              attributes["key"].to_s
            else
              PointerPath.key_for(path)
            end
          else
            element_key_for(path)
          end
        end

        def move_path(old_path, new_path)
          if !old_path.empty? && !new_path.empty? && old_path != new_path
            "#{old_path} → #{new_path}"
          elsif !new_path.empty?
            new_path
          else
            old_path
          end
        end

        def move_reason(old_path, new_path)
          if !old_path.empty? && !new_path.empty?
            "Moved from #{old_path} to #{new_path}"
          else
            "Moved block"
          end
        end
      end
    end
  end
end
