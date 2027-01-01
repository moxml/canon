# frozen_string_literal: true

module Canon
  module Package
    module Xlsx
      # One structured difference from an XLSX workbook comparison.
      #
      # Paths are stable:
      #
      # * sheet-level entries use the sheet name (`Sheet1`), or
      #   `Sheet1/state` for a sheet state change;
      # * cell additions/removals use `Sheet1!A1`;
      # * cell field changes use `Sheet1!A1/value`, `/formula`,
      #   `/style` or `/type`.
      class Difference
        KINDS = %i[added removed changed].freeze
        SCOPES = %i[sheet cell].freeze

        # @return [String] the stable report path
        attr_reader :path

        # @return [Symbol] `:added`, `:removed` or `:changed`
        attr_reader :kind

        # @return [Symbol] `:sheet` or `:cell`
        attr_reader :scope

        # @return [String] the sheet name
        attr_reader :sheet

        # @return [String, nil] the A1 cell reference for cell entries
        attr_reader :cell

        # @return [Symbol, nil] the changed field (`:value`, `:formula`,
        #   `:style`, `:type` or `:state`)
        attr_reader :field

        # @return [Object, nil] the value before the change
        attr_reader :before

        # @return [Object, nil] the value after the change
        attr_reader :after

        # rubocop:disable-next Metrics/ParameterLists
        def initialize(path:, kind:, scope:, sheet:, cell: nil, field: nil,
                       before: nil, after: nil)
          unless KINDS.include?(kind)
            raise ArgumentError, "Unknown difference kind: #{kind.inspect}"
          end
          unless SCOPES.include?(scope)
            raise ArgumentError, "Unknown difference scope: #{scope.inspect}"
          end
          if scope == :cell && (cell.nil? || cell.to_s.empty?)
            raise ArgumentError, "cell difference requires a cell reference"
          end

          @path = path.to_s.freeze
          @kind = kind
          @scope = scope
          @sheet = sheet.to_s.freeze
          @cell = cell.nil? ? nil : cell.to_s.freeze
          @field = field
          @before = before
          @after = after
          freeze
        end

        # @return [Hash] plain value representation
        def to_h
          {
            path: @path,
            kind: @kind,
            scope: @scope,
            sheet: @sheet,
            cell: @cell,
            field: @field,
            before: @before,
            after: @after,
          }
        end

        # @param other [Object] another value
        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(Difference) && other.to_h == to_h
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
