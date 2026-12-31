# frozen_string_literal: true

require "openssl"

module Canon
  module Digest
    # Deterministic digest over a directory tree (moxml/canon#451).
    #
    # The tree digest is the OpenSSL hash (the requested algorithm) of
    # the RFC 8785 canonical JSON array of `[relative_path, format,
    # file_digest]` triples sorted by relative path:
    #
    #   [["a.json","json","<hex>"],["sub/b.xml","xml","<hex>"]]
    #
    # Policies (all part of the digest contract):
    # * Relative paths always use "/" separators, whatever the host
    #   path separator; the manifest's order is the byte order of the
    #   relative path.
    # * Only regular files contribute. Directories themselves —
    #   including empty directories — are not entries, so an empty
    #   directory does not affect the digest. Symlinks (to files or
    #   directories, inside or outside the tree) are never followed and
    #   do not contribute; special files (FIFOs, sockets, devices) are
    #   skipped. File modes and permission bits are not hashed.
    # * Hidden files and directories are included. `ignore` patterns
    #   exclude entries: a pattern containing "/" matches the relative
    #   path with File.fnmatch (FNM_PATHNAME | FNM_DOTMATCH), a pattern
    #   without "/" matches any entry's basename at any depth. A
    #   matched directory is pruned with everything beneath it.
    # * With `format: :auto` each file's format is detected from its
    #   extension: .xml -> :xml, .html/.htm -> :html, .json -> :json,
    #   .yaml/.yml -> :yaml (case-insensitive). Any other extension
    #   is hashed as raw bytes and recorded as :raw. An explicit
    #   format (including :raw) forces that lane for every file.
    # * Known formats ride {Digest.digest_io} per file (the streaming
    #   canonical lanes, bounded by the largest container); raw files
    #   are hashed in chunks.
    class Tree
      EXTENSION_FORMATS = {
        ".xml" => :xml,
        ".html" => :html,
        ".htm" => :html,
        ".json" => :json,
        ".yaml" => :yaml,
        ".yml" => :yaml,
      }.freeze
      FORMATS = %i[xml json yaml html html4 html5 raw].freeze
      AUTO_FORMAT = :auto
      RAW_FORMAT = :raw
      FNM_FLAGS = File::FNM_PATHNAME | File::FNM_DOTMATCH

      def self.digest(root, format: AUTO_FORMAT, algorithm: DEFAULT_ALGORITHM,
                      ignore: [], manifest: false,
                      chunk: DEFAULT_CHUNK_SIZE,
                      xml_profile: :c14n10_stream)
        new(format: format, algorithm: algorithm, ignore: ignore,
            chunk: chunk, xml_profile: xml_profile)
          .digest(root, manifest: manifest)
      end

      def initialize(format:, algorithm:, ignore:, chunk:, xml_profile:)
        @format = normalize_format(format)
        @algorithm = algorithm.to_s
        @ignore = normalize_ignore(ignore)
        @chunk = chunk
        @xml_profile = xml_profile
      end

      def digest(root, manifest: false)
        validate_root!(root)
        files = collect(root).map { |entry| digest_entry(entry) }
        overall = tree_digest(files)
        return overall unless manifest

        {
          digest: overall,
          algorithm: @algorithm,
          files: files.map do |entry|
            {
              path: entry[:path],
              format: entry[:format],
              digest: entry[:digest],
            }
          end,
        }
      end

      private

      def normalize_format(format)
        value = format.nil? ? AUTO_FORMAT : format.to_sym
        return value if value == AUTO_FORMAT
        return value if FORMATS.include?(value)

        raise Canon::Error, "Unsupported format: #{format}"
      end

      def normalize_ignore(ignore)
        Array(ignore).flatten.compact.map(&:to_s)
      end

      def validate_root!(root)
        unless File.exist?(root)
          raise Canon::Error, "Directory not found: #{root}"
        end
        return if File.directory?(root)

        raise Canon::Error, "Not a directory: #{root}"
      end

      def collect(root)
        entries = []
        walk(root.to_s, nil, entries)
        entries.sort_by { |entry| entry[:path].b }
      end

      def walk(directory, relative, entries)
        Dir.children(directory).each do |name|
          path = relative ? "#{relative}/#{name}" : name
          next if ignored?(path, name)

          absolute = File.join(directory, name)
          stat = File.lstat(absolute)
          next if stat.symlink?

          if stat.directory?
            walk(absolute, path, entries)
          elsif stat.file?
            entries << { path: path, absolute: absolute }
          end
        end
      end

      def ignored?(relative_path, basename)
        @ignore.any? do |pattern|
          if pattern.include?("/")
            File.fnmatch?(pattern, relative_path, FNM_FLAGS)
          else
            File.fnmatch?(pattern, basename, FNM_FLAGS)
          end
        end
      end

      def digest_entry(entry)
        format = file_format(entry[:path])
        entry.merge(format: format,
                    digest: file_digest(entry[:absolute], format))
      end

      def file_format(relative_path)
        return @format unless @format == AUTO_FORMAT

        EXTENSION_FORMATS.fetch(File.extname(relative_path).downcase,
                                RAW_FORMAT)
      end

      def file_digest(absolute, format)
        return raw_file_digest(absolute) if format == RAW_FORMAT

        File.open(absolute, "rb") do |io|
          Canon::Digest.digest_io(io, format, algorithm: @algorithm,
                                              chunk: @chunk,
                                              xml_profile: @xml_profile)
        end
      end

      def raw_file_digest(absolute)
        digest = OpenSSL::Digest.new(@algorithm)
        File.open(absolute, "rb") do |io|
          while (data = io.read(@chunk))
            digest.update(data)
          end
        end
        digest.hexdigest
      end

      def tree_digest(files)
        manifest = files.map do |entry|
          [entry[:path], entry[:format].to_s, entry[:digest]]
        end
        OpenSSL::Digest.new(@algorithm)
          .hexdigest(Canon::Json::JCS.serialize(manifest))
      end
    end
  end
end
