# frozen_string_literal: true

require "yaml"

module Canon
  module Commands
    # Command for natural-language change explanations (moxml/canon#485):
    # `canon explain FILE1 FILE2` prints the deterministic change summary
    # derived strictly from canon's diff. The default path is offline; with
    # --provider-endpoint URL (or CANON_EXPLAIN_ENDPOINT) an opt-in HTTP
    # provider rewrites the structured summary as a narrative.
    #
    # Exit status follows `canon diff`: 0 when the documents are equivalent,
    # 1 when they differ (and on errors).
    class ExplainCommand
      FORMAT_BY_EXTENSION = {
        ".xml" => :xml,
        ".html" => :html,
        ".htm" => :html,
        ".json" => :json,
        ".yaml" => :yaml,
        ".yml" => :yaml,
      }.freeze

      def initialize(options = {})
        @options = options
      end

      def run(file1, file2)
        content1 = read(file1)
        content2 = read(file2)
        format = resolve_format(file1, file2)
        summary = Canon::Explain.summary(
          content1, content2,
          format: format,
          profile: profile_option
        )
        puts render(summary)
        exit(summary.equivalent? ? 0 : 1)
      rescue Errno::ENOENT => e
        abort "Error: #{e.message}"
      rescue Canon::Error => e
        abort "Error: #{e.message}"
      rescue ::Yeptris::JSON::ParseError => e
        abort "Error parsing JSON: #{e.message}"
      rescue Psych::SyntaxError => e
        abort "Error parsing YAML: #{e.message}"
      rescue StandardError => e
        abort "Error: #{e.message}"
      end

      private

      def read(path)
        File.read(path, encoding: "utf-8")
      end

      # Text mode prints the deterministic narrative (or the provider
      # narrative when configured); --json prints the deterministic
      # structured summary.
      def render(summary)
        if @options[:json]
          Canon::JsonParsing.pretty_generate(redacted_payload(summary))
        else
          Canon::Explain.explain(
            summary,
            provider: provider,
            redact: redact_patterns,
          )
        end
      end

      def redacted_payload(summary)
        payload = summary.to_h
        return payload if redact_patterns.empty?

        Canon::Explain::Redactor.new(redact_patterns).apply(payload)
      end

      # The provider is opt-in: only --provider-endpoint or
      # CANON_EXPLAIN_ENDPOINT selects the built-in HTTP provider. The
      # model and API key are read from the environment at call time.
      def provider
        endpoint = @options[:provider_endpoint].to_s
        if endpoint.empty?
          endpoint = ENV[Canon::Explain::HttpProvider::ENV_ENDPOINT].to_s
        end
        return nil if endpoint.empty?

        Canon::Explain::HttpProvider.new(endpoint: endpoint)
      end

      def redact_patterns
        Array(@options[:redact]).flatten.compact.map(&:to_s)
      end

      def profile_option
        value = @options[:profile]
        return nil if value.nil? || value.to_s.empty?

        value.to_sym
      end

      def resolve_format(file1, file2)
        return @options[:format].to_sym if @options[:format]

        format1 = extension_format(file1)
        format2 = extension_format(file2)
        if format1.nil?
          ext = File.extname(file1).downcase
          abort "Error: Cannot detect format from extension '#{ext}'. " \
                "Please specify --format (xml, html, json, or yaml)"
        end
        if format2 && format2 != format1
          abort "Error: Cannot compare different formats: " \
                "#{format1} vs #{format2}"
        end
        format1
      end

      def extension_format(path)
        FORMAT_BY_EXTENSION[File.extname(path.to_s).downcase]
      end
    end
  end
end
