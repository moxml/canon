# frozen_string_literal: true

module Canon
  # Base error class for Canon gem
  class Error < StandardError; end

  # Error raised when attempting to compare different formats
  class CompareFormatMismatchError < Error
    # Initialize a new CompareFormatMismatchError
    #
    # @param format1 [Symbol] The first format
    # @param format2 [Symbol] The second format
    def initialize(format1, format2)
      super("Cannot compare different formats: #{format1} vs #{format2}")
    end
  end

  # Error raised when input validation fails
  #
  # This error is raised when input (XML, HTML, JSON, YAML) is malformed
  # or fails validation checks. It includes detailed information about
  # the error location and nature.
  class ValidationError < Error
    attr_reader :format, :line, :column, :details

    # Initialize a new ValidationError
    #
    # @param message [String] The error message
    # @param format [Symbol] The format being validated (:xml, :html, :json,
    #   :yaml)
    # @param line [Integer, nil] The line number where the error occurred
    # @param column [Integer, nil] The column number where the error occurred
    # @param details [String, nil] Additional details about the error
    def initialize(message, format:, line: nil, column: nil, details: nil)
      @format = format
      @line = line
      @column = column
      @details = details
      super(build_message(message))
    end

    private

    # Build a detailed error message with location information
    #
    # @param msg [String] The base error message
    # @return [String] The formatted error message
    def build_message(msg)
      parts = ["#{format.to_s.upcase} Validation Error: #{msg}"]
      parts << "  Line: #{line}" if line
      parts << "  Column: #{column}" if column
      parts << "  Details: #{details}" if details
      parts.join("\n")
    end
  end

  # Error raised when input exceeds size limits
  #
  # This error is raised when input files or trees exceed configured size
  # limits to prevent performance issues or hangs.
  class SizeLimitExceededError < Error
    attr_reader :limit_type, :actual, :limit

    # Initialize a new SizeLimitExceededError
    #
    # @param limit_type [Symbol] The type of limit exceeded (:file_size,
    #   :node_count, :diff_lines, :document_depth, :entity_expansion,
    #   :cbor_depth, :cbor_nodes, :rdfc_quads, :rdfc_depth,
    #   :jsonld_depth, :jsonld_nodes, :jsonld_quads, :jsonld_context_depth,
    #   :multidoc_documents, :jsonl_lines, :jsonl_record_bytes)
    # @param actual [Integer] The actual size that exceeded the limit
    # @param limit [Integer] The configured limit
    def initialize(limit_type, actual, limit)
      @limit_type = limit_type
      @actual = actual
      @limit = limit
      super(build_message)
    end

    private

    # Build a descriptive error message
    #
    # @return [String] The formatted error message
    def build_message
      case limit_type
      when :file_size
        "File size (#{format_bytes(actual)}) exceeds limit (#{format_bytes(limit)}). " \
        "Increase limit via CANON_MAX_FILE_SIZE or config.diff.max_file_size"
      when :node_count
        "Tree node count (#{actual}) exceeds limit (#{limit}). " \
        "Increase limit via CANON_MAX_NODE_COUNT or config.diff.max_node_count"
      when :diff_lines
        "Diff output (#{actual} lines) exceeds limit (#{limit} lines). " \
        "Output truncated. Increase limit via CANON_MAX_DIFF_LINES or config.diff.max_diff_lines"
      when :document_depth
        detail = actual ? "Document nesting depth (#{actual})" : "Document nesting depth"
        "#{detail} exceeds limit (#{limit}). " \
          "Increase limit via CANON_MAX_DEPTH or config.diff.max_depth"
      when :entity_expansion
        if actual && limit
          "XML entity expansion (#{actual} bytes) exceeds limit (#{limit} bytes). " \
            "Increase limit via CANON_MAX_FILE_SIZE or config.diff.max_file_size"
        else
          "XML entity expansion exceeds the engine entity-amplification limit; " \
            "reduce the internal-entity nesting"
        end
      when :cbor_depth, :cbor_nodes, :toml_depth, :toml_nodes,
           :cborld_depth, :cborld_context_depth
        "#{limit_type} (#{actual}) exceeds limit (#{limit})"
      when :rdfc_quads
        "N-Quads quad count (#{actual}) exceeds the RDFC-1.0 limit (#{limit})"
      when :rdfc_depth
        "Hash N-Degree Quads recursion depth (#{actual}) exceeds limit (#{limit})"
      when :rdf_patch_operations
        "RDF Patch operation count (#{actual}) exceeds limit (#{limit})"
      when :rdf_patch_bytes
        "RDF Patch output size (#{actual} bytes) exceeds limit (#{limit} bytes)"
      when :multidoc_documents
        "YAML multi-document stream document count (#{actual}) exceeds limit (#{limit})"
      when :jsonl_lines
        "JSON Lines record count (#{actual}) exceeds limit (#{limit})"
      when :jsonl_record_bytes
        "JSON Lines record size (#{actual} bytes) exceeds limit (#{limit} bytes)"
      else
        "Size limit exceeded: #{limit_type} (#{actual} > #{limit})"
      end
    end

    # Format bytes into human-readable size
    #
    # @param bytes [Integer] Size in bytes
    # @return [String] Formatted size string
    def format_bytes(bytes)
      if bytes < 1024
        "#{bytes} bytes"
      elsif bytes < 1_048_576
        "#{(bytes / 1024.0).round(2)} KB"
      else
        "#{(bytes / 1_048_576.0).round(2)} MB"
      end
    end
  end

  # Error raised when a Ractor-unsafe engine is used outside the main
  # Ractor.
  #
  # Nokogiri's C extension is not Ractor-safe (libxml2 global state), so
  # the CANON_XML_BACKEND=nokogiri engine and every Nokogiri-based lane
  # (the residual HTML roles) are main-Ractor-only by construction: a
  # worker Ractor reaching them dies inside the extension with
  # Ractor::UnsafeError. Canon raises this instead, naming the engine and
  # the worker-safe alternative (moxml + leptris).
  class RactorUnsafeEngineError < Error; end

  # Error raised when a patch cannot be applied (RFC 6902 / RFC 5261):
  # a pointer that does not resolve, an index out of range, a failed
  # `test` operation, or a malformed operation. The failing operation
  # is carried as `op`.
  class PatchError < Error
    attr_reader :op

    def initialize(message, operation: nil)
      @op = operation
      super(message)
    end
  end

  # Error raised when two documents cannot be expressed as a patch of
  # the requested format: an RFC 7396 merge patch cannot carry a null
  # value (null is its delete operator), and a YAML mapping whose keys
  # share a pointer spelling has no unambiguous RFC 6901 form.
  class PatchUnrepresentableError < Error; end

  # Base error class for the deterministic CBOR lane (RFC 8949
  # Section 4.2.1, moxml/canon#445): malformed input, duplicate map
  # keys, non-deterministic input and unencodable models. The CBOR
  # hazard limits raise {SizeLimitExceededError} with limit_type
  # :cbor_depth or :cbor_nodes.
  class CborError < Error; end

  # Error raised when CBOR input is malformed: a truncated item, invalid
  # UTF-8 in a text string, reserved additional information, a reserved
  # simple value, a break stop code outside an indefinite-length item,
  # or trailing bytes.
  class CborParseError < CborError
    def initialize(message)
      super("CBOR parse error: #{message}")
    end
  end

  # Error raised when a CBOR map repeats a key: two keys encode to
  # identical deterministic bytes.
  class CborDuplicateKeyError < CborError
    def initialize(key)
      super("CBOR duplicate map key: #{key}")
    end
  end

  # Error raised when CBOR input is valid CBOR but not deterministically
  # encoded (indefinite-length item, non-preferred argument or
  # floating-point encoding, or unsorted map keys).
  class CborNotDeterministicError < CborError
    def initialize(message)
      super("CBOR not deterministically encoded: #{message}")
    end
  end

  # Error raised when a CBOR value model cannot be deterministically
  # encoded (a reserved simple value 24..=31).
  class CborEncodeError < CborError
    def initialize(message)
      super("CBOR encode error: #{message}")
    end
  end

  # Error raised when an N-Quads document is malformed on the RDFC-1.0
  # lane: a violation of the strict RDF 1.1 N-Quads grammar. The message
  # carries the 1-based `line` and `column` of the offending token
  # ("line N, column M: ...").
  class NQuadsParseError < Error
    attr_reader :line, :column

    # @param message [String] the full diagnostic message
    # @param line [Integer, nil] 1-based line number
    # @param column [Integer, nil] 1-based column number
    def initialize(message, line: nil, column: nil)
      @line = line
      @column = column
      super(message)
    end
  end

  # Error raised when RDFC-1.0 canonicalization cannot complete for a
  # well-formed N-Quads dataset: the Hash N-Degree Quads work budget
  # (the dataset poisoning defense) is exhausted, or an unsupported
  # hash algorithm is requested.
  class RdfcError < Error; end

  # Error raised when an RDF Patch or SPARQL Update cannot be generated
  # or applied (malformed patch line, refused blank-node operation, or
  # invalid option).
  class RdfPatchError < Error; end

  # Error raised when JSON-LD processing refuses a document: a malformed
  # expanded value object, an invalid keyword combination, an unsupported
  # term definition, a non-finite JSON number, or any other
  # specification-defined expansion or toRDF error (moxml/canon#486).
  class JsonLdError < Error; end

  # Error raised when a JSON-LD remote context (`@context` URL or
  # `@import`) is refused: the resolved URL is not available from the
  # static context loader (`contexts:`) and no explicit resolver supplied
  # it, or its document is not a valid context. Canon performs no network
  # access.
  class JsonLdRemoteContextError < JsonLdError; end

  # Base error class for the CBOR-LD 1.0 lane (moxml/canon#528).
  #
  # `code` carries the specification error code when the failure maps to
  # one (for example `ERR_UNKNOWN_COMPRESSED_VALUE` or
  # `ERR_UNSUPPORTED_CODEC`), so callers can dispatch on the code as well
  # as the Ruby class.
  class CborLdError < Error
    attr_reader :code

    # @param message [String] the diagnostic message
    # @param code [String, nil] the specification error code
    def initialize(message, code: nil)
      @code = code
      super(message)
    end
  end

  # Error raised when a CBOR-LD payload is not tagged with tag 51997
  # (`0xCB1D`) or carries another tag (`ERR_NON_CBOR_LD_TAG`).
  class CborLdTagError < CborLdError; end

  # Error raised when a CBOR-LD payload's structure or CBOR encoding is
  # malformed (`ERR_INVALID_PAYLOAD_STRUCTURE`): malformed CBOR, a tag
  # content that is not `[unsigned integer registry entry ID, document]`,
  # a non-map/non-array document, a nested CBOR tag, a non-finite number,
  # or a decoded value with no JSON-LD representation (byte sequences,
  # non-string map keys).
  class CborLdMalformedPayloadError < CborLdError; end

  # Error raised when a JSON-LD document passed to {Canon::Cborld.encode}
  # is not a valid JSON-LD document (`ERR_INVALID_DOCUMENT`): malformed
  # JSON text, duplicate JSON keys, a scalar top level, or a Ruby value
  # outside the JSON data model.
  class CborLdInvalidDocumentError < CborLdError; end

  # Error raised when a CBOR-LD Registry Entry cannot be resolved or
  # parsed (`ERR_UNKNOWN_REGISTRY_ENTRY`, `ERR_INVALID_REGISTRY_ENTRY`,
  # `ERR_REGISTRY_ENTRY_MISMATCH`, `ERR_MISSING_TYPE_TABLE`).
  class CborLdRegistryError < CborLdError; end

  # Error raised when the CBOR-LD Registry Entry ID carried by a payload
  # (or requested for encoding) is not present in the supplied registry.
  class CborLdUnknownRegistryEntryError < CborLdRegistryError; end

  # Error raised when a processing model names a codec the implementation
  # does not support (`ERR_UNSUPPORTED_CODEC`).
  class CborLdUnsupportedCodecError < CborLdError; end

  # Error raised for context failures: an undefined compressed context
  # (`ERR_UNDEFINED_COMPRESSED_CONTEXT`), an invalid encoded context
  # (`ERR_INVALID_ENCODED_CONTEXT`), a refused remote context
  # (`ERR_REMOTE_CONTEXT_REFUSED`), or a malformed context document.
  class CborLdInvalidContextError < CborLdError; end

  # Error raised when a payload carries an unknown term identifier
  # (`ERR_UNKNOWN_CBORLD_TERM_ID`).
  class CborLdUnknownTermError < CborLdError; end

  # Error raised when a compressed or typed value cannot be decoded or
  # encoded (`ERR_UNKNOWN_COMPRESSED_VALUE`, `ERR_UNSUPPORTED_JSON_TYPE`,
  # `ERR_COMPRESSION_VALUE_TOO_LARGE`).
  class CborLdUnknownValueError < CborLdError; end

  # Error raised for an invalid JSON-LD term definition
  # (`ERR_INVALID_TERM_DEFINITION`) or a protected term redefinition
  # (`ERR_PROTECTED_TERM_REDEFINITION`).
  class CborLdTermDefinitionError < CborLdError; end
  # Base error class for the TOML canonicalization lane (moxml/canon#444).
  class TomlError < Error; end

  # Error raised when a TOML document is malformed: the teptris engine
  # refused the input (TOML 1.1 grammar or semantic violation). The
  # message carries the engine diagnostic with its 1-based position
  # ("... (line N, column M)").
  class TomlParseError < TomlError
    attr_reader :line, :column

    # @param message [String] the full diagnostic message
    # @param line [Integer, nil] 1-based line number
    # @param column [Integer, nil] 1-based column number
    def initialize(message, line: nil, column: nil)
      @line = line
      @column = column
      super(message)
    end
  end

  # Error raised when the TOML engine is unavailable: the TOML lane
  # requires the `teptris` gem (the libteptris TOML 1.1 binding), loaded
  # lazily on first use.
  class TomlUnavailableError < TomlError; end

  # Error raised when a record of a JSON Lines / NDJSON stream is
  # malformed, blank, or not valid UTF-8 (moxml/canon#447). Carries the
  # 1-based `line` of the failing record and the underlying `reason`
  # (the JCS refusal). The message is "JSON Lines parse error on line
  # N: reason".
  class JsonlParseError < Error
    attr_reader :line, :reason

    # @param line [Integer] 1-based line number of the failing record
    # @param reason [String] the underlying refusal message
    def initialize(line, reason)
      @line = line
      @reason = reason
      super("JSON Lines parse error on line #{line}: #{reason}")
    end
  end

  # Base error class for the PDF text extraction lane (moxml/canon#537).
  class PdfError < Error; end

  # Raised when a PDF document is structurally malformed: no `%PDF-`
  # header, missing `%%EOF`, truncated or unexpected tokens, invalid
  # stream lengths, a missing catalog/pages tree or a page tree cycle.
  class MalformedPdfError < PdfError; end

  # Raised when a PDF document is encrypted (`/Encrypt` in a trailer or
  # cross-reference stream dictionary).
  class EncryptedPdfError < PdfError; end

  # Raised when a PDF document uses a feature outside the text
  # extraction scope: an unsupported stream filter or predictor, a
  # composite (Type0) font without a ToUnicode CMap or an unsupported
  # font encoding.
  class UnsupportedPdfError < PdfError; end

  # Raised when an input PDF, decoded stream, extracted page count or
  # extracted text exceeds the configured limits.
  class PdfSizeLimitError < PdfError; end
end
