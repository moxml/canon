# frozen_string_literal: true

module Canon
  module Package
    # XLSX cell-level model and semantic diff (moxml/canon#535).
    #
    # {Xlsx.parse} opens an XLSX package through the package model
    # ({Canon::Package.open}) and builds a {Workbook}: ordered
    # worksheets with resolved shared strings, resolved cell styles,
    # cells (A1 references, canonical values, formulas) and formulas.
    # {Xlsx.diff} compares two workbooks by sheet name and cell
    # reference and returns a {DiffResult} of structured {Difference}
    # entries with stable sheet and cell paths.
    module Xlsx
      MAIN_NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
      REL_NS = "http://schemas.openxmlformats.org/officeDocument/2006/" \
               "relationships"
      PKG_REL_NS =
        "http://schemas.openxmlformats.org/package/2006/relationships"
      WORKBOOK_PATH = "xl/workbook.xml"
      WORKBOOK_RELS_PATH = "xl/_rels/workbook.xml.rels"
      SHARED_STRINGS_PATH = "xl/sharedStrings.xml"
      STYLES_PATH = "xl/styles.xml"

      autoload :Cell, "canon/package/xlsx/cell"
      autoload :DiffResult, "canon/package/xlsx/diff_result"
      autoload :Difference, "canon/package/xlsx/difference"
      autoload :Differ, "canon/package/xlsx/differ"
      autoload :Parser, "canon/package/xlsx/parser"
      autoload :Sheet, "canon/package/xlsx/sheet"
      autoload :Style, "canon/package/xlsx/style"
      autoload :Workbook, "canon/package/xlsx/workbook"

      module_function

      # Parse an XLSX workbook package into its cell-level model.
      #
      # @param input [String, Pathname, StringIO, IO] the workbook package
      # @param limits [Hash] package size limits passed to
      #   {Canon::Package.open}
      # @return [Workbook] the parsed workbook
      def parse(input, **limits)
        Parser.parse(Package.open(input, **limits))
      end

      # Parse an already opened package archive.
      #
      # @param archive [Canon::Package::Archive] the opened package
      # @return [Workbook] the parsed workbook
      def from_archive(archive)
        Parser.parse(archive)
      end

      # Cell-level semantic diff of two XLSX workbook packages.
      #
      # @param first [String, Pathname, StringIO, IO] the first workbook
      # @param second [String, Pathname, StringIO, IO] the second workbook
      # @param limits [Hash] package size limits passed to
      #   {Canon::Package.open}
      # @return [DiffResult] structured sheet/cell differences
      def diff(first, second, **limits)
        Differ.diff(parse(first, **limits), parse(second, **limits))
      end
    end
  end
end
