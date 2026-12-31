# frozen_string_literal: true

require "openssl"

module Canon
  module Commands
    # Command for canonical digests (moxml/canon#451):
    # `canon digest FILE` hashes one file through the streaming digest
    # lane; `canon digest --tree DIR` (or a directory argument) hashes a
    # directory tree deterministically. `--json` emits a machine-readable
    # object (the tree's file manifest in tree mode).
    class DigestCommand
      def initialize(options = {})
        @options = options
      end

      def run(file = nil)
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

      private

      def digest_file(path)
        format = detect_format(path)
        algorithm = algorithm_option
        digest = Canon::Digest.digest_file(path, format, algorithm: algorithm)
        if @options[:json]
          puts Canon::JsonParsing.pretty_generate(
            {
              path: path,
              format: format.to_s,
              algorithm: algorithm,
              digest: digest,
            },
          )
        else
          puts digest
        end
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
        puts(@options[:json] ? Canon::JsonParsing.pretty_generate(result) : result)
      end

      def algorithm_option
        algorithm = @options[:algorithm] ||
          Canon::Digest::DEFAULT_ALGORITHM
        begin
          OpenSSL::Digest.new(algorithm.to_s)
        rescue StandardError
          abort "Error: Unsupported digest algorithm: #{algorithm}"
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
          abort "Error: Cannot detect format from extension '#{ext}'. " \
                "Please specify --format (xml, json, yaml, or html)"
        end
      end
    end
  end
end
