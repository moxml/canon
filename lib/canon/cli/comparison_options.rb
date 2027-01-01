# frozen_string_literal: true

module Canon
  class Cli
    # Builds the {Canon::Comparison} option hash from parsed CLI options.
    # Shared by `canon diff` and `canon diff --recursive` so both compare
    # with the same algorithm, preprocessing and match dimensions
    # (moxml/canon#453).
    module ComparisonOptions
      # The per-format match dimensions exposed as CLI flags.
      DIMENSIONS = %i[
        text_content structural_whitespace attribute_whitespace
        attribute_order attribute_values comments key_order
        whitespace_type
      ].freeze

      TOLERANCE_COMPONENT_KEYS = %w[absolute relative].freeze

      module_function

      # Build the comparison options.
      #
      # @param options [Hash] the parsed CLI options
      # @return [Hash] the options passed to Canon::Comparison.equivalent?
      def build(options)
        opts = {}
        opts[:match_profile] = options[:match_profile].to_sym if options[:match_profile]
        opts[:preprocessing] = options[:preprocessing].to_sym if options[:preprocessing]
        match = match_dimensions(options)
        opts[:match] = match unless match.empty?
        opts[:match_by] = options[:match_by] if options[:match_by]
        opts[:schema] = options[:schema] if options[:schema]
        if options[:schema_dialect] && options[:schema_dialect] != "auto"
          opts[:schema_dialect] = options[:schema_dialect]
        end
        if options[:numeric_tolerance]
          opts[:numeric_tolerance] = parse_numeric_tolerance(options[:numeric_tolerance])
        end
        if options[:unicode_normalization]
          opts[:unicode_normalization] = options[:unicode_normalization].to_sym
        end
        if options[:yaml_schema]
          opts[:yaml_schema] = options[:yaml_schema].to_sym
        end
        opts[:ignore_attr_order] = options.fetch(:ignore_attr_order, true)
        # Always request verbose comparison to get the ComparisonResult
        # carrying the differences; the CLI --verbose flag only affects
        # text output formatting.
        opts[:verbose] = true
        opts[:diff_algorithm] = algorithm(options)
        opts[:show_diffs] = options[:show_diffs].to_sym if options[:show_diffs]
        opts
      end

      # Parse an explicit numeric tolerance CLI value: a plain number
      # (absolute tolerance) or absolute=...,relative=... components.
      def parse_numeric_tolerance(value)
        text = value.to_s.strip
        if text.match?(/\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?\z/)
          return text.include?(".") || text.match?(/[eE]/) ? Float(text) : Integer(text)
        end

        result = {}
        text.split(/[,\s]+/).each do |part|
          key, val = part.split("=", 2)
          unless val && TOLERANCE_COMPONENT_KEYS.include?(key)
            raise Canon::Error,
                  "Invalid numeric_tolerance: #{value.inspect}. " \
                  "Use a number or absolute=...,relative=..."
          end
          result[key.to_sym] = val.include?(".") || val.match?(/[eE]/) ? Float(val) : Integer(val)
        end
        result
      end

      # The comparison algorithm selected on the command line.
      #
      # @param options [Hash] the parsed CLI options
      # @return [Symbol] :dom or :semantic
      def algorithm(options)
        (options[:diff_algorithm] || "dom").to_sym
      end

      # The match dimension overrides given on the command line.
      #
      # @param options [Hash] the parsed CLI options
      # @return [Hash] dimension => Symbol
      def match_dimensions(options)
        DIMENSIONS.each_with_object({}) do |dim, opts|
          opts[dim] = options[dim].to_sym if options[dim]
        end
      end
    end
  end
end
