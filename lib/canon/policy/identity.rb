# frozen_string_literal: true

module Canon
  class Policy
    # A named identity selector used to align items across two
    # documents (line ID, party identity, operation ID, ...).
    class Identity
      # @return [Symbol] selector name
      attr_reader :name
      # @return [Proc, Method] selector callable
      attr_reader :selector

      def initialize(name, selector)
        @name = name
        @selector = selector
      end

      # Applies the selector to a domain item.
      def call(node)
        @selector.call(node)
      end

      # @return [Hash] structured representation
      def to_h
        { name: @name }
      end

      def ==(other)
        other.is_a?(Identity) && other.name == @name &&
          other.selector == @selector
      end
      alias eql? ==

      def hash
        [self.class, @name, @selector].hash
      end
    end
  end
end
