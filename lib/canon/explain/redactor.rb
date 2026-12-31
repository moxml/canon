# frozen_string_literal: true

module Canon
  module Explain
    # Masks sensitive values in the structured explanation payload before
    # it leaves the process (sent to a provider) or is printed with
    # <tt>--redact</tt>.
    #
    # A String pattern masks every literal occurrence; a Regexp pattern
    # masks every match. The replacement is {MASK}.
    class Redactor
      # The mask that replaces redacted values.
      MASK = "[REDACTED]"

      # @param patterns [Array<String, Regexp>, String, Regexp, nil] the
      #   values to mask
      def initialize(patterns = [])
        @patterns = normalize(patterns)
      end

      # @return [Boolean] true when there is nothing to mask
      def empty?
        @patterns.empty?
      end

      # Apply the masks to a value (String, Array, Hash, or scalar).
      # Strings are masked; Hash keys and values are walked recursively;
      # Symbols and scalars pass through unchanged.
      #
      # @param value [Object]
      # @return [Object] the masked copy
      def apply(value)
        case value
        when String then mask(value)
        when Array then value.map { |item| apply(item) }
        when Hash then apply_hash(value)
        else value
        end
      end

      private

      def apply_hash(hash)
        hash.each_with_object({}) do |(key, item), copy|
          copy[apply(key)] = apply(item)
        end
      end

      def normalize(patterns)
        Array(patterns).compact.reject do |pattern|
          (pattern.is_a?(String) || pattern.is_a?(Symbol)) &&
            pattern.to_s.empty?
        end
      end

      def mask(string)
        @patterns.reduce(string) do |text, pattern|
          if pattern.is_a?(Regexp)
            text.gsub(pattern) { MASK }
          else
            text.gsub(pattern.to_s) { MASK }
          end
        end
      end
    end
  end
end
