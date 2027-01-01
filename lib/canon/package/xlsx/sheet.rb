# frozen_string_literal: true

module Canon
  module Package
    module Xlsx
      # One worksheet of an XLSX workbook: its name, visibility state,
      # part path and cells ordered by row and column.
      class Sheet
        # @return [String] the sheet name
        attr_reader :name

        # @return [String] `visible`, `hidden` or `veryHidden`
        attr_reader :state

        # @return [String] the worksheet part path inside the package
        attr_reader :path

        # @return [Array<Cell>] cells ordered by row then column
        attr_reader :cells

        def initialize(name:, state:, path:, cells: [])
          @name = name.to_s.freeze
          @state = state.to_s.freeze
          @path = path.to_s.freeze
          @cells = Array(cells).sort_by { |cell| [cell.row, cell.column] }
            .freeze
          @by_ref = @cells.to_h { |cell| [cell.ref, cell] }.freeze
          freeze
        end

        # Look up a cell by A1 reference.
        #
        # @param ref [String] the A1 reference
        # @return [Cell, nil] the cell or nil
        def cell(ref)
          @by_ref[ref.to_s.upcase]
        end

        # @return [Integer] number of cells in the sheet
        def cell_count
          @cells.length
        end

        # @return [Hash] compact sheet summary used for sheet-level diffs
        def summary
          {
            name: @name,
            state: @state,
            path: @path,
            cell_count: @cells.length,
          }
        end

        # @return [Hash] plain value representation
        def to_h
          {
            name: @name,
            state: @state,
            path: @path,
            cells: @cells.map(&:to_h),
          }
        end

        # @param other [Object] another value
        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(Sheet) && other.to_h == to_h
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
