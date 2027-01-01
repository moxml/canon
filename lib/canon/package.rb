# frozen_string_literal: true

require "openssl"

module Canon
  # Document package formats (moxml/canon#457): canonical digest and
  # semantic part comparison for ZIP-packaged office documents and
  # e-books — OOXML (`docx`/`xlsx`/`pptx`), ODF (`odt`/`ods`/`odp`) and
  # EPUB.
  #
  # A package is a ZIP container of parts. The canonical package digest
  # is the OpenSSL hash (SHA-256 by default; any OpenSSL digest name is
  # accepted) of the RFC 8785 canonical JSON array of
  # `[path, format, part_digest]` triples sorted by path byte order —
  # the same manifest law as {Canon::Digest.digest_tree}:
  #
  #   [["[Content_Types].xml","xml","<hex>"],
  #    ["word/document.xml","xml","<hex>"],
  #    ["word/media/image1.png","raw","<hex>"]]
  #
  # Each part's digest is the digest of its canonical form:
  #
  # * XML-family parts (`.xml`, `.rels`, `.opf`, `.ncx`, `.rdf`, `.svg`,
  #   `.vml`) ride Canonical XML 1.1 — the {Canon::Digest} XML lane.
  # * (X)HTML content documents (`.xhtml`, `.html`, `.htm`) ride canon's
  #   HTML canonical form — the {Canon::Digest} HTML lane (whitespace-law
  #   form with sorted attributes).
  # * Every other part (media, fonts, `mimetype`, other binary) is
  #   hashed raw over its uncompressed bytes.
  #
  # == Determinism contract
  #
  # Only part paths and part contents contribute. ZIP entry order, ZIP
  # timestamps, the ZIP comment, the compression method and the ZIP64
  # record layout never change the digest: two containers with the same
  # parts (after canonicalization) and the same bytes for raw parts have
  # the same digest. Reformatting an XML part — attribute order, XML
  # declaration, empty-element form, indentation between elements — does
  # not change its canonical digest.
  #
  # All parts are digested; nothing is skipped silently. In particular
  # timestamps *inside* content (`dcterms:modified` in
  # `docProps/core.xml`, ODF `meta:generation-date`) are content and
  # count toward the digest. Callers who want to exclude volatile parts
  # pass `ignore:` glob patterns explicitly (same matching as
  # {Canon::Digest.digest_tree}): a pattern containing "/" matches the
  # full path, one without matches any part's basename.
  #
  # == Package detection, manifests and limits
  #
  # Detection is content-based: a `mimetype` entry
  # `application/epub+zip` is EPUB, `application/vnd.oasis.opendocument.*`
  # is ODF, and `[Content_Types].xml` is OOXML. Content types come from
  # the package's own manifest (OOXML `[Content_Types].xml`, ODF
  # `META-INF/manifest.xml`, EPUB `META-INF/container.xml` -> OPF
  # manifest) with an extension fallback.
  #
  # The ZIP reader is pure Ruby (stdlib zlib): stored and deflate
  # entries, the ZIP64 locator/record and extended-information extra
  # field. It reads in memory and never extracts to the filesystem.
  # Encrypted entries, other compression methods, multi-disk archives
  # and non-decodable entry names raise
  # {Canon::Package::UnsupportedZipFeatureError}; zip-slip-shaped or
  # duplicate paths raise {Canon::Package::UnsafeEntryError}; malformed
  # containers raise {Canon::Package::MalformedPackageError}; a ZIP that
  # is not an OOXML/ODF/EPUB package raises
  # {Canon::Package::UnsupportedPackageError}.
  #
  # Zip-bomb defenses raise {Canon::SizeLimitExceededError} with
  # `limit_type` `:package_part_count` ({MAX_PART_COUNT} records),
  # `:package_uncompressed_size` ({MAX_UNCOMPRESSED_SIZE} bytes total)
  # or `:package_compression_ratio` ({MAX_COMPRESSION_RATIO} for entries
  # of at least {MIN_RATIO_CHECK_SIZE} uncompressed bytes). The declared
  # sizes are checked when the central directory is parsed, and the
  # actual inflated output can never pass the declared size or the total
  # limit. The limits are configurable per call through the
  # `max_part_count:`, `max_uncompressed_size:` and
  # `max_compression_ratio:` keywords.
  #
  # == Semantic part comparison
  #
  # {Package.diff} matches parts by path and reports added, removed and
  # changed parts (changed means the canonical part digests differ, so a
  # reformat-only XML change is not a change). For changed XML and
  # (X)HTML parts the default (`semantic: true`) runs
  # {Canon::Comparison.equivalent?} with `verbose: true` over the part
  # texts — format `:xml` for OOXML/ODF parts and `:html` for EPUB
  # content documents — and carries the resulting
  # {Canon::Comparison::ComparisonResult} on
  # {PartDiff#semantic}. Raw parts report digest changes only. The
  # result is a deterministic {DiffResult}.
  module Package
    # Default digest algorithm (any OpenSSL digest name is accepted).
    DEFAULT_ALGORITHM = "sha256"

    # Maximum number of central directory records accepted in one
    # ZIP container.
    MAX_PART_COUNT = 10_000

    # Maximum total uncompressed size (declared and actual) accepted,
    # in bytes (64 MiB).
    MAX_UNCOMPRESSED_SIZE = 64 * 1024 * 1024

    # Maximum uncompressed-to-compressed ratio for an entry whose
    # uncompressed size is at least {MIN_RATIO_CHECK_SIZE}.
    MAX_COMPRESSION_RATIO = 200

    # Uncompressed size (bytes) below which the compression-ratio limit
    # is not applied (small highly-compressible parts are normal).
    MIN_RATIO_CHECK_SIZE = 4096

    autoload :Archive, "canon/package/archive"
    autoload :Diff, "canon/package/diff"
    autoload :DiffResult, "canon/package/diff"
    autoload :Docx, "canon/package/docx"
    autoload :InvalidDocxError, "canon/package/errors"
    autoload :InvalidWorkbookError, "canon/package/errors"
    autoload :MalformedPackageError, "canon/package/errors"
    autoload :Manifest, "canon/package/manifest"
    autoload :Part, "canon/package/archive"
    autoload :PartDetail, "canon/package/part_details"
    autoload :PartDetails, "canon/package/part_details"
    autoload :PartDiff, "canon/package/diff"
    autoload :PartFamilies, "canon/package/part_families"
    autoload :PartParseError, "canon/package/errors"
    autoload :Parts, "canon/package/parts"
    autoload :UnsafeEntryError, "canon/package/errors"
    autoload :UnsupportedPackageError, "canon/package/errors"
    autoload :UnsupportedZipFeatureError, "canon/package/errors"
    autoload :Xlsx, "canon/package/xlsx"
    autoload :Zip, "canon/package/zip"
    autoload :ZipWriter, "canon/package/zip_writer"

    class << self
      # Open a package for repeated inspection.
      #
      # @param input [String, Pathname, StringIO, IO] a path, bytes,
      #   StringIO or IO
      # @param max_part_count [Integer] part-count limit
      # @param max_uncompressed_size [Integer] total uncompressed-size
      #   limit
      # @param max_compression_ratio [Integer] per-entry ratio limit
      # @return [Archive] the parsed package
      def open(input, max_part_count: MAX_PART_COUNT,
               max_uncompressed_size: MAX_UNCOMPRESSED_SIZE,
               max_compression_ratio: MAX_COMPRESSION_RATIO)
        Archive.open(input, max_part_count: max_part_count,
                            max_uncompressed_size: max_uncompressed_size,
                            max_compression_ratio: max_compression_ratio)
      end

      # The package family of an input.
      #
      # @param input [String, Pathname, StringIO, IO] the package
      # @return [Symbol] `:ooxml`, `:odf` or `:epub`
      def detect(input, **limits)
        Package.open(input, **limits).format
      end

      # The parts of a package in path byte order, with content types
      # and canonical digests.
      #
      # @param input [String, Pathname, StringIO, IO] the package
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      # @return [Array<Part>] the parts
      def parts(input, algorithm: DEFAULT_ALGORITHM, ignore: [], **limits)
        Package.open(input, **limits).parts(algorithm: algorithm,
                                            ignore: ignore)
      end

      # The deterministic canonical digest of a package.
      #
      # @param input [String, Pathname, StringIO, IO] the package
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      # @param manifest [Boolean] return the structured manifest
      #   (`{ digest:, algorithm:, format:, subtype:, parts: [...] }`)
      #   instead of the hex digest
      # @return [String, Hash] the hex digest or the manifest
      def digest(input, algorithm: DEFAULT_ALGORITHM, ignore: [],
                 manifest: false, **limits)
        Package.open(input, **limits).digest(algorithm: algorithm,
                                             ignore: ignore,
                                             manifest: manifest)
      end

      # Whether two packages share one canonical digest.
      #
      # @param first [String, Pathname, StringIO, IO] the first package
      # @param second [String, Pathname, StringIO, IO] the second
      #   package
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      # @return [Boolean]
      def equivalent?(first, second, algorithm: DEFAULT_ALGORITHM,
                      ignore: [], **limits)
        digest(first, algorithm: algorithm, ignore: ignore, **limits) ==
          digest(second, algorithm: algorithm, ignore: ignore, **limits)
      end

      # Semantic part comparison of two packages.
      #
      # @param first [String, Pathname, StringIO, IO] the first package
      # @param second [String, Pathname, StringIO, IO] the second
      #   package
      # @param algorithm [String] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns of parts to exclude
      # @param semantic [Boolean] run {Canon::Comparison} on changed
      #   XML or (X)HTML parts
      # @return [DiffResult] the structured diff
      def diff(first, second, algorithm: DEFAULT_ALGORITHM, ignore: [],
               semantic: true, **limits)
        first_archive = Package.open(first, **limits)
        second_archive = Package.open(second, **limits)
        Diff.between(first_archive, second_archive, algorithm: algorithm,
                                                    ignore: ignore,
                                                    semantic: semantic)
      end

      # Tracked-changes DOCX rendering of two DOCX packages: see
      # {Canon::Package::Docx.tracked_changes}.
      def docx_tracked_changes(before, after, **options)
        Docx.tracked_changes(before, after, **options)
      end

      # Tracked changes read from a DOCX package: see
      # {Canon::Package::Docx.tracked_entries}.
      def docx_tracked_entries(input, **limits)
        Docx.tracked_entries(input, **limits)
      end

      # Parse an XLSX workbook package into its cell-level model
      # (sheets, shared strings, styles, cells and formulas).
      #
      # @param input [String, Pathname, StringIO, IO] the workbook package
      # @return [Xlsx::Workbook] the parsed workbook
      def xlsx_workbook(input, **limits)
        Xlsx.parse(input, **limits)
      end

      # Cell-level semantic diff of two XLSX workbook packages.
      #
      # @param first [String, Pathname, StringIO, IO] the first workbook
      # @param second [String, Pathname, StringIO, IO] the second workbook
      # @return [Xlsx::DiffResult] structured sheet/cell differences
      def xlsx_diff(first, second, **limits)
        Xlsx.diff(first, second, **limits)
      end
    end
  end
end
