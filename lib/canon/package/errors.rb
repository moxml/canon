# frozen_string_literal: true

module Canon
  # Base error class for the document package lane (moxml/canon#457):
  # OOXML, ODF and EPUB ZIP containers. Malformed containers, unsupported
  # ZIP features, unsafe entry paths and unparseable manifest or content
  # parts raise subclasses. Size-limit violations (part count, total
  # uncompressed size, compression ratio) raise
  # {Canon::SizeLimitExceededError} with a `:package_*` limit type.
  class PackageError < Error; end

  module Package
    # Raised when the input is a ZIP archive but is neither an OOXML
    # (no `[Content_Types].xml`), an ODF (`mimetype`
    # `application/vnd.oasis.opendocument.*`) nor an EPUB (`mimetype`
    # `application/epub+zip`) package.
    class UnsupportedPackageError < PackageError; end

    # Raised when the ZIP container is structurally malformed: not a ZIP
    # archive, a truncated central directory or local header, a bad
    # signature, a CRC32 mismatch, truncated entry data, or an inflated
    # size that disagrees with the central directory.
    class MalformedPackageError < PackageError; end

    # Raised for ZIP features the pure-Ruby package reader deliberately
    # does not support: encrypted entries, compression methods other
    # than stored (0) and deflate (8), multi-disk archives and entry
    # names that are not decodable as UTF-8 or CP437.
    class UnsupportedZipFeatureError < PackageError; end

    # Raised when an entry path is unsafe or ambiguous: an absolute path,
    # a backslash, a drive letter, a NUL byte, a `.` or `..` segment
    # (zip-slip), or a duplicate entry name. The reader never extracts
    # to the filesystem, so this is a contract check on the entry set,
    # not an extraction guard.
    class UnsafeEntryError < PackageError; end

    # Raised when an XML or (X)HTML part cannot be decoded or
    # canonicalized, or when a semantic part comparison cannot parse its
    # inputs.
    class PartParseError < PackageError; end

    # Raised when a DOCX package input is not a DOCX, lacks its
    # `word/document.xml` part, or cannot be rendered as tracked
    # changes.
    class InvalidDocxError < PackageError; end

    # Raised when an XLSX workbook package is structurally invalid: not
    # a spreadsheet package, no workbook or sheet part, an unresolved
    # sheet relationship, duplicate sheet names, malformed cells,
    # unknown cell types or out-of-range shared-string/style indexes.
    class InvalidWorkbookError < PackageError; end
  end
end
