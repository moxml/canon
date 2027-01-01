# frozen_string_literal: true

module Canon
  module Commands
    # Command for the structural three-way merge (moxml/canon#442,
    # moxml/canon#478): `canon merge --base BASE --ours OURS --theirs
    # THEIRS` merges two divergent JSON, YAML, XML or HTML edits of a
    # common ancestor at the data-model level.
    #
    # Exit status: 0 for a clean merge, 1 when conflicts remain, 2 on
    # errors (see {Canon::Cli::ExitCodes}). `--output` receives the
    # rendered result (the canonical merged document for `report`, the
    # marker text for `markers`, or the JSON structured report for `json`).
    class MergeCommand
      include Canon::Cli::Failure

      FORMAT_BY_EXTENSION = {
        ".json" => :json,
        ".yaml" => :yaml,
        ".yml" => :yaml,
        ".toml" => :toml,
        ".xml" => :xml,
        ".html" => :html,
        ".htm" => :html,
      }.freeze

      def initialize(options = {})
        @options = options
      end

      def run
        base = read(require_option(:base))
        ours = read(require_option(:ours))
        theirs = read(require_option(:theirs))
        result = Canon::Merge.merge(
          base, ours, theirs,
          format: detect_format, conflict_style: conflict_style,
          **schema_options
        )
        write(result.render(conflict_style, marker_size: marker_size))
        report_conflicts(result) unless result.clean? || conflict_style == :json
        exit(1) unless result.clean?
      rescue Errno::ENOENT => e
        error!(e.message)
      rescue Canon::Error => e
        error!(e.message)
      end

      private

      def schema_options
        return {} unless @options[:schema]

        options = { schema: @options[:schema] }
        if @options[:schema_dialect] &&
            @options[:schema_dialect] != "auto"
          options[:schema_dialect] = @options[:schema_dialect]
        end
        if @options[:numeric_tolerance]
          options[:numeric_tolerance] =
            Canon::Cli::ComparisonOptions.parse_numeric_tolerance(
              @options[:numeric_tolerance],
            )
        end
        if @options[:unicode_normalization]
          options[:unicode_normalization] =
            @options[:unicode_normalization].to_sym
        end
        options[:yaml_schema] = @options[:yaml_schema].to_sym if
          @options[:yaml_schema]
        options[:match_by] = @options[:match_by] if @options[:match_by]
        options
      end

      def require_option(name)
        value = @options[name]
        error!("Missing required option --#{name}") if value.nil? || value.to_s.empty?

        value.to_s
      end

      def read(path)
        File.read(path, encoding: "utf-8")
      end

      def conflict_style
        (@options[:conflict_style] || "report").to_sym
      end

      def marker_size
        value = @options[:marker_size]
        return Canon::Merge::DEFAULT_MARKER_SIZE if value.nil?

        size = Integer(value)
        error!("Invalid marker size: #{value}") unless size.positive?

        size
      rescue ArgumentError, TypeError
        error!("Invalid marker size: #{value}")
      end

      def detect_format
        return @options[:format].to_sym if @options[:format]

        candidates = [@options[:path], @options[:base], @options[:ours],
                      @options[:theirs]].compact
        candidates.each do |path|
          fmt = FORMAT_BY_EXTENSION[File.extname(path.to_s).downcase]
          return fmt if fmt
        end
        ext = File.extname(@options[:base].to_s).downcase
        error!("Cannot detect format from extension '#{ext}'. " \
               "Please specify --format (json, yaml, toml, xml or html)")
      end

      def write(text)
        if @options[:output]
          File.write(@options[:output], text)
        else
          puts text
        end
      end

      def report_conflicts(result)
        result.conflicts.each do |conflict|
          path = conflict[:path].empty? ? "(root)" : conflict[:path]
          line = "Conflict at #{path} (#{conflict[:reason]})"
          annotation = schema_conflict_details(conflict)
          line = "#{line} [#{annotation}]" unless annotation.empty?
          warn line
        end
      end

      def schema_conflict_details(conflict)
        details = []
        details << "schema_path=#{conflict[:schema_path]}" if
          conflict[:schema_path]
        details << "schema_type=#{conflict[:schema_type]}" if
          conflict[:schema_type]
        unless conflict[:schema_required].nil?
          details << "schema_required=#{conflict[:schema_required]}"
        end
        details << "schema_change_kind=#{conflict[:schema_change_kind]}" if
          conflict[:schema_change_kind]
        details << "identity_key=#{conflict[:identity_key]}" if
          conflict[:identity_key]
        if conflict[:classification].is_a?(Hash)
          conflict[:classification].each do |key, value|
            details << "#{key}=#{value}"
          end
        elsif conflict[:classification]
          details << "classification=#{conflict[:classification]}"
        end
        details.join(" ")
      end
    end
  end
end
