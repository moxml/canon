# frozen_string_literal: true

module Canon
  class Policy
    # A declared schema version and the direction(s) it may participate
    # in: `:source` (old/input), `:target` (new/output) or `:both`.
    class SchemaVersion
      DIRECTIONS = %i[source target both].freeze

      # @return [Symbol] normalized version name
      attr_reader :name
      # @return [Symbol] :source, :target or :both
      attr_reader :direction
      # @return [String] display label
      attr_reader :label

      def initialize(name:, direction: :both, label: nil)
        @name = normalize_name(name)
        @direction = self.class.normalize_direction(direction)
        @label = label.nil? ? @name.to_s : label.to_s
      end

      # Normalizes a schema version name to a symbol.
      def self.normalize_name(name)
        text = name.to_s.strip
        if text.empty?
          raise InvalidSchemaVersionError,
                "schema version name must not be empty"
        end

        text.tr("-", "_").downcase.to_sym
      end

      # Normalizes and validates a direction.
      def self.normalize_direction(direction)
        key = direction.to_s.strip.tr("-", "_").downcase.to_sym
        return key if DIRECTIONS.include?(key)

        raise InvalidSchemaVersionError,
              "Unsupported schema direction: #{direction.inspect} " \
              "(expected source, target or both)"
      end

      # True when this version permits +direction+.
      def allows?(direction)
        requested = self.class.normalize_direction(direction)
        return @direction == :both if requested == :both

        @direction == :both || @direction == requested
      end

      # @return [Hash] structured representation
      def to_h
        { name: @name, direction: @direction, label: @label }
      end

      def ==(other)
        other.is_a?(SchemaVersion) && other.name == @name &&
          other.direction == @direction && other.label == @label
      end
      alias eql? ==

      def hash
        [self.class, @name, @direction, @label].hash
      end

      private

      def normalize_name(name)
        self.class.normalize_name(name)
      end
    end
  end
end
