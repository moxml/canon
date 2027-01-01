# frozen_string_literal: true

module Canon
  module Pdf
    # One page of an extracted PDF document: its 1-based page number and
    # normalized text lines.
    class Page
      # @return [Integer] the 1-based page number
      attr_reader :number

      # @return [Array<String>] normalized non-empty text lines
      attr_reader :lines

      def initialize(number:, lines:)
        @number = Integer(number)
        @lines = Array(lines).map { |line| line.to_s.freeze }.freeze
        freeze
      end

      # @return [String] the page text (lines joined with newlines)
      def text
        @lines.join("\n")
      end

      # @return [Integer] number of extracted lines
      def line_count
        @lines.length
      end

      # @return [Boolean] true when the page has no extracted text
      def empty?
        @lines.empty?
      end

      # @return [Hash] plain value representation
      def to_h
        {
          number: @number,
          lines: @lines,
          text: text,
        }
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(Page) && other.to_h == to_h
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, to_h].hash
      end
    end
  end
end
