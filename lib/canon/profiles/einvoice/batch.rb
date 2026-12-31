# frozen_string_literal: true

module Canon
  module Profiles
    module Einvoice
      # Recursive invoice-batch digest: a deterministic digest over a
      # directory tree of e-invoice XML files.
      #
      # Policies (mirroring Canon::Digest::Tree for tree walking):
      #
      # * Only regular files with the `.xml` extension (case-insensitive)
      #   take part; other files are skipped. Symlinks are never followed
      #   and do not contribute; hidden files and directories are
      #   included.
      # * Relative paths use "/" separators and sort in byte order.
      # * `ignore` patterns: a pattern containing "/" matches the
      #   relative path with File.fnmatch (FNM_PATHNAME | FNM_DOTMATCH);
      #   a pattern without "/" matches any entry's basename at any
      #   depth. A matched directory is pruned.
      # * Each XML file is digested with the profile canonical form.
      #   With `profile: :auto` (or the `:ubl` umbrella) each file's
      #   concrete profile is detected; an explicit concrete profile
      #   requires every file to match.
      # * The overall tree digest is the OpenSSL hash (the requested
      #   algorithm) of the RFC 8785 canonical JSON array of
      #   `[relative_path, concrete_profile, file_digest]` triples sorted
      #   by relative path.
      module Batch
        FNM_FLAGS = File::FNM_PATHNAME | File::FNM_DOTMATCH
        XML_EXTENSION = ".xml"
        AUTO_PROFILE = :auto

        module_function

        # @param root [String] directory root
        # @param profile [Symbol, String] profile selector
        # @param algorithm [String, Symbol] any OpenSSL digest name
        # @param ignore [Array<String>] glob patterns to exclude
        # @param manifest [Boolean] return the manifest instead of the
        #   hex digest: `{ digest:, algorithm:, files: [{ path:,
        #   profile:, digest: }] }`
        # @return [String, Hash]
        def digest(root, profile: :auto, algorithm: DEFAULT_ALGORITHM,
                   ignore: [], manifest: false)
          selected = Einvoice.normalize_profile(profile)
          validate_root!(root)
          patterns = Array(ignore).flatten.compact.map(&:to_s)
          files = collect(root.to_s, patterns).map do |entry|
            digest_entry(entry, selected, algorithm)
          end
          overall = tree_digest(files, algorithm)
          return overall unless manifest

          {
            digest: overall,
            algorithm: algorithm.to_s,
            files: files.map do |entry|
              { path: entry[:path], profile: entry[:profile],
                digest: entry[:digest] }
            end,
          }
        end

        def validate_root!(root)
          raise BatchError, "Directory not found: #{root}" unless
            File.exist?(root)
          return if File.directory?(root)

          raise BatchError, "Not a directory: #{root}"
        end

        def collect(root, patterns)
          entries = []
          walk(root, nil, entries, patterns)
          entries.sort_by { |entry| entry[:path].b }
        end

        def walk(directory, relative, entries, patterns)
          Dir.children(directory).each do |name|
            path = relative ? "#{relative}/#{name}" : name
            next if ignored?(path, name, patterns)

            absolute = File.join(directory, name)
            stat = File.lstat(absolute)
            next if stat.symlink?

            if stat.directory?
              walk(absolute, path, entries, patterns)
            elsif stat.file? && xml_file?(name)
              entries << { path: path, absolute: absolute }
            end
          end
        end

        def xml_file?(name)
          File.extname(name).downcase == XML_EXTENSION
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

        def digest_entry(entry, profile, algorithm)
          xml = File.read(entry[:absolute], encoding: "utf-8")
          document = Document.parse(xml, profile: profile)
          entry.merge(
            profile: document.profile,
            digest: document.digest(algorithm: algorithm),
          )
        rescue Canon::Error => e
          raise BatchError, "#{entry[:path]}: #{e.message}"
        end

        def tree_digest(files, algorithm)
          manifest = files.map do |entry|
            [entry[:path], entry[:profile].to_s, entry[:digest]]
          end
          Einvoice.hexdigest(algorithm, Canon::Json::JCS.serialize(manifest))
        end
      end
    end
  end
end
