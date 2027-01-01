# frozen_string_literal: true

module Canon
  module Pdf
    # Deterministic word-level diff between two extracted PDF documents,
    # backed by {Canon::Redline.word_diff}.
    class DiffResult
      # @return [Document] the first document
      attr_reader :before

      # @return [Document] the second document
      attr_reader :after

      # @return [Array<Canon::Redline::Segment>] coalesced word segments
      attr_reader :segments

      def initialize(before:, after:, segments: nil)
        unless before.is_a?(Document) && after.is_a?(Document)
          raise ArgumentError, "PDF diff requires two Document models"
        end

        @before = before
        @after = after
        @segments = Array(
          segments || Canon::Redline.word_diff(before.text, after.text),
        ).freeze
        @mark_set = Canon::Redline::MarkSet.new(
          before: before.text, after: after.text, segments: @segments,
        )
        freeze
      end

      # @return [Canon::Redline::MarkSet] the change-mark set
      def mark_set
        @mark_set
      end

      # @return [Boolean] true when every word segment is equal
      def equivalent?
        @segments.all?(&:equal?)
      end

      # @return [Boolean] true when the texts differ
      def changed?
        !equivalent?
      end

      # @return [Array<String>] inserted token runs
      def insertions
        @segments.select(&:insert?).map(&:text)
      end

      # @return [Array<String>] deleted token runs
      def deletions
        @segments.select(&:delete?).map(&:text)
      end

      # @return [String] inline HTML `<del>`/`<ins>` fragment
      def html
        @mark_set.to_html
      end

      # @return [Hash] plain value representation
      def to_h
        {
          equivalent: equivalent?,
          before: @before.text,
          after: @after.text,
          insertions: insertions,
          deletions: deletions,
          segments: @segments.map(&:to_h),
        }
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(DiffResult) &&
          other.before == @before &&
          other.after == @after &&
          other.segments == @segments
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @before, @after, @segments].hash
      end
    end
  end
end
