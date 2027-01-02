# frozen_string_literal: true

require "openssl"

module Canon
  module Multidoc
    # YAML multi-document stream canonicalization (moxml/canon#447): every
    # document of a `---`-separated stream, canonicalized by the
    # single-document YAML canonicalizer
    # ({Canon::Formatters::YamlFormatter}: key sort + engine dump bytes).
    #
    # Document boundaries follow the moxml YAML face's stream parser
    # (`Moxml::YAML.parse_stream`):
    #
    # * a document-less stream (empty, whitespace-only, or comments only)
    #   yields zero documents and the empty canonical stream (`""`);
    # * a bare `---` (or `...`-terminated empty document) is one null
    #   document (`--- \n`);
    # * a trailing `---` opens one more null document;
    # * document-end markers (`...`) are input syntax only and never
    #   appear in the canonical stream;
    # * every document is canonicalized with the single-document YAML
    #   canonicalizer, whose output already starts with `---` and ends
    #   with `\n`.
    #
    # The canonical stream is the concatenation of the per-document
    # canonical forms, so a one-document stream is byte-identical to
    # `Canon.format_yaml(input)` and its digest equals
    # `Canon.digest_yaml(input)`. The output is idempotent, and input
    # line endings (`\r\n` and lone `\r`) normalize to `\n` before
    # parsing, matching the canon-rs lane.
    #
    # Hazard limit: more than {Canon::Multidoc::MAX_DOCUMENTS} documents
    # raises {Canon::SizeLimitExceededError} (`limit_type:
    # :multidoc_documents`); override per call with `max_documents:`.
    #
    # The canon-rs native engine ({Canon::Native.yaml_multidoc_canonical_form},
    # {Canon::Native.yaml_multidoc_canonical_digest},
    # {Canon::Native.yaml_multidoc_digests},
    # {Canon::Native.yaml_multidoc_equivalent}) serves as the fast path
    # when the magnus extension is loaded, the input is a valid UTF-8
    # String and `max_documents:` is the default; `native: false` forces
    # the pure-Ruby lane, `native: true` forces the native lane, and
    # `native: :auto` (the default) uses native when available. Any
    # native failure falls back to the pure-Ruby lane for `:auto`, so
    # refusals keep this library's exception classes and messages.
    module Yaml
      module_function

      # Canonical YAML multi-document stream: the concatenation of every
      # document's single-document canonical form.
      #
      # @param input [String] the YAML stream text
      # @param max_documents [Integer] the document-count hazard limit
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [String] the canonical stream ("" for zero documents)
      # @raise [Canon::ValidationError] when a document is malformed
      # @raise [Canon::SizeLimitExceededError] past max_documents
      def canonical_form(input, max_documents: MAX_DOCUMENTS, native: :auto)
        ok, value = native_attempt(
          native, native_eligible?(input, max_documents)
        ) do
          Canon::Native.yaml_multidoc_canonical_form(input)
        end
        return value if ok

        canonical_documents(input, max_documents: max_documents).join
      end

      # Lowercase hex digest of the canonical YAML multi-document stream.
      #
      # @param input [String] the YAML stream text
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param max_documents [Integer] the document-count hazard limit
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [String] the hex digest of the canonical stream
      # @raise [Canon::ValidationError] when a document is malformed
      # @raise [Canon::SizeLimitExceededError] past max_documents
      def canonical_digest(input, algorithm: DEFAULT_ALGORITHM,
                           max_documents: MAX_DOCUMENTS, native: :auto)
        digest = OpenSSL::Digest.new(algorithm.to_s)
        if sha256_digest?(digest)
          ok, value = native_attempt(
            native, native_eligible?(input, max_documents)
          ) do
            Canon::Native.yaml_multidoc_canonical_digest(input)
          end
          return value if ok
        end
        digest.hexdigest(canonical_form(input, max_documents: max_documents,
                                               native: native))
      end

      # Per-document hex digests of each document's canonical form, in
      # stream order. For a one-document stream the single element equals
      # {canonical_digest}.
      #
      # @param input [String] the YAML stream text
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param max_documents [Integer] the document-count hazard limit
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [Array<String>] one hex digest per document
      # @raise [Canon::ValidationError] when a document is malformed
      # @raise [Canon::SizeLimitExceededError] past max_documents
      def digests(input, algorithm: DEFAULT_ALGORITHM,
                  max_documents: MAX_DOCUMENTS, native: :auto)
        digest = OpenSSL::Digest.new(algorithm.to_s)
        if sha256_digest?(digest)
          ok, value = native_attempt(
            native, native_eligible?(input, max_documents)
          ) do
            Canon::Native.yaml_multidoc_digests(input)
          end
          return value if ok
        end
        canonical_documents(input, max_documents: max_documents).map do |document|
          digest.hexdigest(document)
        end
      end

      # True when two YAML multi-document streams are equivalent:
      # document-count-aware comparison — the same number of documents
      # and the same canonical form for each corresponding document. A
      # two-document stream is never equivalent to a one-document stream.
      #
      # @param first [String] the first YAML stream
      # @param second [String] the second YAML stream
      # @param max_documents [Integer] the document-count hazard limit
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [Boolean]
      # @raise [Canon::ValidationError] when a document is malformed
      # @raise [Canon::SizeLimitExceededError] past max_documents
      def equivalent?(first, second, max_documents: MAX_DOCUMENTS,
                      native: :auto)
        eligible = native_eligible?(first, max_documents) &&
          native_eligible?(second, max_documents)
        ok, value = native_attempt(native, eligible) do
          Canon::Native.yaml_multidoc_equivalent(first, second)
        end
        return value if ok

        canonical_documents(first, max_documents: max_documents) ==
          canonical_documents(second, max_documents: max_documents)
      end

      # True when the native lane can serve +input+: a valid UTF-8 String
      # with the default document-count limit.
      # @api private
      def native_eligible?(input, max_documents)
        input.is_a?(String) &&
          max_documents == MAX_DOCUMENTS &&
          utf8_view(input).valid_encoding?
      end
      private_class_method :native_eligible?

      # Runs the native block when the engine option selects it. Returns
      # `[true, result]` on success; on a native failure returns
      # `[false, nil]` for `:auto` (the caller falls back to the
      # pure-Ruby lane for exact Ruby error semantics) and re-raises for
      # explicit `native: true`.
      def native_attempt(native, eligible)
        enabled = Canon::Native.enabled?(native)
        return [false, nil] unless eligible && enabled

        begin
          [true, yield]
        rescue StandardError
          raise if native == true

          [false, nil]
        end
      end
      private_class_method :native_attempt

      def sha256_digest?(digest)
        digest.name.to_s.downcase.delete("-") == "sha256"
      end
      private_class_method :sha256_digest?

      # The canonical form of every document of +input+, in stream order.
      # @api private
      def canonical_documents(input, max_documents:)
        documents = parse_documents(input)
        if documents.length > max_documents
          raise Canon::SizeLimitExceededError.new(
            :multidoc_documents, documents.length, max_documents
          )
        end

        documents.map { |document| canonical_document(document) }
      end
      private_class_method :canonical_documents

      # Parse the stream into its Ruby document values.
      # @api private
      def parse_documents(input)
        unless input.is_a?(String)
          raise Canon::Error, "YAML multi-document input must be a String"
        end
        unless utf8_view(input).valid_encoding?
          raise Canon::ValidationError.new("input is not valid UTF-8",
                                           format: :yaml)
        end

        Canon::YamlParsing.safe_load_stream(normalize_line_endings(input))
      rescue ::Psych::SyntaxError => e
        raise Canon::Validators::YamlValidator.validation_error(e)
      end
      private_class_method :parse_documents

      # The input seen as UTF-8 for the encoding check (a binary string
      # is checked on its bytes; other encodings must be UTF-8).
      # @api private
      def utf8_view(text)
        return text if text.encoding == Encoding::UTF_8

        text.dup.force_encoding(Encoding::UTF_8)
      end
      private_class_method :utf8_view

      # The single-document canonical form of a parsed document value.
      # @api private
      def canonical_document(document)
        Canon::YamlParsing.dump(
          Canon::Formatters::YamlFormatter.sort_yaml_keys(document),
        )
      end
      private_class_method :canonical_document

      # Normalize CRLF and lone CR line endings to LF (bytewise, so an
      # invalidly encoded input still reaches the engine's own error).
      # @api private
      def normalize_line_endings(text)
        return text unless text.include?("\r")

        encoding = text.encoding
        text.b.gsub(/\r\n?/n, "\n").force_encoding(encoding)
      end
      private_class_method :normalize_line_endings
    end
  end
end
