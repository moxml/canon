# frozen_string_literal: true

module Canon
  module Package
    # Structured difference for one part between two packages.
    class PartDiff
      # @return [String] the part path
      attr_reader :path

      # @return [Symbol] `:added` (only in the second package),
      #   `:removed` (only in the first) or `:changed` (in both, with
      #   different canonical part digests)
      attr_reader :kind

      # @return [Symbol] the part's canonical lane (`:xml`, `:html` or
      #   `:raw`)
      attr_reader :format

      # @return [String, nil] the detected media type
      attr_reader :content_type

      # @return [String, nil] the first package's part digest (nil for
      #   `:added`)
      attr_reader :digest_a

      # @return [String, nil] the second package's part digest (nil for
      #   `:removed`)
      attr_reader :digest_b

      # @return [Integer, nil] the uncompressed size in the first
      #   package
      attr_reader :size_a

      # @return [Integer, nil] the uncompressed size in the second
      #   package
      attr_reader :size_b

      # @return [Canon::Comparison::ComparisonResult, nil] the
      #   structured semantic comparison of a changed XML or (X)HTML
      #   part, or nil when no semantic comparison applied
      attr_reader :semantic

      # @return [Symbol] the part family (see {PartFamilies})
      attr_reader :family

      # @return [Array<PartDetail>] leaf-level structured differences
      #   (relationships, content types, media, fonts, embedded parts)
      attr_reader :details

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(path:, kind:, format:, content_type:, digest_a:,
                     digest_b:, size_a:, size_b:, semantic: nil,
                     family: nil, details: [])
        @path = path
        @kind = kind
        @format = format
        @content_type = content_type
        @digest_a = digest_a
        @digest_b = digest_b
        @size_a = size_a
        @size_b = size_b
        @semantic = semantic
        @family = family ||
          PartFamilies.family_for(path, @content_type)
        @details = Array(details).freeze
      end

      # True when the part is equivalent. For a changed XML or (X)HTML
      # part this is the {Canon::Comparison} verdict carried by
      # {#semantic}; when no semantic comparison ran (raw parts,
      # `semantic: false`) it is canonical digest equality. Added and
      # removed parts are never equivalent.
      #
      # @return [Boolean]
      def equivalent?
        return @semantic.equivalent? if @semantic

        !@digest_a.nil? && @digest_a == @digest_b
      end

      # @return [Array<Canon::Diff::DiffNode>] the semantic differences
      #   (empty when no semantic comparison ran)
      def differences
        @semantic ? @semantic.differences : []
      end

      # @return [Hash] plain hash representation
      def to_h
        {
          path: @path,
          kind: @kind,
          format: @format,
          content_type: @content_type,
          family: @family,
          digest_a: @digest_a,
          digest_b: @digest_b,
          size_a: @size_a,
          size_b: @size_b,
          details: @details.map(&:to_h),
        }
      end

      # The value signature of a semantic comparison: equivalence
      # verdict plus each difference's dimension, path, reason and
      # classification (DiffNode objects carry engine node references
      # and do not compare by value across runs).
      #
      # @param semantic [Canon::Comparison::ComparisonResult, nil]
      # @return [Array, nil]
      def self.semantic_signature(semantic)
        return nil if semantic.nil?

        [semantic.equivalent?,
         semantic.differences.map do |node|
           [node.dimension, node.path, node.reason, node.normative?,
            node.formatting?]
         end]
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(PartDiff) && other.path == @path &&
          other.kind == @kind && other.format == @format &&
          other.content_type == @content_type &&
          other.family == @family &&
          other.digest_a == @digest_a && other.digest_b == @digest_b &&
          other.size_a == @size_a && other.size_b == @size_b &&
          other.details == @details &&
          self.class.semantic_signature(other.semantic) ==
            self.class.semantic_signature(@semantic)
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @path, @kind, @format, @content_type, @family,
         @digest_a, @digest_b, @size_a, @size_b, @details,
         self.class.semantic_signature(@semantic)].hash
      end
    end

    # The deterministic result of comparing two document packages: the
    # added, removed and changed parts, each list sorted by path byte
    # order, with the package-level counts and verdict.
    class DiffResult
      # @return [Symbol] the first package's family (`:ooxml`, `:odf`
      #   or `:epub`)
      attr_reader :format_a

      # @return [Symbol] the second package's family
      attr_reader :format_b

      # @return [Array<PartDiff>] parts only in the second package
      attr_reader :added_parts

      # @return [Array<PartDiff>] parts only in the first package
      attr_reader :removed_parts

      # @return [Array<PartDiff>] parts present in both with different
      #   canonical part digests
      attr_reader :changed_parts

      def initialize(format_a:, format_b:, added_parts:, removed_parts:,
                     changed_parts:)
        @format_a = format_a
        @format_b = format_b
        @added_parts = added_parts
        @removed_parts = removed_parts
        @changed_parts = changed_parts
        @changes = (added_parts + removed_parts + changed_parts)
          .sort_by { |change| change.path.b }
      end

      # @return [Array<PartDiff>] every change in path byte order
      attr_reader :changes
      alias details changes

      # @return [Integer] count of added parts
      def parts_added
        @added_parts.size
      end

      # @return [Integer] count of removed parts
      def parts_removed
        @removed_parts.size
      end

      # @return [Integer] count of changed parts
      def parts_changed
        @changed_parts.size
      end

      # @return [Boolean] true when the two packages have the same
      #   parts with the same canonical part digests (no added,
      #   removed or changed part)
      def equivalent?
        @changes.empty?
      end

      # @return [Hash{Symbol => Array<PartDiff>}] changes grouped by
      #   part family, in path byte order within each family
      def by_family
        @changes.group_by(&:family)
      end

      # @return [Hash{Symbol => Hash}] per-family change counts:
      #   `{ added:, removed:, changed:, total: }`
      def family_counts
        PartFamilies::FAMILIES.to_h do |family|
          entries = by_family.fetch(family, [])
          counts = entries.group_by(&:kind).transform_values(&:length)
          [
            family,
            {
              added: counts.fetch(:added, 0),
              removed: counts.fetch(:removed, 0),
              changed: counts.fetch(:changed, 0),
              total: entries.length,
            },
          ]
        end
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(DiffResult) && other.format_a == @format_a &&
          other.format_b == @format_b &&
          other.added_parts == @added_parts &&
          other.removed_parts == @removed_parts &&
          other.changed_parts == @changed_parts
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @format_a, @format_b, @added_parts, @removed_parts,
         @changed_parts].hash
      end
    end

    # Builds the structured part diff of two archives. The engine is
    # independent of the package facade so archives can be reused.
    module Diff
      module_function

      # @param first [Archive] the first package
      # @param second [Archive] the second package
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      # @param semantic [Boolean] run {Canon::Comparison} on changed
      #   XML or (X)HTML parts
      # @return [DiffResult] the structured diff
      # @raise [Canon::CompareFormatMismatchError] package families
      #   differ
      def between(first, second, algorithm: Package::DEFAULT_ALGORITHM,
                  ignore: [], semantic: true)
        unless first.format == second.format
          raise CompareFormatMismatchError.new(first.format, second.format)
        end

        algorithm = algorithm.to_s
        parts_a = index_parts(first, algorithm, ignore)
        parts_b = index_parts(second, algorithm, ignore)
        DiffResult.new(
          format_a: first.format,
          format_b: second.format,
          added_parts: added_diffs(parts_a, parts_b, second, algorithm),
          removed_parts: removed_diffs(parts_a, parts_b, first, algorithm),
          changed_parts: changed_diffs(first, second, parts_a, parts_b,
                                       semantic, algorithm),
        )
      end

      def index_parts(archive, algorithm, ignore)
        archive.parts(algorithm: algorithm, ignore: ignore)
          .to_h { |part| [part.path, part] }
      end

      def added_diffs(parts_a, parts_b, archive_b, algorithm)
        (parts_b.keys - parts_a.keys).sort_by(&:b).map do |path|
          part = parts_b[path]
          PartDiff.new(path: path, kind: :added, format: part.format,
                       content_type: part.content_type, digest_a: nil,
                       digest_b: part.digest, size_a: nil,
                       size_b: part.size,
                       details: part_details(nil, archive_b, nil, part,
                                             :added, algorithm))
        end
      end

      def removed_diffs(parts_a, parts_b, archive_a, algorithm)
        (parts_a.keys - parts_b.keys).sort_by(&:b).map do |path|
          part = parts_a[path]
          PartDiff.new(path: path, kind: :removed, format: part.format,
                       content_type: part.content_type,
                       digest_a: part.digest, digest_b: nil,
                       size_a: part.size, size_b: nil,
                       details: part_details(archive_a, nil, part, nil,
                                             :removed, algorithm))
        end
      end

      def changed_diffs(first, second, parts_a, parts_b, semantic, algorithm)
        common = (parts_a.keys & parts_b.keys).sort_by(&:b)
        common.each_with_object([]) do |path, diffs|
          part_a = parts_a[path]
          part_b = parts_b[path]
          next if part_a.digest == part_b.digest

          diffs << build_changed(first, second, part_a, part_b, semantic,
                                 algorithm)
        end
      end

      def build_changed(first, second, part_a, part_b, semantic, algorithm)
        comparison = compare_part(first, second, part_a, part_b, semantic)
        PartDiff.new(path: part_a.path, kind: :changed,
                     format: part_a.format,
                     content_type: part_a.content_type || part_b.content_type,
                     digest_a: part_a.digest, digest_b: part_b.digest,
                     size_a: part_a.size, size_b: part_b.size,
                     semantic: comparison,
                     details: part_details(first, second, part_a, part_b,
                                           :changed, algorithm))
      end

      def part_details(archive_a, archive_b, part_a, part_b, kind, algorithm)
        PartDetails.details_for(
          archive_a: archive_a, archive_b: archive_b,
          part_a: part_a, part_b: part_b, kind: kind,
          algorithm: algorithm
        )
      end

      def compare_part(first, second, part_a, part_b, semantic)
        return nil unless semantic
        return nil unless part_a.format == part_b.format
        return nil unless %i[xml html].include?(part_a.format)

        compare_text(first.content(part_a.path), second.content(part_b.path),
                     part_a.format, part_a.path)
      end

      def compare_text(content_a, content_b, format, path)
        text_a = Parts.decode_text(content_a, path)
        text_b = Parts.decode_text(content_b, path)
        comparison =
          Canon::Comparison.equivalent?(text_a, text_b, format: format,
                                                        verbose: true)
        unless comparison.is_a?(Canon::Comparison::ComparisonResult)
          raise PartParseError,
                "semantic comparison of part #{path.inspect} produced " \
                "no structured result"
        end
        comparison
      rescue PackageError
        raise
      rescue StandardError => e
        raise PartParseError,
              "cannot compare part #{path.inspect}: #{e.class}: #{e.message}"
      end
    end
  end
end
