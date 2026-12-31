# frozen_string_literal: true

require "openssl"

module Canon
  module Profiles
    module Einvoice
      # CLI implementation for the profile-aware commands:
      #
      #   canon digest FILE --profile ubl-invoice
      #   canon digest --tree DIR --profile auto --json
      #   canon diff OLD NEW --format xml --profile ubl-invoice
      #   canon diff OLD NEW --profile cii --tolerance 0.01 --json
      #
      # `canon digest --profile` computes the e-invoicing profile digest
      # (or the recursive invoice-batch digest in tree mode); `canon diff
      # --profile` runs the faceted semantic comparison.
      class Command
        def initialize(options = {})
          @options = options
        end

        # Runs `canon digest --profile ...`.
        def digest(file = nil)
          if @options[:tree]
            abort "Error: Specify either FILE or --tree DIR, not both" if file
            digest_tree(@options[:tree])
          elsif file.nil?
            abort "Error: Specify FILE or --tree DIR"
          elsif File.directory?(file)
            digest_tree(file)
          else
            digest_file(file)
          end
        rescue Errno::ENOENT => e
          abort "Error: #{e.message}"
        rescue Canon::Error => e
          abort "Error: #{e.message}"
        end

        # Runs `canon diff --profile ...`.
        def diff(file1, file2)
          validate_diff_format!
          content1 = read_file(file1)
          content2 = read_file(file2)
          profile = profile_option
          doc1 = Einvoice.document(content1, profile: profile)
          doc2 = Einvoice.document(content2, profile: profile)
          result = Einvoice.compare(doc1, doc2, tolerance: tolerance_option)
          reports = validation_reports_for_diff(doc1, doc2)
          emit_diff(result, reports)
          exit(diff_exit_code(result, reports))
        rescue Errno::ENOENT => e
          abort "Error: #{e.message}"
        rescue Canon::Error => e
          abort "Error: #{e.message}"
        end

        private

        def digest_file(path)
          content = read_file(path)
          document = Einvoice.document(content, profile: profile_option)
          algorithm = algorithm_option
          report = validation_report_for_digest(document)
          if report && !report.valid?
            warn format_report(report)
            exit 1
          end
          warn format_report(report) if report&.issues&.any?
          emit_digest(path, document, algorithm, report)
        end

        def emit_digest(path, document, algorithm, report)
          digest = document.digest(algorithm: algorithm)
          if @options[:json]
            payload = {
              path: path,
              profile: document.profile.to_s,
              format: "xml",
              algorithm: algorithm,
              digest: digest,
            }
            payload[:validation] = report.to_h if report
            puts Canon::JsonParsing.pretty_generate(payload)
          else
            puts digest
          end
        end

        def digest_tree(dir)
          if validation_option_present?
            abort "Error: Validation options are not supported with --tree"
          end

          manifest = Einvoice.digest_tree(
            dir,
            profile: profile_option,
            algorithm: algorithm_option,
            ignore: ignore_patterns,
            manifest: @options[:json] ? true : false,
          )
          puts(@options[:json] ? Canon::JsonParsing.pretty_generate(manifest) : manifest)
        end

        def profile_option
          value = @options[:profile]
          return :auto if value.nil?

          Einvoice.normalize_profile(value)
        end

        def tolerance_option
          @options[:tolerance]
        end

        def algorithm_option
          algorithm =
            (@options[:algorithm] || Canon::Digest::DEFAULT_ALGORITHM).to_s
          OpenSSL::Digest.new(algorithm)
          algorithm
        rescue RuntimeError, ArgumentError
          abort "Error: Unsupported digest algorithm: #{algorithm}"
        end

        def ignore_patterns
          Array(@options[:ignore]).flatten.compact.map(&:to_s)
        end

        def validate_diff_format!
          %i[format format1 format2].each do |key|
            value = @options[key]
            next if value.nil? || value.to_s == "xml"

            abort "Error: --profile diff requires XML input " \
                  "(got --#{key} #{value})"
          end
        end

        def validation_option_present?
          !@options[:schematron_result].nil? ||
            !@options[:xsd_result].nil? ||
            !@options[:validator_command].nil?
        end

        def validation_report_for_digest(document)
          options = digest_validation_options
          return nil if options.empty?

          Einvoice.validate(document, **options)
        end

        def digest_validation_options
          options = {}
          if (path = @options[:schematron_result])
            options[:schematron_result] = read_file(path)
          end
          if (path = @options[:xsd_result])
            options[:xsd_result] = read_xsd_result(path)
          end
          if (command = @options[:validator_command])
            options[:command] = command
          end
          options
        end

        def validation_reports_for_diff(doc1, doc2)
          command = @options[:validator_command]
          return nil if command.nil?

          [Einvoice.validate(doc1, command: command),
           Einvoice.validate(doc2, command: command)]
        end

        def read_file(path)
          File.read(path, encoding: "utf-8")
        end

        def read_xsd_result(path)
          content = read_file(path)
          return content unless File.extname(path).downcase == ".json"

          Canon::JsonParsing.parse(content)
        rescue StandardError => e
          raise Canon::Error, "Invalid XSD result file #{path}: #{e.message}"
        end

        def emit_diff(result, reports)
          if @options[:json]
            emit_diff_json(result, reports)
          else
            puts render_diff(result, reports)
          end
        end

        def emit_diff_json(result, reports)
          payload = {
            equivalent: result.equivalent?,
            profile: result.profile.to_s,
            tolerance: result.tolerance_string,
            diff: result.to_h,
          }
          if reports
            payload[:validation] = {
              first: reports[0].to_h,
              second: reports[1].to_h,
            }
          end
          puts Canon::JsonParsing.pretty_generate(payload)
        end

        def render_diff(result, reports)
          status = result.equivalent? ? "equivalent" : "different"
          lines = [
            "Invoice diff (#{result.profile}): #{status}",
            "Tolerance: #{result.tolerance_string}",
          ]
          append_header_lines(lines, result)
          append_party_lines(lines, result)
          append_line_lines(lines, result)
          append_totals_lines(lines, result)
          append_report_lines(lines, reports)
          lines.join("\n")
        end

        def append_header_lines(lines, result)
          return if result.header_changes.empty?

          lines << "Header:"
          result.header_changes.each do |change|
            lines << field_change_line("  ", change)
          end
        end

        def append_party_lines(lines, result)
          return if result.party_changes.empty?

          lines << "Parties:"
          result.party_changes.each do |party|
            lines << "  #{party.role} (#{party.party_id}):"
            party.changes.each do |change|
              lines << field_change_line("    ", change)
            end
          end
        end

        def append_line_lines(lines, result)
          return if result.lines_added.empty? &&
            result.lines_removed.empty? &&
            result.lines_changed.empty?

          lines << "Lines:"
          result.lines_added.each { |line| lines << "  added line #{line.id}" }
          result.lines_removed.each do |line|
            lines << "  removed line #{line.id}"
          end
          result.lines_changed.each do |line_change|
            lines << "  changed line #{line_change.id}:"
            line_change.changes.each do |change|
              lines << field_change_line("    ", change)
            end
          end
        end

        def append_totals_lines(lines, result)
          return if result.totals_changes.empty?

          lines << "Totals:"
          result.totals_changes.each do |change|
            lines << field_change_line("  ", change)
          end
        end

        def append_report_lines(lines, reports)
          return if reports.nil?

          reports.each_with_index do |report, index|
            label = index.zero? ? "first" : "second"
            lines << ""
            lines << format_report(report, label: label)
          end
        end

        def field_change_line(indent, change)
          "#{indent}#{change.field}: #{change.before.inspect} -> " \
            "#{change.after.inspect}"
        end

        def format_report(report, label: nil)
          status = report.valid? ? "valid" : "invalid"
          counts = "#{report.errors.size} error(s), " \
                   "#{report.warnings.size} warning(s)"
          prefix = label ? "#{label}: " : ""
          lines = [
            "#{prefix}validation (#{report.profile}): #{status} (#{counts})",
          ]
          report.issues.each do |issue|
            location = issue.location ? " at #{issue.location}" : ""
            lines << "  [#{issue.severity}] #{issue.source}#{location}: " \
                     "#{issue.message}"
          end
          lines.join("\n")
        end

        def diff_exit_code(result, reports)
          return 1 unless result.equivalent?
          return 1 if reports&.any? { |report| !report.valid? }

          0
        end
      end
    end
  end
end
