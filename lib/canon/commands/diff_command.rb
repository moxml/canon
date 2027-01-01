# frozen_string_literal: true

require "yaml"

module Canon
  module Commands
    # Command for semantic diffing of two files
    class DiffCommand
      include Canon::Cli::Failure

      OUTPUT_FORMATS = %w[
        text json unified sarif rdf-patch sparql-update
      ].freeze

      def initialize(options = {})
        @options = options
      end

      # rubocop:disable Metrics/MethodLength
      # rubocop:disable-next Metrics/AbcSize
      def run(file1, file2)
        return Canon::Cli::RecursiveDiff.new(@options).run(file1, file2) if @options[:recursive]

        validate_output_format!
        validate_report_options

        # Detect formats (Thor delivers option values as strings)
        format1 = (@options[:format1] || @options[:format] ||
          detect_format(file1)).to_sym
        format2 = (@options[:format2] || @options[:format] ||
          detect_format(file2)).to_sym

        # Check file sizes before reading
        check_file_size(file1, format1)
        check_file_size(file2, format2)

        # Read raw content for potential by-line diff
        content1 = File.read(file1, encoding: "utf-8")
        content2 = File.read(file2, encoding: "utf-8")

        if rdf_output_format?
          return run_rdf_output(content1, content2, format1, format2)
        end

        # Build comparison inputs and options. Schema-aware comparison
        # consumes the typed instance model: keep the original document
        # text and format (JSON/YAML/TOML/XML) rather than converting
        # structured inputs to JSON text.
        comp_opts = build_comparison_options
        if comp_opts[:schema] && format1 == format2
          input1 = content1
          input2 = content2
          comp_opts[:format] = format1
        else
          input1, input2, hint = Canon::Cli::DocumentFormat.comparison_inputs(
            content1, format1, content2, format2
          )
          comp_opts[:format] = hint if hint
        end

        # Perform semantic comparison
        result = Canon::Comparison.equivalent?(input1, input2, comp_opts)

        # Self-contained HTML redline report mode
        if report_requested?
          return run_redline_report(content1, content2, format1, result)
        end

        # Emit the result in the requested output format
        emit(result, content1, content2, format1, format2, file1, file2)

        exit exit_status(result)
      rescue Errno::ENOENT => e
        error!(e.message)
      rescue ::Yeptris::JSON::ParseError => e
        error!("Error parsing JSON: #{e.message}")
      rescue Psych::SyntaxError => e
        error!("Error parsing YAML: #{e.message}")
      rescue Canon::Error => e
        error!(e.message)
      rescue StandardError => e
        error!("Processing files: #{e.message}")
      end
      # rubocop:enable Metrics/MethodLength

      private

      # Abort when report-only options are given without --report.
      def validate_report_options
        return if @options[:report]

        if @options[:output]
          abort "Error: --output requires --report (redline or html)"
        end
        return unless @options[:side_by_side]

        abort "Error: --side-by-side requires --report (redline or html)"
      end

      # Whether the run should emit a redline HTML report.
      #
      # @return [Boolean] true when --report is set
      def report_requested?
        value = @options[:report]
        return false if value.nil? || value == false

        unless Canon::Redline::REPORT_FORMATS.include?(value.to_s)
          abort "Error: Unknown report format '#{value}'. " \
                "Use redline or html"
        end
        true
      end

      # Build and emit the self-contained HTML redline report.
      #
      # @param content1 [String] raw content of the first file
      # @param content2 [String] raw content of the second file
      # @param format [Symbol] document format
      # @param result [Canon::Comparison::ComparisonResult] comparison result
      def run_redline_report(content1, content2, format, result)
        comparison = report_comparison_result(content1, content2, format,
                                              result)
        view = @options[:side_by_side] ? :side_by_side : :unified
        report = Canon::Redline::Report.new(
          before: content1,
          after: content2,
          format: format,
          comparison_result: comparison,
          show_diffs: @options[:show_diffs]&.to_sym || :all,
          view: view,
        )
        html = report.to_html

        if @options[:output]
          File.write(@options[:output], html)
        else
          print html
        end

        exit exit_status(comparison)
      end

      # Build the comparison result for the redline report.
      #
      # JSON/YAML files are compared as parsed objects by the CLI, which
      # can produce a legacy differences array instead of a
      # ComparisonResult. Re-compare the raw strings with the same options
      # so the report always has structured differences and format.
      #
      # @param content1 [String] raw content of the first file
      # @param content2 [String] raw content of the second file
      # @param format [Symbol] document format
      # @param result [Object] comparison result from the CLI comparison
      # @return [Canon::Comparison::ComparisonResult] verbose result
      def report_comparison_result(content1, content2, format, result)
        return result if result.is_a?(Canon::Comparison::ComparisonResult)

        options = build_comparison_options.merge(format: format)
        Canon::Comparison.equivalent?(content1, content2, options)
      end

      # Emit the comparison result in the requested output format.
      #
      # @param result [Canon::Comparison::ComparisonResult] the comparison
      # @param content1 [String] raw first document
      # @param content2 [String] raw second document
      # @param format1 [Symbol] first document format
      # @param format2 [Symbol] second document format
      # @param file1 [String] first path
      # @param file2 [String] second path
      # rubocop:disable Metrics/ParameterLists
      def emit(result, content1, content2, format1, format2, file1, file2)
        case output_format
        when "text"
          emit_text(result, content1, content2, format1)
        when "json"
          puts render_json(result, format1, format2, file1, file2)
        when "unified"
          emit_unified(result, content1, content2, format1, format2, file1, file2)
        when "sarif"
          puts render_sarif(result, file2)
        end
      end
      # rubocop:enable Metrics/ParameterLists

      # The human-readable text diff (the default output format).
      def emit_text(result, content1, content2, format1)
        # Determine diff mode
        mode = determine_mode(format1)

        # Prepare formatted content for by-line mode
        formatted1, formatted2 = prepare_formatted_content(
          content1, content2, format1, mode
        )

        # Format and output results
        formatter = Canon::DiffFormatter.new(
          use_color: resolve_color_option,
          mode: mode,
          context_lines: @options.fetch(:context_lines, 3),
          diff_grouping_lines: @options[:diff_grouping_lines],
          show_diffs: @options[:show_diffs]&.to_sym || :all,
          show_raw_inputs: @options[:show_raw_inputs] || false,
          show_preprocessed_inputs: @options[:show_preprocessed_inputs] || false,
          show_preprocessed_expected: @options[:show_preprocessed_expected] || false,
          show_preprocessed_received: @options[:show_preprocessed_received] || false,
          show_prettyprint_inputs: @options[:show_prettyprint_inputs] || false,
          show_prettyprint_expected: @options[:show_prettyprint_expected] || false,
          show_prettyprint_received: @options[:show_prettyprint_received] || false,
          show_line_numbered_inputs: @options[:show_line_numbered_inputs] || false,
        )

        # Show configuration in verbose mode using shared DebugOutput
        if @options[:verbose]
          config_output = Canon::DiffFormatter::DebugOutput.verbose_tables_only(
            result,
            {
              use_color: resolve_color_option,
              mode: mode,
              context_lines: @options.fetch(:context_lines, 3),
              diff_grouping_lines: @options[:diff_grouping_lines],
              show_diffs: @options[:show_diffs]&.to_sym || :all,
              verbose_diff: true, # Enable verbose table output
            },
          )
          puts config_output unless config_output.empty?
        end

        # Always show diff when files are not equivalent
        # result is always a ComparisonResult object when verbose: true
        output = formatter.format(
          result,
          format1,
          doc1: formatted1,
          doc2: formatted2,
        )
        puts output
      end

      # The versioned JSON report (diff-v1 schema).
      def render_json(result, format1, format2, file1, file2)
        Canon::JsonParsing.pretty_generate(
          Canon::Cli::DiffJson.single(
            result: result,
            file1: file1, format1: format1,
            file2: file2, format2: format2,
            algorithm: determine_algorithm
          ),
        )
      end

      # The unified diff of the pretty-printed renderings; nothing is
      # printed for equivalent documents.
      # rubocop:disable Metrics/ParameterLists
      def emit_unified(result, content1, content2, format1, format2,
                       file1, file2)
        return if result.equivalent?

        old_text = render_for_unified(content1, format1)
        new_text = render_for_unified(content2, format2)
        print Canon::Cli::UnifiedDiff.render(
          old_text, new_text,
          old_label: file1, new_label: file2,
          context: @options.fetch(:context_lines, 3)
        )
      end
      # rubocop:enable Metrics/ParameterLists

      def render_for_unified(content, format)
        Canon::Cli::DocumentFormat.render(
          content, format, indent: 2
        )
      end

      # The SARIF 2.1.0 log for the comparison result.
      def render_sarif(result, file2)
        findings = Canon::Cli::SarifReport.findings_for(result, uri: file2)
        Canon::Cli::SarifReport.new(findings).render
      end

      def output_format
        (@options[:output_format] || "text").to_s
      end

      def validate_output_format!
        return if OUTPUT_FORMATS.include?(output_format)

        error!("Unknown output format '#{output_format}'. " \
               "Use text, json, unified, sarif, rdf-patch or " \
               "sparql-update")
      end

      # Whether the requested output format emits an RDF change format
      # over N-Quads datasets.
      def rdf_output_format?
        %w[rdf-patch sparql-update].include?(output_format)
      end

      # Emits RDF Patch or SPARQL Update for two N-Quads datasets and
      # exits with the difference status (0 equivalent, 1 differences).
      def run_rdf_output(content1, content2, format1, format2)
        unless format1 == :nquads && format2 == :nquads
          error!("RDF Patch and SPARQL Update output require N-Quads " \
                 "inputs (.nq/.nquads files or --format nquads)")
        end

        text = if output_format == "rdf-patch"
                 Canon::Rdfc::Patch.rdf_patch(content1, content2)
               else
                 Canon::Rdfc::Patch.sparql_update(content1, content2)
               end
        print text unless text.empty?
        exit(rdf_exit_status(content1, content2))
      end

      def rdf_exit_status(content1, content2)
        return Canon::Cli::ExitCodes::SUCCESS if
          Canon::Rdfc.equivalent?(content1, content2)
        return Canon::Cli::ExitCodes::SUCCESS unless exit_code_enabled?

        Canon::Cli::ExitCodes::DIFFERENCES
      end

      # The process exit status for the comparison result: 0 equivalent,
      # 1 differences (unless --no-exit-code).
      def exit_status(result)
        return Canon::Cli::ExitCodes::SUCCESS if result.equivalent?
        return Canon::Cli::ExitCodes::SUCCESS unless exit_code_enabled?

        Canon::Cli::ExitCodes::DIFFERENCES
      end

      def exit_code_enabled?
        @options[:exit_code].nil? || @options[:exit_code]
      end

      # Build comparison options from CLI options
      def build_comparison_options
        Canon::Cli::ComparisonOptions.build(@options)
      end

      # Determine diff mode based on format and options
      def determine_mode(format)
        # Check for explicit --diff-mode flag (new approach)
        if @options[:diff_mode]
          return @options[:diff_mode].to_sym
        end

        # Backward compatibility: check --by-line flag (deprecated)
        if @options[:by_line]
          warn "WARNING: --by-line is deprecated. Use --diff-mode by_line instead."
          return :by_line
        end

        # Format-specific defaults
        case format
        when :html
          :by_line
        else
          :by_object
        end
      end

      # Determine diff algorithm based on options
      def determine_algorithm
        Canon::Cli::ComparisonOptions.algorithm(@options)
      end

      # Prepare formatted content for by-line diff
      def prepare_formatted_content(content1, content2, format, mode)
        return [content1, content2] unless mode == :by_line

        case format
        when :xml, :html
          [render_display(content1, format), render_display(content2, format)]
        else
          [content1, content2]
        end
      end

      def render_display(content, format)
        Canon::Cli::DocumentFormat.render(content, format, indent: 2)
      end

      # Detect format from file extension
      def detect_format(filename)
        ext = File.extname(filename).downcase
        case ext
        when ".xml"
          :xml
        when ".html", ".htm"
          :html
        when ".json"
          :json
        when ".yaml", ".yml"
          :yaml
        when ".toml"
          :toml
        when ".nq", ".nquads", ".nt"
          :nquads
        else
          error!("Cannot detect format from extension '#{ext}'. " \
                 "Please specify --format (xml, html, json, yaml, toml, or " \
                 "nquads)")
        end
      end

      # Check if file size exceeds configured limit
      #
      # @param filename [String] Path to file
      # @param format [Symbol] File format
      # @raise [Canon::SizeLimitExceededError] if file exceeds limit
      def check_file_size(filename, format)
        Canon::Cli::DocumentFormat.check_size!(filename, format)
      end

      # Resolve color option with auto-detection
      #
      # Returns the user's explicit choice if provided, otherwise
      # auto-detects terminal color support.
      #
      # @return [Boolean] true if colors should be used
      def resolve_color_option
        return @options[:color] unless @options[:color].nil?

        # Auto-detect when no explicit choice was made
        ColorDetector.supports_color?
      end
    end
  end
end
