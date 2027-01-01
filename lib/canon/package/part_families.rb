# frozen_string_literal: true

module Canon
  module Package
    # Classifies package parts into stable families for part-diff depth
    # (moxml/canon#536): content types, relationships, media, fonts,
    # embedded objects, document content, styles, metadata and other.
    module PartFamilies
      CONTENT_TYPES_PATH = "[Content_Types].xml"

      FAMILIES = %i[
        content_types relationships media font embedded document styles
        metadata other
      ].freeze

      MEDIA_EXTENSIONS = %w[
        .png .jpg .jpeg .gif .bmp .tif .tiff .webp .svg .emf .wmf .ico
        .mp3 .mp4 .wav .avi .mov .webm .ogg
      ].freeze

      FONT_EXTENSIONS = %w[
        .ttf .otf .woff .woff2 .ttc .eot
      ].freeze

      EMBEDDED_EXTENSIONS = %w[
        .bin .ole .doc .docx .xls .xlsx .ppt .pptx .pdf
      ].freeze

      DOCUMENT_PATHS = %w[
        word/document.xml content.xml xl/workbook.xml ppt/presentation.xml
      ].freeze

      module_function

      # Returns the family symbol for a part path and resolved content
      # type: one of {FAMILIES}.
      def family_for(path, content_type = nil)
        normalized = path.to_s
        lower = normalized.downcase
        mime = content_type.to_s.downcase
        extension = File.extname(lower)

        return :content_types if normalized == CONTENT_TYPES_PATH
        return :relationships if lower.end_with?(".rels")
        return :embedded if embedded?(lower, mime, extension)
        return :font if font?(lower, mime, extension)
        return :media if media?(lower, mime, extension)
        return :document if document?(lower)
        return :styles if styles?(lower)
        return :metadata if metadata?(lower)

        :other
      end

      def embedded?(lower, mime, extension)
        lower.include?("/embeddings/") ||
          lower.include?("/objects/") ||
          lower.start_with?("object ") ||
          EMBEDDED_EXTENSIONS.include?(extension) ||
          mime.include?("oleobject") ||
          mime == "application/vnd.openxmlformats-officedocument." \
                  "oleobject"
      end

      def font?(lower, mime, extension)
        lower.include?("/fonts/") ||
          FONT_EXTENSIONS.include?(extension) ||
          mime.start_with?("font/") ||
          mime.include?("x-font")
      end

      def media?(lower, mime, extension)
        lower.include?("/media/") ||
          lower.include?("/pictures/") ||
          MEDIA_EXTENSIONS.include?(extension) ||
          mime.start_with?("image/", "audio/", "video/")
      end

      def document?(lower)
        DOCUMENT_PATHS.include?(lower) || lower.end_with?(".xhtml")
      end

      def styles?(lower)
        lower.end_with?("styles.xml", ".css")
      end

      def metadata?(lower)
        lower.start_with?("docprops/") ||
          lower == "meta.xml" ||
          lower == "mimetype" ||
          lower.end_with?(".opf", ".ncx")
      end
    end
  end
end
