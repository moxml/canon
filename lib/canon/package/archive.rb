# frozen_string_literal: true

require "openssl"
require "pathname"
require "stringio"

module Canon
  module Package
    # One part of a document package: its path, canonical lane,
    # detected content type and the digest of its canonical (or raw)
    # content.
    class Part
      # @return [String] the part path inside the container
      attr_reader :path

      # @return [Symbol] `:xml`, `:html` or `:raw`
      attr_reader :format

      # @return [String, nil] the detected media type, or nil when
      #   neither the package manifest nor the extension table
      #   identifies one
      attr_reader :content_type

      # @return [Integer] the uncompressed size in bytes
      attr_reader :size

      # @return [Integer] the compressed size in bytes
      attr_reader :compressed_size

      # @return [String] the lowercase hex digest of the canonical form
      attr_reader :digest

      def initialize(path:, format:, content_type:, size:,
                     compressed_size:, digest:)
        @path = path
        @format = format
        @content_type = content_type
        @size = size
        @compressed_size = compressed_size
        @digest = digest
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(Part) && other.path == @path &&
          other.format == @format &&
          other.content_type == @content_type &&
          other.size == @size &&
          other.compressed_size == @compressed_size &&
          other.digest == @digest
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @path, @format, @content_type, @size,
         @compressed_size, @digest].hash
      end
    end

    # A parsed OOXML, ODF or EPUB package (moxml/canon#457): the ZIP
    # entries, the detected package family and document subtype, and
    # the content types resolved from the format's manifest. Entry
    # bytes are read in memory — nothing is ever extracted to disk.
    class Archive
      FNM_FLAGS = File::FNM_PATHNAME | File::FNM_DOTMATCH

      ZIP_SIGNATURES = [
        "PK\x03\x04".b,
        "PK\x05\x06".b,
        "PK\x07\x08".b,
      ].freeze

      # @return [Symbol] `:ooxml`, `:odf` or `:epub`
      attr_reader :format

      # @return [Symbol, nil] `:docx`, `:xlsx`, `:pptx`, `:odt`, `:ods`,
      #   `:odp`, `:epub` or nil when the container does not identify one
      attr_reader :subtype

      # Open a package from a path, bytes, StringIO or IO.
      #
      # @param input [String, Pathname, StringIO, IO] the package
      # @param max_part_count [Integer] part-count limit
      # @param max_uncompressed_size [Integer] total uncompressed-size
      #   limit
      # @param max_compression_ratio [Integer] per-entry ratio limit
      # @return [Archive] the parsed package
      def self.open(input, max_part_count: Package::MAX_PART_COUNT,
                    max_uncompressed_size: Package::MAX_UNCOMPRESSED_SIZE,
                    max_compression_ratio: Package::MAX_COMPRESSION_RATIO)
        new(read_input(input),
            max_part_count: max_part_count,
            max_uncompressed_size: max_uncompressed_size,
            max_compression_ratio: max_compression_ratio)
      end

      # Read package input into bytes. A String is treated as bytes when
      # it begins with a ZIP signature; otherwise it is read as a file
      # path when it names a readable file, and as bytes otherwise.
      #
      # @param input [String, Pathname, StringIO, IO] the package
      # @return [String] the archive bytes
      def self.read_input(input)
        case input
        when Pathname
          read_file(input.to_s)
        when String
          read_string(input)
        when StringIO, IO
          data = input.read
          raise PackageError, "package input returned no bytes" if data.nil?

          data.b
        else
          raise PackageError,
                "unsupported package input: #{input.class}"
        end
      end

      def self.read_string(input)
        return input.b if zip_signature?(input)

        begin
          return read_file(input) if File.file?(input)
        rescue ArgumentError, SystemCallError
          # Not a usable path (too long, NUL byte, ...): treat as bytes.
        end
        input.b
      end

      def self.read_file(path)
        File.binread(path)
      rescue SystemCallError => e
        raise PackageError,
              "cannot read package file #{path.inspect}: #{e.message}"
      end

      def self.zip_signature?(value)
        prefix = value.byteslice(0, 4)&.b
        return false if prefix.nil?

        ZIP_SIGNATURES.any?(prefix)
      end

      private_class_method :read_string, :read_file, :zip_signature?

      def initialize(bytes, max_part_count:, max_uncompressed_size:,
                     max_compression_ratio:)
        @zip = Zip.parse(bytes, max_part_count: max_part_count,
                                max_uncompressed_size: max_uncompressed_size,
                                max_compression_ratio: max_compression_ratio)
        @format = Manifest.detect(@zip)
        @subtype = Manifest.subtype(@zip, @format)
        @content_types = Manifest.content_types(@zip, @format)
      end

      # @return [Array<Zip::Entry>] the entries sorted by path byte order
      def entries
        @zip.entries.sort_by { |entry| entry.name.b }
      end

      # @param path [String] the part path
      # @return [Boolean] whether the package contains the part
      def include?(path)
        @zip.include?(path)
      end

      # The uncompressed bytes of one part.
      #
      # @param path [String] the part path
      # @return [String] the uncompressed bytes (ASCII-8BIT)
      def content(path)
        @zip.read(path)
      end

      # @return [Hash{String => String}] part path to media type
      attr_reader :content_types

      # The parts of the package in path byte order, each with its
      # canonical lane, content type and canonical digest.
      #
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      #   (same matching as {Canon::Digest.digest_tree}: a pattern with
      #   "/" matches the full path, one without matches any basename)
      # @return [Array<Part>] the selected parts
      def parts(algorithm: Package::DEFAULT_ALGORITHM, ignore: [])
        patterns = normalize_ignore(ignore)
        selected_entries(patterns).map do |entry|
          build_part(entry, algorithm.to_s)
        end
      end

      # The deterministic canonical digest of the package: the OpenSSL
      # hash (the requested algorithm) of the RFC 8785 canonical JSON
      # array of `[path, format, part_digest]` triples sorted by path
      # byte order — the same manifest law as
      # {Canon::Digest.digest_tree}.
      #
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      # @param manifest [Boolean] return the structured manifest
      #   (`{ digest:, algorithm:, format:, subtype:, parts: [...] }`)
      #   instead of the hex digest
      # @return [String, Hash] the hex package digest or the manifest
      def digest(algorithm: Package::DEFAULT_ALGORITHM, ignore: [],
                 manifest: false)
        algorithm = algorithm.to_s
        parts = parts(algorithm: algorithm, ignore: ignore)
        overall = digest_parts(parts, algorithm)
        return overall unless manifest

        {
          digest: overall,
          algorithm: algorithm,
          format: @format,
          subtype: @subtype,
          parts: parts.map { |part| manifest_part(part) },
        }
      end

      # @param other [Archive] the other package
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      # @return [Boolean] whether the two packages share one canonical
      #   digest
      def equivalent?(other, algorithm: Package::DEFAULT_ALGORITHM,
                      ignore: [])
        digest(algorithm: algorithm, ignore: ignore) ==
          other.digest(algorithm: algorithm, ignore: ignore)
      end

      # Semantic part comparison against another archive.
      #
      # @param other [Archive] the other package
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      # @param semantic [Boolean] run {Canon::Comparison} on changed
      #   XML/(X)HTML parts
      # @return [DiffResult] the structured diff
      def diff(other, algorithm: Package::DEFAULT_ALGORITHM, ignore: [],
               semantic: true)
        Diff.between(self, other, algorithm: algorithm, ignore: ignore,
                                  semantic: semantic)
      end

      private

      def normalize_ignore(ignore)
        Array(ignore).flatten.compact.map(&:to_s)
      end

      def selected_entries(patterns)
        entries.reject { |entry| ignored?(entry.name, patterns) }
      end

      def ignored?(path, patterns)
        patterns.any? do |pattern|
          if pattern.include?("/")
            File.fnmatch?(pattern, path, FNM_FLAGS)
          else
            File.fnmatch?(pattern, File.basename(path), FNM_FLAGS)
          end
        end
      end

      def build_part(entry, algorithm)
        format = Parts.format_for(entry.name)
        content = @zip.read(entry)
        Part.new(path: entry.name, format: format,
                 content_type: @content_types[entry.name],
                 size: entry.uncompressed_size,
                 compressed_size: entry.compressed_size,
                 digest: Parts.digest_bytes(content, format, algorithm,
                                            entry.name))
      end

      def digest_parts(parts, algorithm)
        manifest = parts.map do |part|
          [part.path, part.format.to_s, part.digest]
        end
        OpenSSL::Digest.new(algorithm)
          .hexdigest(Canon::Json::JCS.serialize(manifest))
      end

      def manifest_part(part)
        {
          path: part.path,
          format: part.format,
          content_type: part.content_type,
          size: part.size,
          compressed_size: part.compressed_size,
          digest: part.digest,
        }
      end
    end
  end
end
