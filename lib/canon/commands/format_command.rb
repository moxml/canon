# frozen_string_literal: true

module Canon
  module Commands
    # Command for canonicalizing files (moxml/canon#410, #453): single-file
    # formatting, `--check` (is the input already in canonical form?),
    # `--in-place` rewriting, and `--recursive` directory runs with
    # `--ignore` globs.
    #
    # Exit status (see {Canon::Cli::ExitCodes}): 0 on success / canonical
    # input, 1 when `--check` finds input that is not in canonical form,
    # 2 on error, or for invalid option combinations.
    class FormatCommand
      include Canon::Cli::Failure

      MODE_PRETTY = "pretty"
      MODE_C14N = "c14n"
      MODES = [MODE_PRETTY, MODE_C14N].freeze

      def initialize(options = {})
        @options = options
      end

      # rubocop:disable-next Metrics/MethodLength
      def run(input_file)
        validate_options!
        if @options[:recursive]
          run_recursive(input_file)
        else
          run_single(input_file)
        end
      rescue Errno::ENOENT
        error!("File '#{input_file}' not found")
      rescue Canon::Error => e
        error!(e.message)
      rescue StandardError => e
        error!("Processing file: #{e.message}")
      end

      private

      # Reject option combinations that cannot be honoured. Every
      # rejection is a usage error (exit status 2).
      # rubocop:disable Metrics/CyclomaticComplexity
      # rubocop:disable Metrics/PerceivedComplexity
      def validate_options!
        if @options[:check] && @options[:in_place]
          error!("--check cannot be combined with --in-place")
        end
        if @options[:check] && @options[:output]
          error!("--check cannot be combined with --output")
        end
        if @options[:in_place] && @options[:output]
          error!("--in-place cannot be combined with --output")
        end
        if @options[:stdout] &&
            (@options[:check] || @options[:in_place] || @options[:output])
          error!("--stdout cannot be combined with --check, --in-place, or --output")
        end
        if @options[:ignore] && !@options[:recursive]
          error!("--ignore requires --recursive")
        end
        if @options[:recursive] && !(@options[:check] || @options[:in_place])
          error!("--recursive requires --check or --in-place")
        end
        unless MODES.include?(resolved_mode)
          error!("Invalid mode '#{resolved_mode}'. Use 'c14n' or 'pretty'")
        end
      end
      # rubocop:enable Metrics/CyclomaticComplexity
      # rubocop:enable Metrics/PerceivedComplexity

      # The output mode. Plain formatting keeps the CLI's pretty default;
      # --check and --in-place work on the canonical (c14n) form unless
      # --mode is explicit, so `format --in-place` followed by
      # `format --check` round-trips.
      def resolved_mode
        return @options[:mode] if @options[:mode]

        @options[:check] || @options[:in_place] ? MODE_C14N : MODE_PRETTY
      end

      def run_single(input_file)
        if File.directory?(input_file)
          error!("#{input_file} is a directory; " \
                 "use --recursive to format a directory")
        end

        content = File.read(input_file, encoding: "utf-8")
        format = detect_format(input_file)
        if @options[:check]
          check_single(input_file, content, format)
        elsif @options[:in_place]
          write_in_place(input_file, input_file, content, format)
        elsif @options[:output]
          File.write(@options[:output], format_content(content, format))
          puts "#{mode_name} #{format.upcase} written to #{@options[:output]}"
        else
          puts format_content(content, format)
        end
      end

      def check_single(input_file, content, format)
        return if canonical?(content, format_content(content, format))

        report_not_canonical(input_file)
        exit Canon::Cli::ExitCodes::DIFFERENCES
      end

      def run_recursive(dir)
        entries = Canon::FileTree.entries(dir, ignore: ignore_patterns)
        failures = []
        entries.each do |entry|
          format = recursive_format(entry[:path])
          next if format.nil?

          process_recursive_entry(entry, format, failures)
        end
        return if failures.empty?

        exit Canon::Cli::ExitCodes::DIFFERENCES
      end

      def process_recursive_entry(entry, format, failures)
        content = File.read(entry[:absolute], encoding: "utf-8")
        if @options[:check]
          unless canonical?(content, format_content(content, format))
            failures << entry[:path]
            report_not_canonical(entry[:path])
          end
        else
          write_in_place(entry[:absolute], entry[:path], content, format)
        end
      end

      # The format for a recursive entry: --format forces one format for
      # every file; otherwise the extension decides and files whose
      # extension names no supported format are skipped (nil).
      def recursive_format(relative_path)
        return @options[:format].to_sym if @options[:format]

        Canon::FileTree.extension_format(relative_path)
      end

      def ignore_patterns
        Array(@options[:ignore]).flatten.compact.map(&:to_s)
      end

      # Report a file that is not in canonical form (silenced by --quiet).
      def report_not_canonical(path)
        puts "Not in canonical form: #{path}" unless @options[:quiet]
      end

      # A file is canonical when its content equals the formatted result,
      # ignoring a single trailing newline at end of file: some formats'
      # formatted result carries one (XML, YAML) and some do not (JSON,
      # HTML), while `canon format FILE` prints through `puts` and
      # `--in-place` terminates the file with a newline.
      def canonical?(content, formatted)
        strip_eof_newline(content) == strip_eof_newline(formatted)
      end

      def strip_eof_newline(text)
        text.end_with?("\n") ? text[0...-1] : text
      end

      # Rewrite a file with the formatted result (terminated by a
      # newline, matching `canon format FILE` on stdout).
      def write_in_place(path, display_path, content, format)
        result = format_content(content, format)
        result = "#{result}\n" if !result.empty? && !result.end_with?("\n")
        File.write(path, result)
        return if @options[:quiet]

        puts "#{mode_name} #{format.upcase} written to #{display_path}"
      end

      def mode_name
        resolved_mode == MODE_PRETTY ? "Pretty-printed" : "Canonicalized"
      end

      def format_content(content, format)
        case resolved_mode
        when MODE_PRETTY
          format_pretty(content, format)
        when MODE_C14N
          format_canonical(content, format)
        end
      end

      def format_pretty(content, format)
        Canon::Cli::DocumentFormat.render(
          content, format,
          indent: (@options[:indent] || 2).to_i,
          indent_type: @options[:indent_type] || "space"
        )
      end

      def format_canonical(content, format)
        if format == :xml && @options[:with_comments]
          Canon::Xml::C14n.canonicalize(content, with_comments: true)
        else
          Canon.format(content, format)
        end
      end

      def detect_format(filename)
        return @options[:format].to_sym if @options[:format]

        ext = File.extname(filename).downcase
        case ext
        when ".xml"
          :xml
        when ".json"
          :json
        when ".yaml", ".yml"
          :yaml
        when ".html", ".htm"
          :html
        else
          error!("Cannot detect format from extension '#{ext}'. " \
                 "Please specify --format (xml, json, yaml, or html)")
        end
      end
    end
  end
end
