# frozen_string_literal: true

module Canon
  module Package
    module Xlsx
      # Parsed XLSX workbook model: ordered sheets, shared-string table
      # and style table.
      class Workbook
        # @return [Array<Sheet>] worksheets in workbook order
        attr_reader :sheets

        # @return [Array<String>] the `xl/sharedStrings.xml` table
        attr_reader :shared_strings

        # @return [Array<Style>] the `cellXfs` style table
        attr_reader :styles

        def initialize(sheets: [], shared_strings: [], styles: [])
          @sheets = Array(sheets).freeze
          @shared_strings = Array(shared_strings)
            .map { |string| string.to_s.freeze }.freeze
          @styles = Array(styles).freeze
          @by_name = @sheets.to_h { |sheet| [sheet.name, sheet] }.freeze
          freeze
        end

        # Look up a sheet by name.
        #
        # @param name [String] the sheet name
        # @return [Sheet, nil] the sheet or nil
        def sheet(name)
          @by_name[name.to_s]
        end

        # @return [Array<String>] sheet names in workbook order
        def sheet_names
          @sheets.map(&:name)
        end

        # Cell-level semantic diff of this workbook against another.
        #
        # @param other [Workbook] the workbook to compare
        # @return [DiffResult] structured sheet/cell differences
        def diff(other)
          Differ.diff(self, other)
        end

        # @return [Hash] plain value representation
        def to_h
          {
            sheets: @sheets.map(&:to_h),
            shared_strings: @shared_strings.dup,
            styles: @styles.map(&:to_h),
          }
        end

        # @param other [Object] another value
        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(Workbook) && other.to_h == to_h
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
