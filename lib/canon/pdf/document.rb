# frozen_string_literal: true

module Canon
  module Pdf
    # Extracted PDF document model: ordered pages with normalized text
    # that feed the redline word-level diff machinery.
    class Document
      # @return [Array<Page>] pages in document order
      attr_reader :pages

      def initialize(pages: [])
        @pages = Array(pages).freeze
        freeze
      end

      # @return [Integer] number of pages
      def page_count
        @pages.length
      end

      # Look up a page by 1-based number.
      #
      # @param number [Integer] the 1-based page number
      # @return [Page, nil] the page or nil
      def page(number)
        index = number.to_i
        return nil if index < 1

        @pages[index - 1]
      end

      # @return [Boolean] true when no page has extracted text
      def empty?
        @pages.all?(&:empty?)
      end

      # @return [String] the whole document text (non-empty pages joined
      #   by a newline)
      def text
        @pages.map(&:text).reject(&:empty?).join("\n")
      end

      # Word-level diff of this document against another extracted
      # document.
      #
      # @param other [Document] the other document
      # @return [DiffResult] the deterministic word-level diff
      def word_diff(other)
        unless other.is_a?(Document)
          raise ArgumentError, "PDF word diff requires two Document models"
        end

        DiffResult.new(before: self, after: other)
      end
      alias diff word_diff

      # @param other [Document] the other document
      # @return [Canon::Redline::MarkSet] the word-level change marks
      def mark_set(other)
        word_diff(other).mark_set
      end

      # @param other [Document] the other document
      # @return [String] inline HTML `<del>`/`<ins>` fragment
      def redline_html(other)
        word_diff(other).html
      end

      # @return [Hash] plain value representation
      def to_h
        {
          page_count: page_count,
          pages: @pages.map(&:to_h),
          text: text,
        }
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(Document) && other.to_h == to_h
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, to_h].hash
      end
    end
  end
end
