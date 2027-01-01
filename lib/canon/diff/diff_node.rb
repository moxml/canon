# frozen_string_literal: true

module Canon
  module Diff
    # Represents a semantic difference between two nodes in a comparison tree
    # This is created during the Comparison Layer and carries information about
    # which dimension caused the difference and whether it's normative or informative
    #
    # DiffNode is library-agnostic - it works with data extracted from nodes,
    # not the raw node references themselves. This allows Canon to work with
    # any parsing library (Nokogiri, Moxml, etc.) without being tied to it.
    class DiffNode
      attr_reader :node1, :node2
      attr_accessor :dimension, :reason, :normative, :formatting,
                    # Enriched metadata for Stage 4 rendering
                    :path, # Canonical path with ordinal indices
                    :serialized_before,  # Serialized content for display (before)
                    :serialized_after,   # Serialized content for display (after)
                    :attributes_before,  # Normalized attributes hash (before)
                    :attributes_after,   # Normalized attributes hash (after)
                    # Character range enrichment (populated by DiffNodeEnricher)
                    :char_ranges,        # Array<DiffCharRange> for this node (attr_accessor)
                    :line_range_before,  # [start_line, end_line] in text1
                    :line_range_after,   # [start_line, end_line] in text2
                    # Word-level change marks (populated by Canon::Redline.mark)
                    :redline, # Canon::Redline::MarkSet or nil
                    # Token-level change spans for the node's changed text
                    # or attribute values (populated by the semantic lane as
                    # a Canon::Redline::MarkSet; nil when the node carries
                    # no text/attribute-value change spans)
                    :word_diff,
                    # Schema-aware diff annotations (nil in schema-less mode)
                    :schema_path, :schema_type, :schema_required,
                    :identity_key, :schema_change_kind

      # @param node1 [Object] The first node being compared
      # @param node2 [Object] The second node being compared
      # @param dimension [Symbol] The match dimension that caused this diff
      #   (e.g., :text_content, :attribute_whitespace, :structural_whitespace,
      #   :comments, :key_order)
      # @param reason [String] Human-readable explanation of the difference
      # @param path [String, nil] Optional canonical path with ordinal indices
      # @param serialized_before [String, nil] Optional serialized content for display
      # @param serialized_after [String, nil] Optional serialized content for display
      # @param attributes_before [Hash, nil] Optional normalized attributes hash
      # @param attributes_after [Hash, nil] Optional normalized attributes hash
      # rubocop:disable-next Metrics/ParameterLists
      def initialize(node1:, node2:, dimension:, reason: nil,
                     path: nil, serialized_before: nil, serialized_after: nil,
                     attributes_before: nil, attributes_after: nil,
                     schema_path: nil, schema_type: nil,
                     schema_required: nil, identity_key: nil,
                     schema_change_kind: nil, normative: nil,
                     formatting: nil)
        @node1 = node1
        @node2 = node2
        @dimension = dimension
        @reason = reason
        @normative = normative # nil unless supplied by schema-aware diff
        @formatting = formatting # nil unless supplied by schema-aware diff
        # Enriched metadata (optional, populated by PathBuilder and NodeSerializer)
        @path = path
        @serialized_before = serialized_before
        @serialized_after = serialized_after
        @attributes_before = attributes_before
        @attributes_after = attributes_after
        @schema_path = schema_path
        @schema_type = schema_type
        @schema_required = schema_required
        @identity_key = identity_key
        @schema_change_kind = schema_change_kind
      end

      # @return [Boolean] true when schema annotations are present
      def schema_annotated?
        !@schema_path.nil? || !@schema_type.nil? ||
          !@schema_required.nil? || !@identity_key.nil? ||
          !@schema_change_kind.nil?
      end

      # @return [Hash] schema annotations (empty in schema-less mode)
      def schema_annotations
        annotations = {}
        annotations[:schema_path] = @schema_path unless @schema_path.nil?
        annotations[:schema_type] = @schema_type unless @schema_type.nil?
        annotations[:schema_required] = @schema_required unless @schema_required.nil?
        annotations[:identity_key] = @identity_key unless @identity_key.nil?
        unless @schema_change_kind.nil?
          annotations[:schema_change_kind] = @schema_change_kind
        end
        annotations
      end

      # @return [Boolean] declared required status (nil when unannotated)
      def schema_required?
        @schema_required == true
      end

      # @return [Boolean] declared optional status (nil when unannotated)
      def schema_optional?
        return false if @schema_required.nil?

        !@schema_required
      end

      # @return [Boolean] true if this diff is normative (affects equivalence)
      # Formatting-only diffs are never normative
      def normative?
        return false if formatting?

        @normative == true
      end

      # @return [Boolean] true if this diff is informative only (doesn't affect equivalence)
      # Formatting-only diffs are never informative
      def informative?
        return false if formatting?

        @normative == false
      end

      # @return [Boolean] true if this diff is formatting-only (purely cosmetic)
      # Formatting diffs are whitespace/line break differences with no semantic meaning
      def formatting?
        @formatting == true
      end

      def to_h
        hash = {
          node1: node1,
          node2: node2,
          dimension: dimension,
          reason: reason,
          normative: normative,
          formatting: formatting,
          path: path,
          serialized_before: serialized_before,
          serialized_after: serialized_after,
          attributes_before: attributes_before,
          attributes_after: attributes_after,
        }
        hash.merge!(schema_annotations) if schema_annotated?
        hash
      end

      def ==(other)
        other.is_a?(DiffNode) &&
          node1 == other.node1 &&
          node2 == other.node2 &&
          dimension == other.dimension &&
          reason == other.reason &&
          normative == other.normative &&
          formatting == other.formatting
        # Note: path and serialized content are not part of equality
        # since they're derived from nodes, not independent properties
      end
    end
  end
end
