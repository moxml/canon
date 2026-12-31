# frozen_string_literal: true

module Canon
  module Redline
    # One run of text in a word-level edit script.
    #
    # A segment carries one of three operations:
    #
    # * +:equal+ - the text is unchanged;
    # * +:delete+ - the text is present only in the before string;
    # * +:insert+ - the text is present only in the after string.
    #
    # Segments are immutable value objects; concatenating the text of every
    # +:equal+ and +:delete+ segment yields the before string, and
    # concatenating +:equal+ and +:insert+ yields the after string.
    class Segment
      OPERATIONS = %i[equal delete insert].freeze

      attr_reader :operation, :text

      # @param operation [Symbol] :equal, :delete, or :insert
      # @param text [String] the segment text
      # @raise [ArgumentError] when +operation+ is not a known operation
      def initialize(operation:, text:)
        unless OPERATIONS.include?(operation)
          raise ArgumentError, "Unknown segment operation: #{operation.inspect}"
        end

        @operation = operation
        @text = -text.to_s
        freeze
      end

      # @return [Boolean] true when the segment is unchanged
      def equal?
        @operation == :equal
      end

      # @return [Boolean] true when the segment exists only before
      def delete?
        @operation == :delete
      end

      # @return [Boolean] true when the segment exists only after
      def insert?
        @operation == :insert
      end

      # @return [Boolean] true when the segment marks a change
      def changed?
        !equal?
      end

      # @return [Hash] plain hash representation
      def to_h
        { operation: @operation, text: @text }
      end

      # @param other [Object] object to compare
      # @return [Boolean] true when both operation and text are equal
      def ==(other)
        other.is_a?(Segment) &&
          operation == other.operation &&
          text == other.text
      end

      alias eql? ==

      # @return [Integer] hash code consistent with {==}
      def hash
        [operation, text].hash
      end

      # @return [String] inspect representation
      def inspect
        "#<#{self.class.name} #{operation} #{text.inspect}>"
      end
    end
  end
end
