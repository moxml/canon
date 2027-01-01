# frozen_string_literal: true

module Canon
  module Package
    module Xlsx
      # One worksheet cell in the XLSX cell-level model: its A1 reference
      # and grid position, canonical type and value, formula text (when
      # present) and resolved style.
      class Cell
        REF_PATTERN = /\A([A-Z]+)([0-9]+)\z/

        # @return [String] the A1 reference (uppercase, e.g. "B2")
        attr_reader :ref

        # @return [Integer] the 1-based row number
        attr_reader :row

        # @return [Integer] the 1-based column number (A = 1)
        attr_reader :column

        # @return [Symbol] one of `:number`, `:shared_string`,
        #   `:inline_string`, `:string`, `:boolean`, `:error` or `:date`
        attr_reader :type

        # @return [String, Boolean, nil] the canonical value: numeric
        #   values are canonical decimal strings, shared/inline/string
        #   values are strings, booleans are `true`/`false` and an
        #   empty cached value is nil
        attr_reader :value

        # @return [String, nil] the formula text without a leading "="
        #   (nil when the cell carries no formula text)
        attr_reader :formula

        # @return [Style] the resolved cell style
        attr_reader :style

        def initialize(ref:, row:, column:, type:, value:, formula: nil,
                       style: nil)
          @ref = ref.to_s.freeze
          @row = Integer(row)
          @column = Integer(column)
          @type = type
          @value = value
          @formula = formula.nil? ? nil : formula.to_s.freeze
          @style = style || Style::DEFAULT
          freeze
        end

        # Parse an A1 reference into `[row, column]`.
        #
        # @param ref [String] the A1 reference
        # @return [Array<Integer>] the 1-based row and column
        def self.parse_ref(ref)
          match = REF_PATTERN.match(ref.to_s)
          raise ArgumentError, "invalid cell reference: #{ref.inspect}" unless match

          [Integer(match[2], 10), column_index(match[1])]
        end

        # Convert column letters (`A` -> 1, `AA` -> 27).
        #
        # @param letters [String] uppercase column letters
        # @return [Integer] the 1-based column number
        def self.column_index(letters)
          letters.each_byte.reduce(0) do |acc, byte|
            (acc * 26) + (byte - 64)
          end
        end

        # Convert a column number to letters (1 -> `A`, 27 -> `AA`).
        #
        # @param index [Integer] the 1-based column number
        # @return [String] the uppercase column letters
        def self.column_name(index)
          value = Integer(index)
          raise ArgumentError, "column index must be positive" unless value.positive?

          letters = +""
          while value.positive?
            value, remainder = (value - 1).divmod(26)
            letters.prepend((65 + remainder).chr)
          end
          letters.freeze
        end

        # @return [String] the column letters of this cell
        def column_name
          self.class.column_name(@column)
        end

        # @return [Hash] plain value representation
        def to_h
          {
            ref: @ref,
            row: @row,
            column: @column,
            type: @type,
            value: @value,
            formula: @formula,
            style: @style.to_h,
          }
        end

        # @param other [Object] another value
        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(Cell) && other.to_h == to_h
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, to_h].hash
        end
      end
    end
  end
end
