# frozen_string_literal: true

module Canon
  module Commands
    # Command for the structural three-way merge (moxml/canon#442,
    # moxml/canon#478): `canon merge --base BASE --ours OURS --theirs
    # THEIRS` merges two divergent JSON, YAML, XML or HTML edits of a
    # common ancestor at the data-model level.
    #
    # Exit status: 0 for a clean merge, 1 when conflicts remain (and on
    # errors). `--output` receives the rendered result (the canonical
    # merged document for `report`, the marker text for `markers`, or
    # the JSON structured report for `json`).
    class MergeCommand
      FORMAT_BY_EXTENSION = {
        ".json" => :json,
        ".yaml" => :yaml,
        ".yml" => :yaml,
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
          format: detect_format, conflict_style: conflict_style
        )
        write(result.render(conflict_style, marker_size: marker_size))
        report_conflicts(result) unless result.clean? || conflict_style == :json
        exit(1) unless result.clean?
      rescue Errno::ENOENT => e
        abort "Error: #{e.message}"
      rescue Canon::Error => e
        abort "Error: #{e.message}"
      end

      private

      def require_option(name)
        value = @options[name]
        abort "Error: Missing required option --#{name}" if value.nil? || value.to_s.empty?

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
        abort "Error: Invalid marker size: #{value}" unless size.positive?

        size
      rescue ArgumentError, TypeError
        abort "Error: Invalid marker size: #{value}"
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
        abort "Error: Cannot detect format from extension '#{ext}'. " \
              "Please specify --format (json, yaml, xml or html)"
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
          warn "Conflict at #{path} (#{conflict[:reason]})"
        end
      end
    end
  end
end
