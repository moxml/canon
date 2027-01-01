# frozen_string_literal: true

module Canon
  class Cli
    # Versioned JSON report for `canon diff --output-format json`
    # (moxml/canon#453): the `diff-v1` document schema shared by the
    # single-file and `--recursive` modes. The schema itself ships as
    # `docs/schemas/diff-v1.schema.json`.
    module DiffJson
      SCHEMA_URL = "https://www.moxml.org/canon/schemas/diff-v1.schema.json"
      SCHEMA_VERSION = 1
      TOOL_NAME = "canon"

      module_function

      # The tool block emitted in every report.
      #
      # @return [Hash] { "name", "version" }
      def tool
        { "name" => TOOL_NAME, "version" => Canon::VERSION }
      end

      # The single-file diff report.
      #
      # @param result [Canon::Comparison::ComparisonResult] the comparison
      # @param file1 [String] left path
      # @param format1 [Symbol] right format
      # @param file2 [String] right path
      # @param format2 [Symbol] right format
      # @param algorithm [Symbol] the diff algorithm used
      # @return [Hash] the diff-v1 document
      def single(result:, file1:, format1:, file2:, format2:, algorithm:)
        {
          "schema" => SCHEMA_URL,
          "schema_version" => SCHEMA_VERSION,
          "tool" => tool,
          "mode" => "single",
          "left" => { "path" => file1, "format" => format1.to_s },
          "right" => { "path" => file2, "format" => format2.to_s },
          "algorithm" => algorithm.to_s,
          "equivalent" => result.equivalent?,
          "summary" => result.summary,
          "difference_count" => result.differences.size,
          "differences" => DiffDocument.entries(result).map { |e| json_entry(e) },
        }
      end

      # The recursive diff report.
      #
      # @param report [Hash] the report assembled by
      #   {Canon::Cli::RecursiveDiff}
      # @return [Hash] the diff-v1 document
      def recursive(report)
        {
          "schema" => SCHEMA_URL,
          "schema_version" => SCHEMA_VERSION,
          "tool" => tool,
          "mode" => "recursive",
          "left" => side(report[:left]),
          "right" => side(report[:right]),
          "equivalent" => report[:equivalent],
          "summary" => report[:summary].transform_keys(&:to_s),
          "files" => report[:files].map { |file| recursive_file(file) },
        }
      end

      # One side (tree) of a recursive report.
      #
      # @param side [Hash] :path, :tree_digest, :digest_algorithm, :file_count
      # @return [Hash] the JSON side object
      def side(side)
        {
          "path" => side[:path],
          "tree_digest" => side[:tree_digest],
          "digest_algorithm" => side[:digest_algorithm],
          "file_count" => side[:file_count],
        }
      end

      # One file entry of a recursive report.
      #
      # @param file [Hash] :path, :format, :status, :equivalent, :summary,
      #   :result
      # @return [Hash] the JSON file object
      def recursive_file(file)
        entries = if file[:result]
                    DiffDocument.entries(file[:result]).map { |e| json_entry(e) }
                  else
                    []
                  end
        {
          "path" => file[:path],
          "format" => file[:format],
          "status" => file[:status],
          "equivalent" => file[:equivalent],
          "summary" => file[:summary],
          "differences" => entries,
        }
      end

      # One normalised difference entry as JSON-native data.
      #
      # @param entry [Hash] a {Canon::Cli::DiffDocument} entry
      # @return [Hash] the JSON difference object
      def json_entry(entry)
        result = {
          "dimension" => entry[:dimension],
          "severity" => entry[:severity],
          "path" => entry[:path],
          "message" => entry[:message],
          "before" => entry[:before],
          "after" => entry[:after],
        }
        result["schema"] = entry[:schema].transform_keys(&:to_s) if entry[:schema]
        result
      end
    end
  end
end
