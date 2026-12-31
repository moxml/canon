# frozen_string_literal: true

module Canon
  class Cli
    # `canon diff --recursive DIR1 DIR2` (moxml/canon#453): walks both
    # directory trees with the {Canon::FileTree} policy (same walk,
    # sorting and `--ignore` globs as `canon digest --tree`), compares
    # the paired relative paths, and reports per-file equivalence plus
    # each tree's canonical digest.
    #
    # Pairing rules:
    # * A path present in both trees is compared with the same options
    #   as single-file `canon diff` (`--match-profile`, match
    #   dimensions, `--diff-algorithm`); a file with an unknown extension
    #   compares as raw bytes.
    # * A path present in only one tree is reported `only_in_left`
    #   (DIR1 only) or `only_in_right` (DIR2 only) — a difference, not
    #   an error.
    # * A parse or size error aborts with the error exit status (2),
    #   naming the file.
    #
    # Output formats (`--output-format`):
    # * `text` (default) — one status line per file, a summary line and
    #   the two tree digests
    # * `json` — the diff-v1 schema, recursive mode ({Canon::Cli::DiffJson})
    # * `unified` — concatenated per-file unified diffs ({Canon::Cli::UnifiedDiff})
    # * `sarif` — SARIF 2.1.0 ({Canon::Cli::SarifReport}), one result per
    #   difference
    #
    # Exit status: 0 when every paired file is equivalent and both trees
    # hold the same relative paths; 1 when any file differs or is
    # missing on one side (unless `--no-exit-code`); 2 on error.
    class RecursiveDiff
      include Canon::Cli::Failure

      STATUS_EQUIVALENT = "equivalent"
      STATUS_DIFFERENT = "different"
      STATUS_ONLY_LEFT = "only_in_left"
      STATUS_ONLY_RIGHT = "only_in_right"

      STATUS_LABELS = {
        STATUS_EQUIVALENT => "equivalent",
        STATUS_DIFFERENT => "different",
        STATUS_ONLY_LEFT => "only-in-left",
        STATUS_ONLY_RIGHT => "only-in-right",
      }.freeze

      OUTPUT_FORMATS = %w[text json unified sarif].freeze

      def initialize(options = {})
        @options = options
      end

      def run(dir1, dir2)
        validate_options!
        files = compare_trees(dir1, dir2)
        report = build_report(dir1, dir2, files)
        emit(report, dir1, dir2)
        exit exit_status(report)
      rescue Errno::ENOENT => e
        error!(e.message)
      rescue Canon::Error => e
        error!(e.message)
      end

      private

      def validate_options!
        if @options[:format1] || @options[:format2]
          error!("--format1/--format2 cannot be used with --recursive; " \
                 "use --format")
        end
        return if OUTPUT_FORMATS.include?(output_format)

        error!("Unknown output format '#{output_format}'. " \
               "Use text, json, unified or sarif")
      end

      def compare_trees(dir1, dir2)
        left = Canon::FileTree.entries(dir1, ignore: ignore_patterns)
        right = Canon::FileTree.entries(dir2, ignore: ignore_patterns)
        left_by_path = left.to_h { |entry| [entry[:path], entry] }
        right_by_path = right.to_h { |entry| [entry[:path], entry] }
        paths = (left_by_path.keys | right_by_path.keys).sort_by(&:b)
        paths.map do |path|
          compare_path(path, left_by_path[path], right_by_path[path])
        end
      end

      def compare_path(path, left, right)
        if left && right
          compare_pair(path, left, right)
        elsif left
          file_entry(path, format_label(path), STATUS_ONLY_LEFT,
                     left_absolute: left[:absolute])
        else
          file_entry(path, format_label(path), STATUS_ONLY_RIGHT,
                     right_absolute: right[:absolute])
        end
      end

      def compare_pair(path, left, right)
        format = format_for(path)
        return raw_pair_entry(path, left, right) unless format

        compare_format_pair(path, format, left, right)
      rescue ::Yeptris::JSON::ParseError => e
        error!("Error parsing JSON in #{path}: #{e.message}")
      rescue Psych::SyntaxError => e
        error!("Error parsing YAML in #{path}: #{e.message}")
      rescue Canon::Error => e
        error!("#{path}: #{e.message}")
      end

      def raw_pair_entry(path, left, right)
        same = File.binread(left[:absolute]) == File.binread(right[:absolute])
        file_entry(
          path, "raw",
          same ? STATUS_EQUIVALENT : STATUS_DIFFERENT,
          summary: same ? nil : "Raw bytes differ",
          left_absolute: left[:absolute], right_absolute: right[:absolute]
        )
      end

      def compare_format_pair(path, format, left, right)
        check_size(left[:absolute], format)
        check_size(right[:absolute], format)
        content1 = read_content(left[:absolute])
        content2 = read_content(right[:absolute])
        input1, input2, hint = Canon::Cli::DocumentFormat.comparison_inputs(
          content1, format, content2, format
        )
        opts = Canon::Cli::ComparisonOptions.build(@options)
        opts[:format] = hint if hint
        result = Canon::Comparison.equivalent?(input1, input2, opts)
        file_entry(
          path, format,
          result.equivalent? ? STATUS_EQUIVALENT : STATUS_DIFFERENT,
          summary: result.equivalent? ? nil : result.summary,
          result: result,
          left_absolute: left[:absolute], right_absolute: right[:absolute]
        )
      end

      def check_size(path, format)
        Canon::Cli::DocumentFormat.check_size!(path, format)
      end

      def read_content(path)
        File.read(path, encoding: "utf-8")
      end

      # rubocop:disable-next Metrics/ParameterLists
      def file_entry(path, format, status, equivalent: nil, summary: nil,
                     result: nil, left_absolute: nil, right_absolute: nil)
        {
          path: path,
          format: format.to_s,
          status: status,
          equivalent: equivalent.nil? ? status == STATUS_EQUIVALENT : equivalent,
          summary: summary,
          result: result,
          left_absolute: left_absolute,
          right_absolute: right_absolute,
        }
      end

      def format_for(path)
        forced_format || Canon::FileTree.extension_format(path)
      end

      def format_label(path)
        format_for(path) || :raw
      end

      def forced_format
        @options[:format]&.to_sym
      end

      def build_report(dir1, dir2, files)
        summary = {
          compared: files.count { |file| paired?(file[:status]) },
          equivalent: files.count { |file| file[:status] == STATUS_EQUIVALENT },
          different: files.count { |file| file[:status] == STATUS_DIFFERENT },
          only_in_left: files.count { |file| file[:status] == STATUS_ONLY_LEFT },
          only_in_right: files.count { |file| file[:status] == STATUS_ONLY_RIGHT },
        }
        {
          left: tree_side(dir1),
          right: tree_side(dir2),
          equivalent: summary[:different].zero? &&
            summary[:only_in_left].zero? &&
            summary[:only_in_right].zero?,
          summary: summary,
          files: files,
        }
      end

      def paired?(status)
        [STATUS_EQUIVALENT, STATUS_DIFFERENT].include?(status)
      end

      def tree_side(dir)
        manifest = Canon::Digest.digest_tree(
          dir,
          format: forced_format || :auto,
          ignore: ignore_patterns,
          manifest: true,
        )
        {
          path: dir,
          tree_digest: manifest[:digest],
          digest_algorithm: manifest[:algorithm],
          file_count: manifest[:files].size,
        }
      end

      def emit(report, dir1, dir2)
        case output_format
        when "text" then puts render_text(report)
        when "json" then puts render_json(report)
        when "unified" then print render_unified(report, dir1, dir2)
        when "sarif" then puts render_sarif(report, dir1, dir2)
        end
      end

      def render_json(report)
        Canon::JsonParsing.pretty_generate(Canon::Cli::DiffJson.recursive(report))
      end

      def render_sarif(report, dir1, dir2)
        findings = sarif_findings(report, dir1, dir2)
        Canon::Cli::SarifReport.new(
          findings, properties: sarif_properties(report)
        ).render
      end

      def render_text(report)
        lines = report[:files].map do |file|
          format("%<status>-13s %<path>s",
                 status: STATUS_LABELS.fetch(file[:status]), path: file[:path])
        end
        lines << summary_line(report[:summary])
        lines << "tree digest left  (#{report[:left][:path]}): " \
                 "#{report[:left][:tree_digest]}"
        lines << "tree digest right (#{report[:right][:path]}): " \
                 "#{report[:right][:tree_digest]}"
        lines.join("\n")
      end

      def summary_line(summary)
        "files: #{summary[:compared]} compared " \
          "(#{summary[:equivalent]} equivalent, " \
          "#{summary[:different]} different), " \
          "#{summary[:only_in_left]} only in left, " \
          "#{summary[:only_in_right]} only in right"
      end

      def render_unified(report, dir1, dir2)
        output = +""
        report[:files].each do |file|
          next if file[:status] == STATUS_EQUIVALENT

          output << unified_file(file, dir1, dir2)
        end
        output
      end

      def unified_file(file, dir1, dir2)
        path = file[:path]
        left_label = File.join(dir1, path)
        right_label = File.join(dir2, path)
        case file[:status]
        when STATUS_DIFFERENT
          Canon::Cli::UnifiedDiff.render(
            rendered_file(file[:left_absolute], file[:format]),
            rendered_file(file[:right_absolute], file[:format]),
            old_label: left_label, new_label: right_label,
            context: context_lines
          )
        when STATUS_ONLY_LEFT
          Canon::Cli::UnifiedDiff.render(
            rendered_file(file[:left_absolute], file[:format]), "",
            old_label: left_label, new_label: "/dev/null",
            context: context_lines
          )
        when STATUS_ONLY_RIGHT
          Canon::Cli::UnifiedDiff.render(
            "", rendered_file(file[:right_absolute], file[:format]),
            old_label: "/dev/null", new_label: right_label,
            context: context_lines
          )
        end
      end

      def rendered_file(absolute, format_label)
        content = read_content(absolute)
        return scrub(content) if format_label == "raw"

        Canon::Cli::DocumentFormat.render(
          content, format_label.to_sym, indent: 2
        )
      end

      def scrub(content)
        content.valid_encoding? ? content : content.scrub("?")
      end

      def context_lines
        value = @options[:context_lines]
        return Canon::Cli::UnifiedDiff::DEFAULT_CONTEXT if value.nil?

        Integer(value)
      end

      def sarif_findings(report, dir1, dir2)
        report[:files].flat_map do |file|
          sarif_file_findings(file, dir1, dir2)
        end
      end

      def sarif_file_findings(file, dir1, dir2)
        case file[:status]
        when STATUS_DIFFERENT
          different_findings(file, dir2)
        when STATUS_ONLY_LEFT
          [only_finding(file, STATUS_ONLY_LEFT, dir1)]
        when STATUS_ONLY_RIGHT
          [only_finding(file, STATUS_ONLY_RIGHT, dir2)]
        else
          []
        end
      end

      def different_findings(file, dir2)
        uri = File.join(dir2, file[:path])
        if file[:result]
          Canon::Cli::SarifReport.findings_for(file[:result], uri: uri)
            .map do |finding|
              finding.merge(
                properties: finding[:properties].merge("file" => file[:path]),
              )
            end
        else
          [Canon::Cli::SarifReport.finding(
            rule_id: "canon/raw-difference",
            level: "error",
            message: "Raw bytes differ: #{file[:path]}",
            uri: uri,
            properties: { "file" => file[:path], "format" => file[:format] },
          )]
        end
      end

      def only_finding(file, status, dir)
        side = status == STATUS_ONLY_LEFT ? "left" : "right"
        Canon::Cli::SarifReport.finding(
          rule_id: "canon/file-only-in-#{side}",
          level: "error",
          message: "File only in #{side} tree (#{dir}): #{file[:path]}",
          uri: File.join(dir, file[:path]),
          properties: { "file" => file[:path], "format" => file[:format] },
        )
      end

      def sarif_properties(report)
        {
          "equivalent" => report[:equivalent],
          "leftTreeDigest" => report[:left][:tree_digest],
          "rightTreeDigest" => report[:right][:tree_digest],
          "summary" => report[:summary].transform_keys(&:to_s),
        }
      end

      def exit_status(report)
        return Canon::Cli::ExitCodes::SUCCESS if report[:equivalent]
        return Canon::Cli::ExitCodes::SUCCESS unless exit_code_enabled?

        Canon::Cli::ExitCodes::DIFFERENCES
      end

      def exit_code_enabled?
        @options[:exit_code].nil? || @options[:exit_code]
      end

      def output_format
        (@options[:output_format] || "text").to_s
      end

      def ignore_patterns
        Array(@options[:ignore]).flatten.compact.map(&:to_s)
      end
    end
  end
end
