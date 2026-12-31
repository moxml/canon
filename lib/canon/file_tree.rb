# frozen_string_literal: true

module Canon
  # Deterministic listing of a directory tree — the walk policy shared by
  # `canon digest --tree`, `canon diff --recursive` and
  # `canon format --recursive` (moxml/canon#451, #453).
  #
  # Policies (all part of the contract):
  # * Relative paths always use "/" separators and are ordered by the
  #   byte order of the relative path, whatever the host path separator.
  # * Only regular files are returned. Directories themselves —
  #   including empty directories — are not entries. Symlinks (to files
  #   or directories, inside or outside the tree) are never followed and
  #   do not contribute; special files (FIFOs, sockets, devices) are
  #   skipped. File modes and permission bits are never read.
  # * Hidden files and directories are included. `ignore` patterns
  #   exclude entries: a pattern containing "/" matches the relative
  #   path with File.fnmatch (FNM_PATHNAME | FNM_DOTMATCH), a pattern
  #   without "/" matches any entry's basename at any depth. A matched
  #   directory is pruned with everything beneath it.
  # * Format detection is by extension: .xml -> :xml, .html/.htm ->
  #   :html, .json -> :json, .yaml/.yml -> :yaml (case-insensitive).
  class FileTree
    EXTENSION_FORMATS = {
      ".xml" => :xml,
      ".html" => :html,
      ".htm" => :html,
      ".json" => :json,
      ".yaml" => :yaml,
      ".yml" => :yaml,
    }.freeze
    FNM_FLAGS = File::FNM_PATHNAME | File::FNM_DOTMATCH

    class << self
      # List the regular files under a directory.
      #
      # @param root [String] the directory root
      # @param ignore [Array<String>] glob patterns to exclude
      # @return [Array<Hash>] `{ path:, absolute: }` entries sorted by
      #   relative path bytes
      # @raise [Canon::Error] when root is missing or not a directory
      def entries(root, ignore: [])
        validate_directory!(root)
        patterns = normalize_ignore(ignore)
        entries = []
        walk(root.to_s, nil, patterns, entries)
        entries.sort_by { |entry| entry[:path].b }
      end

      # The format a relative path's extension names, or nil.
      #
      # @param relative_path [String] path relative to the tree root
      # @return [Symbol, nil]
      def extension_format(relative_path)
        EXTENSION_FORMATS[File.extname(relative_path.to_s).downcase]
      end

      # Validate that root exists and is a directory.
      #
      # @param root [String] candidate directory
      # @raise [Canon::Error] when root is missing or not a directory
      def validate_directory!(root)
        unless File.exist?(root)
          raise Canon::Error, "Directory not found: #{root}"
        end
        return if File.directory?(root)

        raise Canon::Error, "Not a directory: #{root}"
      end

      private

      def normalize_ignore(ignore)
        Array(ignore).flatten.compact.map(&:to_s)
      end

      def walk(directory, relative, patterns, entries)
        Dir.children(directory).each do |name|
          path = relative ? "#{relative}/#{name}" : name
          next if ignored?(path, name, patterns)

          absolute = File.join(directory, name)
          stat = File.lstat(absolute)
          next if stat.symlink?

          if stat.directory?
            walk(absolute, path, patterns, entries)
          elsif stat.file?
            entries << { path: path, absolute: absolute }
          end
        end
      end

      def ignored?(relative_path, basename, patterns)
        patterns.any? do |pattern|
          if pattern.include?("/")
            File.fnmatch?(pattern, relative_path, FNM_FLAGS)
          else
            File.fnmatch?(pattern, basename, FNM_FLAGS)
          end
        end
      end
    end
  end
end
