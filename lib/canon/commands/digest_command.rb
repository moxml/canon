# frozen_string_literal: true

require "openssl"

module Canon
  module Commands
    # Command for canonical digests (moxml/canon#451, #453):
    # `canon digest FILE` hashes one file through the streaming digest
    # lane; `canon digest --tree DIR` (or a directory argument) hashes a
    # directory tree deterministically. `--json` emits a machine-readable
    # object (the tree's file manifest in tree mode). `--check EXPECTED`
    # compares the computed digest with EXPECTED and exits 0 on a match,
    # 1 on a mismatch (2 on error).
    class DigestCommand
      include Canon::Cli::Failure

      def initialize(options = {})
        @options = options
      end

      def run(file = nil)
        validate_check_option!
        if @options[:tree]
          error!("Specify either FILE or --tree DIR, not both") if file
          digest_tree(@options[:tree])
        elsif file.nil?
          error!("Specify FILE or --tree DIR")
        elsif File.directory?(file)
          digest_tree(file)
        else
          digest_file(file)
        end
      rescue Errno::ENOENT => e
        error!(e.message)
      rescue Canon::Error => e
        error!(e.message)
      end

      private

      def digest_file(path)
        format = detect_format(path)
        algorithm = algorithm_option
        digest = Canon::Digest.digest_file(path, format, algorithm: algorithm)
        report(
          digest,
          { path: path, format: format.to_s, algorithm: algorithm,
            digest: digest },
        )
      end

      def digest_tree(dir)
        algorithm = algorithm_option
        result = Canon::Digest.digest_tree(
          dir,
          format: tree_format,
          algorithm: algorithm,
          ignore: ignore_patterns,
          manifest: @options[:json] ? true : false,
        )
        if @options[:json]
          report(
            result[:digest],
            { digest: result[:digest], algorithm: algorithm,
              files: result[:files] },
          )
        else
          report(result, { digest: result, algorithm: algorithm })
        end
      end

      # Emit the digest (or the JSON report) and apply --check.
      #
      # @param digest [String] the computed hex digest
      # @param payload [Hash] the JSON report fields
      def report(digest, payload)
        return emit(digest, payload) unless check_option?

        match = digest_matches?(digest)
        if @options[:json]
          puts Canon::JsonParsing.pretty_generate(
            payload.merge(expected: expected_digest, match: match),
          )
        elsif !match
          warn "Digest mismatch: expected #{expected_digest}, got #{digest}"
        end
        exit Canon::Cli::ExitCodes::DIFFERENCES unless match
      end

      def emit(digest, payload)
        if @options[:json]
          puts Canon::JsonParsing.pretty_generate(payload)
        else
          puts digest
        end
      end

      def validate_check_option!
        return unless @options.key?(:check) && !@options[:check].nil?
        return unless expected_digest.empty?

        error!("--check requires an expected digest")
      end

      def check_option?
        @options.key?(:check) && !@options[:check].nil?
      end

      def expected_digest
        @options[:check].to_s.strip
      end

      def digest_matches?(digest)
        digest.downcase == expected_digest.downcase
      end

      def algorithm_option
        algorithm = @options[:algorithm] ||
          Canon::Digest::DEFAULT_ALGORITHM
        begin
          OpenSSL::Digest.new(algorithm.to_s)
        rescue StandardError
          error!("Unsupported digest algorithm: #{algorithm}")
        end
        algorithm.to_s
      end

      def ignore_patterns
        Array(@options[:ignore]).flatten.compact.map(&:to_s)
      end

      def tree_format
        requested_format || :auto
      end

      def requested_format
        value = @options[:format]
        return nil if value.nil? || value.to_s == "auto"

        value.to_sym
      end

      def detect_format(filename)
        return requested_format if requested_format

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
        else
          error!("Cannot detect format from extension '#{ext}'. " \
                 "Please specify --format (xml, json, yaml, or html)")
        end
      end
    end
  end
end
