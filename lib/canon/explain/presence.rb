# frozen_string_literal: true

module Canon
  module Explain
    # Answers "is this diff path present in the first/second document?"
    # for the JSON/YAML data-model diff. The indexes are built lazily —
    # only when a null-valued member diff needs disambiguating.
    class Presence
      # @param documents [Array, nil] the two compared documents
      # @param format [Symbol, nil] their format (+:json+ or +:yaml+)
      def initialize(documents, format)
        @documents = documents
        @format = format
      end

      # Whether both documents can be checked.
      #
      # @return [Boolean]
      def available?
        !indexes_or_nil.nil?
      end

      # Whether the path is present on the given side.
      #
      # @param path [String] comparator diff path
      # @param side [Integer] 0 for the first document, 1 for the second
      # @return [Boolean] false when the side could not be indexed; check
      #   {#available?} to distinguish
      def include?(path, side)
        indexes = indexes_or_nil
        return false unless indexes

        indexes[side].include?(path)
      end

      private

      def indexes_or_nil
        return @indexes_or_nil if defined?(@indexes_or_nil)

        @indexes_or_nil = build_indexes
      end

      def build_indexes
        unless @documents.is_a?(Array) && @documents.length == 2
          return nil
        end

        @documents.map { |doc| PathIndex.new(doc, @format) }
      end
    end
  end
end
