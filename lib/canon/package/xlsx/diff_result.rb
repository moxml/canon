# frozen_string_literal: true

module Canon
  module Package
    module Xlsx
      # Structured result of a cell-level XLSX workbook diff.
      class DiffResult
        # @return [Array<Difference>] the ordered differences
        attr_reader :differences

        def initialize(differences: [])
          @differences = Array(differences).freeze
          freeze
        end

        # @return [Boolean] true when no differences were found
        def equivalent?
          @differences.empty?
        end

        # Differences grouped by sheet name, preserving order.
        #
        # @return [Hash{String => Array<Difference>}]
        def by_sheet
          @differences.group_by(&:sheet)
        end

        # @return [Array<Difference>] sheet-scope differences
        def sheet_differences
          @differences.select { |difference| difference.scope == :sheet }
        end

        # @return [Array<Difference>] cell-scope differences
        def cell_differences
          @differences.select { |difference| difference.scope == :cell }
        end

        # @return [Array<String>] names of added sheets
        def sheets_added
          sheet_names(:added)
        end

        # @return [Array<String>] names of removed sheets
        def sheets_removed
          sheet_names(:removed)
        end

        # @return [Array<String>] names of sheets with state changes
        def sheets_changed
          sheet_names(:changed)
        end

        # @return [Array<String>] `Sheet!A1` paths of added cells
        def cells_added
          cell_paths(:added)
        end

        # @return [Array<String>] `Sheet!A1` paths of removed cells
        def cells_removed
          cell_paths(:removed)
        end

        # @return [Array<String>] `Sheet!A1` paths of cells with changed
        #   fields (each cell listed once)
        def cells_changed
          @differences
            .select do |difference|
              difference.scope == :cell && difference.kind == :changed
            end
            .map { |difference| "#{difference.sheet}!#{difference.cell}" }
            .uniq
        end

        # @return [Hash] deterministic count summary
        def summary
          {
            sheets_added: sheets_added.length,
            sheets_removed: sheets_removed.length,
            sheets_changed: sheets_changed.length,
            cells_added: cells_added.length,
            cells_removed: cells_removed.length,
            cells_changed: cells_changed.length,
            differences: @differences.length,
          }
        end

        # @return [Hash] plain value representation
        def to_h
          {
            equivalent: equivalent?,
            summary: summary,
            differences: @differences.map(&:to_h),
          }
        end

        # @param other [Object] another value
        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(DiffResult) && other.differences == @differences
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, @differences].hash
        end

        private

        def sheet_names(kind)
          difference_list(:sheet, kind).map(&:sheet)
        end

        def cell_paths(kind)
          difference_list(:cell, kind)
            .map { |difference| "#{difference.sheet}!#{difference.cell}" }
        end

        def difference_list(scope, kind)
          @differences.select do |difference|
            difference.scope == scope && difference.kind == kind
          end
        end
      end
    end
  end
end
