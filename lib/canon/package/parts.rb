# frozen_string_literal: true

require "openssl"

module Canon
  module Package
    # Part classification, text decoding and the per-part canonical
    # digest of a package (moxml/canon#457).
    #
    # * XML-family parts (`.xml`, `.rels`, `.opf`, `.ncx`, `.rdf`,
    #   `.svg`, `.vml`) digest their Canonical XML 1.1 form (the
    #   {Canon::Digest} XML lane).
    # * (X)HTML content documents (`.xhtml`, `.html`, `.htm`) digest
    #   canon's HTML canonical form (the {Canon::Digest} HTML lane — the
    #   whitespace-law form with sorted attributes).
    # * Every other part (media, fonts, `mimetype`, unknown extensions)
    #   is hashed raw: the digest of its uncompressed bytes.
    #
    # Extension matching is case-insensitive. A part whose content is
    # not decodable or canonicalizable raises
    # {Canon::Package::PartParseError} — there is no silent raw
    # fallback, so a malformed XML part can never hide behind a raw
    # digest.
    module Parts
      XML_FORMAT = :xml
      HTML_FORMAT = :html
      RAW_FORMAT = :raw

      HTML_EXTENSIONS = %w[.xhtml .html .htm].freeze
      XML_EXTENSIONS = %w[.xml .rels .opf .ncx .rdf .svg .vml].freeze

      # Extension to media type fallback used only when no package
      # manifest (OOXML Content_Types, ODF manifest, EPUB OPF) declares
      # the part's content type. `nil` means unknown.
      MEDIA_TYPES = {
        ".xml" => "application/xml",
        ".rels" => "application/vnd.openxmlformats-package.relationships+xml",
        ".xhtml" => "application/xhtml+xml",
        ".html" => "text/html",
        ".htm" => "text/html",
        ".css" => "text/css",
        ".js" => "application/javascript",
        ".json" => "application/json",
        ".txt" => "text/plain",
        ".png" => "image/png",
        ".jpg" => "image/jpeg",
        ".jpeg" => "image/jpeg",
        ".gif" => "image/gif",
        ".svg" => "image/svg+xml",
        ".bmp" => "image/bmp",
        ".tif" => "image/tiff",
        ".tiff" => "image/tiff",
        ".emf" => "image/x-emf",
        ".wmf" => "image/x-wmf",
        ".webp" => "image/webp",
        ".ttf" => "font/ttf",
        ".otf" => "font/otf",
        ".woff" => "font/woff",
        ".woff2" => "font/woff2",
        ".ncx" => "application/x-dtbncx+xml",
        ".opf" => "application/oebps-package+xml",
        ".rdf" => "application/rdf+xml",
        ".mp3" => "audio/mpeg",
        ".mp4" => "video/mp4",
        ".pdf" => "application/pdf",
        ".bin" => "application/octet-stream",
      }.freeze

      BOM_UTF8 = "\xEF\xBB\xBF".b.freeze
      BOM_UTF16LE = "\xFF\xFE".b.freeze
      BOM_UTF16BE = "\xFE\xFF".b.freeze
      UTF16LE_OPEN = "<\x00".b.freeze
      UTF16BE_OPEN = "\x00<".b.freeze
      XML_DECL_ENCODING =
        /\A<\?xml[^>]*encoding\s*=\s*["']([A-Za-z0-9._-]+)["']/

      module_function

      # @param path [String] the part path
      # @return [Symbol] `:xml`, `:html` or `:raw`
      def format_for(path)
        extension = extension_for(path).downcase
        return HTML_FORMAT if HTML_EXTENSIONS.include?(extension)
        return XML_FORMAT if XML_EXTENSIONS.include?(extension)

        RAW_FORMAT
      end

      # The lower-case extension (with its leading dot) used for the
      # format and media-type tables. A dot-prefixed basename with no
      # other dot — the OOXML root relationships part `_rels/.rels` —
      # is treated as its own extension.
      #
      # @param path [String] the part path
      # @return [String] the extension, or "" when there is none
      def extension_for(path)
        base = File.basename(path)
        extension = File.extname(base)
        return extension unless extension.empty?

        base.start_with?(".") && base.length > 1 ? base : ""
      end

      # @param path [String] the part path
      # @return [String, nil] the extension-fallback media type
      def media_type_for(path)
        return "text/plain" if path == "mimetype"

        MEDIA_TYPES[extension_for(path).downcase]
      end

      # Digest one part's uncompressed bytes under the lane its format
      # selects.
      #
      # @param content [String] the uncompressed part bytes
      # @param format [Symbol] `:xml`, `:html` or `:raw`
      # @param algorithm [String] any OpenSSL digest name
      # @param path [String] the part path (diagnostics)
      # @return [String] the lowercase hex digest
      def digest_bytes(content, format, algorithm, path)
        case format
        when XML_FORMAT, HTML_FORMAT
          text = decode_text(content, path)
          canonical_digest(text, format, algorithm, path)
        else
          OpenSSL::Digest.new(algorithm).hexdigest(content)
        end
      end

      # Decode part bytes to a UTF-8 String for the text canonicalizers.
      # Handles UTF-8 (with or without BOM), UTF-16 with a BOM or the
      # BOM-less `<\0` / `\0<` shape, and an XML declaration naming any
      # encoding Ruby knows. Invalid text raises {PartParseError}.
      #
      # @param bytes [String] the part bytes
      # @param path [String] the part path (diagnostics)
      # @return [String] UTF-8 text
      def decode_text(bytes, path)
        raw = bytes.b
        if raw.start_with?(BOM_UTF8)
          raw.byteslice(3..).force_encoding(Encoding::UTF_8)
        elsif raw.start_with?(BOM_UTF16LE)
          transcode(raw.byteslice(2..), Encoding::UTF_16LE, path)
        elsif raw.start_with?(BOM_UTF16BE)
          transcode(raw.byteslice(2..), Encoding::UTF_16BE, path)
        elsif raw.start_with?(UTF16LE_OPEN)
          transcode(raw, Encoding::UTF_16LE, path)
        elsif raw.start_with?(UTF16BE_OPEN)
          transcode(raw, Encoding::UTF_16BE, path)
        else
          decode_utf8_or_declared(raw, path)
        end
      end

      # @param raw [String] binary part bytes
      # @param path [String] the part path (diagnostics)
      # @return [String] UTF-8 text
      def decode_utf8_or_declared(raw, path)
        text = raw.dup.force_encoding(Encoding::UTF_8)
        return text if text.valid_encoding?

        declaration = XML_DECL_ENCODING.match(raw.byteslice(0, 256).to_s)
        unless declaration
          raise PartParseError,
                "part #{path.inspect} is not valid UTF-8 and declares no " \
                "text encoding"
        end

        begin
          encoding = Encoding.find(declaration[1])
        rescue ArgumentError
          raise PartParseError,
                "part #{path.inspect} declares unknown encoding " \
                "#{declaration[1].inspect}"
        end
        transcode(raw, encoding, path)
      end

      def transcode(bytes, encoding, path)
        bytes.dup.force_encoding(encoding).encode(Encoding::UTF_8)
      rescue EncodingError => e
        raise PartParseError,
              "cannot decode part #{path.inspect} as #{encoding.name}: " \
              "#{e.message}"
      end

      def canonical_digest(text, format, algorithm, path)
        Canon::Digest.digest(text, format, algorithm: algorithm)
      rescue StandardError => e
        raise PartParseError,
              "cannot canonicalize part #{path.inspect}: " \
              "#{e.class}: #{e.message}"
      end
    end
  end
end
