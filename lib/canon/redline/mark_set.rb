# frozen_string_literal: true

module Canon
  module Redline
    # Word-level change marks for a before/after text pair.
    #
    # A MarkSet is the attachable form of a word-level diff: it stores the
    # edit script ({Segment} list) plus the two original strings, and
    # exposes the projections needed by renderers (before-side, after-side,
    # deletions, insertions).
    #
    # Mark sets can be attached to DiffNodes via {Canon::Redline.mark} (the
    # DiffNode exposes them as +diff_node.redline+).
    class MarkSet
      attr_reader :before, :after, :segments

      # Build a mark set from a before/after text pair.
      #
      # @param before [String, nil] the before text
      # @param after [String, nil] the after text
      # @return [MarkSet] the computed marks
      def self.from(before, after)
        new(before: before, after: after,
            segments: WordDiff.diff(before, after))
      end

      # @param before [String, nil] the before text
      # @param after [String, nil] the after text
      # @param segments [Array<Segment>] the edit script
      def initialize(before:, after:, segments:)
        @before = before.to_s
        @after = after.to_s
        @segments = segments.freeze
        @before_segments = @segments.reject(&:insert?).freeze
        @after_segments = @segments.reject(&:delete?).freeze
        freeze
      end

      # Segments projected onto the before (old) side: equal + delete.
      #
      # @return [Array<Segment>] before-side segments
      def before_segments
        @before_segments
      end

      # Segments projected onto the after (new) side: equal + insert.
      #
      # @return [Array<Segment>] after-side segments
      def after_segments
        @after_segments
      end

      # @return [Boolean] true when the pair differs in at least one token
      def changed?
        @segments.any?(&:changed?)
      end

      # @return [Array<String>] deleted token runs
      def deletions
        @segments.select(&:delete?).map(&:text)
      end

      # @return [Array<String>] inserted token runs
      def insertions
        @segments.select(&:insert?).map(&:text)
      end

      # @return [Hash] plain hash representation
      def to_h
        {
          before: @before,
          after: @after,
          segments: @segments.map(&:to_h),
        }
      end

      # Render the segments as inline HTML spans: equal text escaped as
      # plain text, deletions wrapped in +<del>+, insertions in +<ins>+.
      # Deterministic and HTML-escaped.
      #
      # @return [String] inline HTML fragment
      def to_html
        @segments.map do |segment|
          text = HtmlEscaper.escape(segment.text)
          if segment.delete?
            "<del>#{text}</del>"
          elsif segment.insert?
            "<ins>#{text}</ins>"
          else
            text
          end
        end.join
      end

      # @param other [Object] object to compare
      # @return [Boolean] true when both texts and segments are equal
      def ==(other)
        other.is_a?(MarkSet) &&
          before == other.before &&
          after == other.after &&
          segments == other.segments
      end

      # @return [String] inspect representation
      def inspect
        "#<#{self.class.name} before=#{before.inspect} " \
          "after=#{after.inspect} segments=#{segments.length}>"
      end
    end
  end
end
