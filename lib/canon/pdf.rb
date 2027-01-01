# frozen_string_literal: true

require "pathname"
require "stringio"

module Canon
  # Pure-Ruby PDF text extraction and word-level diff lane
  # (moxml/canon#537).
  #
  # {Pdf.extract} reads a non-encrypted PDF document directly (no
  # third-party PDF library), decodes page content streams, extracts
  # positioned text into a {Document} of {Page} objects and refuses
  # malformed, encrypted or out-of-scope documents safely. {Pdf.diff}
  # (and {Document#word_diff}) feeds the extracted text through
  # {Canon::Redline.word_diff} and returns a deterministic
  # {DiffResult} with the word-level edit script, insertions/deletions
  # and inline HTML redline fragment.
  module Pdf
    autoload :ContentExtractor, "canon/pdf/content_extractor"
    autoload :DiffResult, "canon/pdf/diff_result"
    autoload :Document, "canon/pdf/document"
    autoload :Font, "canon/pdf/font"
    autoload :Name, "canon/pdf/scanner"
    autoload :Page, "canon/pdf/page"
    autoload :Parser, "canon/pdf/parser"
    autoload :PdfStream, "canon/pdf/stream"
    autoload :Ref, "canon/pdf/scanner"
    autoload :Scanner, "canon/pdf/scanner"

    # Input PDF size limit (50 MiB).
    DEFAULT_MAX_PDF_BYTES = 50 * 1024 * 1024

    # Decoded stream size limit (10 MiB).
    DEFAULT_MAX_STREAM_BYTES = 10 * 1024 * 1024

    # Extracted text size limit (10 MiB).
    DEFAULT_MAX_TEXT_BYTES = 10 * 1024 * 1024

    # Extracted page count limit.
    DEFAULT_MAX_PAGES = 10_000

    module_function

    # Extract the text model of a PDF document.
    #
    # @param input [String, Pathname, StringIO, IO] PDF bytes, path or IO
    # @param max_pdf_bytes [Integer] input size limit
    # @param max_stream_bytes [Integer] decoded stream size limit
    # @param max_text_bytes [Integer] extracted text size limit
    # @param max_pages [Integer] extracted page count limit
    # @return [Document] the extracted page text model
    def extract(input, max_pdf_bytes: DEFAULT_MAX_PDF_BYTES,
                max_stream_bytes: DEFAULT_MAX_STREAM_BYTES,
                max_text_bytes: DEFAULT_MAX_TEXT_BYTES,
                max_pages: DEFAULT_MAX_PAGES)
      validate_limits!(max_pdf_bytes, max_stream_bytes, max_text_bytes,
                       max_pages)
      bytes = read_input(input)
      validate_pdf_bytes!(bytes, max_pdf_bytes)
      parser = Parser.new(bytes, max_stream_bytes: max_stream_bytes)
      document = parser.parse_document(max_pages: max_pages,
                                       max_text_bytes: max_text_bytes)
      validate_text_size!(document, max_text_bytes)
      document
    end

    # Alias for {extract}.
    #
    # @param input [String, Pathname, StringIO, IO] PDF bytes, path or IO
    # @param options [Hash] extraction options passed to {extract}
    # @return [Document] the extracted page text model
    def parse(input, **options)
      extract(input, **options)
    end

    # Alias for {extract}.
    #
    # @param input [String, Pathname, StringIO, IO] PDF bytes, path or IO
    # @param options [Hash] extraction options passed to {extract}
    # @return [Document] the extracted page text model
    def document(input, **options)
      extract(input, **options)
    end

    # Word-level diff of two PDF documents (or already extracted
    # {Document} models).
    #
    # @param before [String, Pathname, StringIO, IO, Document] the first
    #   PDF or document
    # @param after [String, Pathname, StringIO, IO, Document] the second
    #   PDF or document
    # @param limits [Hash] extraction options
    # @return [DiffResult] the deterministic word-level diff
    def diff(before, after, **limits)
      first = before.is_a?(Document) ? before : extract(before, **limits)
      second = after.is_a?(Document) ? after : extract(after, **limits)
      first.word_diff(second)
    end

    def validate_limits!(max_pdf_bytes, max_stream_bytes, max_text_bytes,
                         max_pages)
      limits = {
        max_pdf_bytes: max_pdf_bytes,
        max_stream_bytes: max_stream_bytes,
        max_text_bytes: max_text_bytes,
        max_pages: max_pages,
      }
      limits.each do |name, value|
        next if value.is_a?(Integer) && value.positive?

        raise ArgumentError,
              "#{name} must be a positive Integer (got #{value.inspect})"
      end
    end

    def read_input(input)
      case input
      when Pathname then read_file(input.to_s)
      when String then read_string(input)
      when StringIO, IO then read_io(input)
      else
        raise PdfError, "unsupported PDF input: #{input.class}"
      end
    end

    def read_string(value)
      bytes = value.b
      header_at = bytes.index("%PDF-".b)
      return bytes if header_at && header_at < 1024
      return read_file(value) if File.file?(value)

      bytes
    end

    def read_file(path)
      File.binread(path)
    rescue SystemCallError => e
      raise PdfError, "cannot read PDF file #{path.inspect}: #{e.message}"
    end

    def read_io(io)
      data = io.read
      raise PdfError, "PDF input returned no bytes" if data.nil?

      data.b
    end

    def validate_pdf_bytes!(bytes, max_pdf_bytes)
      if bytes.bytesize > max_pdf_bytes
        raise PdfSizeLimitError,
              "PDF input exceeds #{max_pdf_bytes} bytes"
      end
      unless bytes.byteslice(0, 1024).to_s.include?("%PDF-".b)
        raise MalformedPdfError, "missing PDF header"
      end

      header = bytes.byteslice(0, 1024).to_s
      unless header.match?(/%PDF-\d\.\d/n)
        raise MalformedPdfError, "malformed PDF header"
      end

      tail = bytes.byteslice([bytes.bytesize - 2048, 0].max,
                             [bytes.bytesize, 2048].min).to_s
      return if tail.include?("%%EOF".b)

      raise MalformedPdfError, "missing PDF %%EOF marker"
    end

    def validate_text_size!(document, max_text_bytes)
      total = document.pages.sum { |page| page.text.bytesize }
      return if total <= max_text_bytes

      raise PdfSizeLimitError,
            "extracted text exceeds #{max_text_bytes} bytes"
    end
  end
end
