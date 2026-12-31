# frozen_string_literal: true

module Canon
  module Redline
    # Structured redline report for a pair of documents.
    #
    # A report combines three views of the same change:
    #
    # * {#entries} - structure-aware change entries built from the
    #   comparison's differences (element paths for XML/HTML, RFC 6901
    #   JSON Pointers for JSON/YAML) with word-level marks attached;
    # * {#moves} - moved-block entries from semantic tree-diff MOVE
    #   operations;
    # * {#rows} - the aligned line-level diff of the raw documents
    #   ({LineDiff}).
    #
    # The report is deterministic: identical inputs produce identical
    # {#summary}, {#to_h}, and {#to_html} output. No timestamps or random
    # identifiers are generated.
    #
    # @example
    #   result = Canon::Comparison.equivalent?(xml1, xml2, verbose: true)
    #   report = Canon::Redline::Report.new(
    #     before: xml1, after: xml2, format: :xml,
    #     comparison_result: result
    #   )
    #   File.write("report.html", report.to_html(view: :side_by_side))
    class Report
      attr_reader :before, :after, :format, :comparison_result, :show_diffs,
                  :view, :title

      # @param before [String] the before document text
      # @param after [String] the after document text
      # @param format [Symbol, nil] document format (:xml, :html, :json,
      #   :yaml); detected from the comparison result or +before+ when nil
      # @param comparison_result [Canon::Comparison::ComparisonResult, nil]
      #   verbose comparison result supplying the structured differences
      # @param show_diffs [Symbol, String] :all, :normative, or :informative
      # @param view [Symbol, String] :unified, :side_by_side, or :both
      # @param title [String, nil] report title
      def initialize(before:, after:, format: nil, comparison_result: nil,
                     show_diffs: :all, view: :unified, title: nil)
        @before = before.to_s
        @after = after.to_s
        @comparison_result = comparison_result
        @format = resolve_format(format, comparison_result)
        @show_diffs = normalize_show_diffs(show_diffs)
        @view = normalize_view(view)
        @title = title
      end

      # @return [Array] the comparison's differences
      def differences
        return [] unless @comparison_result

        @comparison_result.differences
      end

      # Structure-aware change entries, filtered by +show_diffs+.
      #
      # @return [Array<ChangeEntry>] displayed entries
      def entries
        @entries ||= apply_show_filter(structure_entries)
      end

      # Moved-block entries, filtered by +show_diffs+.
      #
      # @return [Array<ChangeEntry>] displayed moved-block entries
      def moves
        @moves ||= apply_show_filter(all_moves)
      end

      # Aligned line-diff rows for the raw documents.
      #
      # @return [Array<LineDiff::Row>] rows in document order
      def rows
        @rows ||= LineDiff.rows(@before, @after)
      end

      # @return [Boolean] true when the comparison found no normative
      #   differences (or, without a comparison result, when the document
      #   text is unchanged)
      def equivalent?
        if @comparison_result
          @comparison_result.equivalent?
        else
          rows.none?(&:changed?)
        end
      end

      # Counts and dimensions over the displayed entries and moves.
      #
      # @return [Hash] summary counts, dimension histogram, and row stats
      def summary
        displayed = entries + moves
        dimensions = Hash.new(0)
        displayed.each do |entry|
          dimensions[entry.dimension] += 1 if entry.dimension
        end
        sorted_dimensions = dimensions.keys.sort.to_h do |name|
          [name, dimensions[name]]
        end

        {
          changes: displayed.length,
          normative: displayed.count(&:normative?),
          informative: displayed.count(&:informative?),
          formatting: displayed.count(&:formatting?),
          dimensions: sorted_dimensions,
          rows: rows.length,
          added_rows: rows.count(&:insert?),
          removed_rows: rows.count(&:delete?),
          changed_rows: rows.count(&:change?),
        }
      end

      # @return [String] uppercased format name (e.g. "XML")
      def format_name
        @format.to_s.upcase
      end

      # @return [String, nil] comparison algorithm name ("dom"/"semantic")
      def algorithm_name
        return nil unless @comparison_result

        @comparison_result.algorithm.to_s
      end

      # Render the report as a self-contained HTML document.
      #
      # @param view [Symbol, String, nil] view override
      # @param title [String, nil] title override
      # @return [String] the HTML document
      def to_html(view: @view, title: @title)
        HtmlRenderer.new(self).render(view: view, title: title)
      end

      # @return [Hash] deterministic structured representation
      def to_h
        {
          format: @format,
          algorithm: algorithm_name,
          equivalent: equivalent?,
          title: @title,
          view: @view,
          show_diffs: @show_diffs,
          summary: summary,
          entries: entries.map(&:to_h),
          moves: moves.map(&:to_h),
          rows: rows.map(&:to_h),
        }
      end

      # @return [String] inspect representation
      def inspect
        "#<#{self.class.name} format=#{@format.inspect} " \
          "changes=#{summary[:changes]} rows=#{rows.length}>"
      end

      private

      def structure_entries
        @structure_entries ||= differences.each_with_object([]) do |diff, list|
          entry = build_entry(diff)
          list << entry if entry
        end
      end

      def build_entry(diff)
        if diff.is_a?(Canon::Diff::DiffNode)
          ChangeEntry.from_diff_node(diff, format: @format)
        elsif diff.is_a?(Hash)
          ChangeEntry.from_legacy(diff)
        end
      end

      def all_moves
        @all_moves ||= operations.each_with_object([]) do |operation, list|
          next unless operation.is_a?(Canon::TreeDiff::Operations::Operation)
          next unless operation.type == :move

          list << ChangeEntry.from_operation(operation)
        end
      end

      def operations
        return [] unless @comparison_result

        @comparison_result.operations
      end

      def apply_show_filter(entries)
        case @show_diffs
        when :normative
          entries.select(&:normative?)
        when :informative
          entries.reject(&:normative?)
        else
          entries
        end
      end

      def resolve_format(format, comparison_result)
        resolved = if format
                     format.to_sym
                   elsif comparison_result&.format
                     comparison_result.format.to_sym
                   else
                     detect_format
                   end
        %i[html4 html5].include?(resolved) ? :html : resolved
      end

      def detect_format
        detected = Canon::Comparison::FormatDetector.detect(@before)
        detected == :string ? :xml : detected
      end

      def normalize_show_diffs(value)
        value = :all if value.nil?
        symbol = value.to_sym
        unless Redline::SHOW_DIFFS_MODES.include?(symbol)
          raise ArgumentError, "Unknown show_diffs mode: #{value.inspect}"
        end

        symbol
      end

      def normalize_view(value)
        symbol = value.to_sym
        unless Redline::VIEWS.include?(symbol)
          raise ArgumentError, "Unknown redline view: #{value.inspect}"
        end

        symbol
      end
    end
  end
end
