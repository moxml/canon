# frozen_string_literal: true

module Canon
  module Package
    # Package-family detection and manifest awareness: the OOXML
    # `[Content_Types].xml`, the ODF `META-INF/manifest.xml` and the
    # EPUB `META-INF/container.xml` -> OPF manifest. Content types are
    # resolved per part from the format's own manifest, with the
    # {Parts::MEDIA_TYPES} extension table as fallback.
    module Manifest
      CONTENT_TYPES_PATH = "[Content_Types].xml"
      ODF_MANIFEST_PATH = "META-INF/manifest.xml"
      EPUB_CONTAINER_PATH = "META-INF/container.xml"
      ODF_MIMETYPE_PREFIX = "application/vnd.oasis.opendocument."
      EPUB_MIMETYPE = "application/epub+zip"
      EPUB_OPF_MEDIA_TYPE = "application/oebps-package+xml"

      module_function

      # Detect the package family from container content.
      #
      # @param zip [Canon::Package::Zip] the parsed archive
      # @return [Symbol] `:ooxml`, `:odf` or `:epub`
      # @raise [UnsupportedPackageError] not a recognized package
      def detect(zip)
        mimetype = mimetype_value(zip)
        return :epub if mimetype == EPUB_MIMETYPE
        return :odf if mimetype&.start_with?(ODF_MIMETYPE_PREFIX)
        return :ooxml if zip.include?(CONTENT_TYPES_PATH)

        raise UnsupportedPackageError,
              "unrecognized package format: no #{CONTENT_TYPES_PATH} and no " \
              "ODF/EPUB mimetype"
      end

      # @param zip [Canon::Package::Zip] the parsed archive
      # @param format [Symbol] the detected package family
      # @return [Symbol, nil] the document kind (`:docx`, `:xlsx`,
      #   `:pptx`, `:odt`, `:ods`, `:odp`, `:epub`) or nil when the
      #   container does not identify one
      def subtype(zip, format)
        case format
        when :ooxml then ooxml_subtype(zip)
        when :odf then odf_subtype(zip)
        when :epub then :epub
        end
      end

      # @param zip [Canon::Package::Zip] the parsed archive
      # @param format [Symbol] the detected package family
      # @return [Hash{String => String}] part path to media type
      def content_types(zip, format)
        declared = case format
                   when :ooxml then ooxml_content_types(zip)
                   when :odf then odf_content_types(zip)
                   when :epub then epub_content_types(zip)
                   else {}
                   end
        zip.entries.each_with_object(declared) do |entry, map|
          next if map.key?(entry.name)

          fallback = Parts.media_type_for(entry.name)
          map[entry.name] = fallback if fallback
        end
      end

      # @param zip [Canon::Package::Zip] the parsed archive
      # @return [String, nil] the normalized `mimetype` entry content
      def mimetype_value(zip)
        return nil unless zip.include?("mimetype")

        zip.read("mimetype").b.strip.force_encoding(Encoding::UTF_8)
      end

      # --- OOXML ---

      def ooxml_content_types(zip)
        return {} unless zip.include?(CONTENT_TYPES_PATH)

        doc = parse_xml(zip, CONTENT_TYPES_PATH)
        defaults = {}
        overrides = {}
        each_element(doc.root) do |element|
          case element.name
          when "Default"
            extension = attribute(element, "Extension")
            type = attribute(element, "ContentType")
            defaults[extension.downcase] = type if extension && type
          when "Override"
            part = attribute(element, "PartName")
            type = attribute(element, "ContentType")
            overrides[normalize_part(part)] = type if part && type
          end
        end
        downcased = overrides.each_with_object({}) do |(path, type), map|
          map[path.downcase] = type
        end
        zip.entries.each_with_object({}) do |entry, result|
          type = overrides[entry.name] || downcased[entry.name.downcase] ||
            defaults[Parts.extension_for(entry.name)
              .delete_prefix(".").downcase]
          result[entry.name] = type if type
        end
      end

      def ooxml_subtype(zip)
        return :docx if zip.include?("word/document.xml")
        return :xlsx if zip.include?("xl/workbook.xml")
        return :pptx if zip.include?("ppt/presentation.xml")

        types = ooxml_content_types(zip).values
        return :docx if types.any? { |type| type.include?("wordprocessingml") }
        return :xlsx if types.any? { |type| type.include?("spreadsheetml") }
        return :pptx if types.any? { |type| type.include?("presentationml") }

        nil
      end

      # --- ODF ---

      def odf_content_types(zip)
        return {} unless zip.include?(ODF_MANIFEST_PATH)

        doc = parse_xml(zip, ODF_MANIFEST_PATH)
        each_element(doc.root).with_object({}) do |element, result|
          next unless element.name == "file-entry"

          full_path = attribute(element, "full-path")
          media_type = attribute(element, "media-type")
          next if full_path.nil? || media_type.nil? ||
            media_type.empty? || full_path == "/"

          result[normalize_part(full_path)] = media_type
        end
      end

      def odf_subtype(zip)
        value = mimetype_value(zip).to_s
        return :ods if value.include?("spreadsheet")
        return :odp if value.include?("presentation")
        return :odt if value.include?("text")

        nil
      end

      # --- EPUB ---

      def epub_content_types(zip)
        opf_path = epub_opf_path(zip)
        return {} unless opf_path && zip.include?(opf_path)

        doc = parse_xml(zip, opf_path)
        base = File.dirname(opf_path)
        base = nil if base == "."
        result = {}
        each_element(doc.root) do |element|
          next unless element.name == "item"

          href = attribute(element, "href")
          media_type = attribute(element, "media-type")
          next unless href && media_type

          resolved = resolve_href(base, href)
          result[resolved] = media_type if resolved
        end
        result[opf_path] ||= EPUB_OPF_MEDIA_TYPE
        result
      end

      def epub_opf_path(zip)
        return nil unless zip.include?(EPUB_CONTAINER_PATH)

        doc = parse_xml(zip, EPUB_CONTAINER_PATH)
        full_path = nil
        each_element(doc.root) do |element|
          next unless element.name == "rootfile" && full_path.nil?

          full_path = attribute(element, "full-path")
        end
        return nil if full_path.nil? || full_path.empty?

        resolve_href(nil, full_path)
      end

      # --- Shared helpers ---

      def parse_xml(zip, path)
        content = Parts.decode_text(zip.read(path), path)
        Canon::XmlParsing.parse(content)
      rescue PackageError
        raise
      rescue StandardError => e
        raise PartParseError,
              "cannot parse XML manifest part #{path.inspect}: " \
              "#{e.class}: #{e.message}"
      end

      # Yields the element and its element descendants in document
      # order. Returns an Enumerator when no block is given.
      def each_element(node, &block)
        return enum_for(:each_element, node) unless block

        return unless Canon::XmlParsing.element?(node)

        yield node
        node.children.each { |child| each_element(child, &block) }
      end

      def attribute(element, local_name)
        element.attributes.each do |attr|
          return attr.value if attr.name == local_name
        end
        nil
      end

      def normalize_part(value)
        percent_decode(value.to_s).sub(%r{\A/+}, "")
      end

      def resolve_href(base, href)
        value = percent_decode(href.to_s).split("#", 2).first.to_s
        return nil if value.empty?

        segments = value.start_with?("/") ? [] : base_segments(base)
        value.sub(%r{\A/+}, "").split("/").each do |segment|
          next if segment.empty? || segment == "."

          if segment == ".."
            segments.pop
          else
            segments << segment
          end
        end
        segments.empty? ? nil : segments.join("/")
      end

      def base_segments(base)
        return [] if base.nil? || base.empty?

        base.split("/").reject(&:empty?)
      end

      def percent_decode(value)
        return value unless value.include?("%")

        decoded = value.b.gsub(/%([0-9A-Fa-f]{2})/n) do
          Regexp.last_match(1).to_i(16).chr(Encoding::ASCII_8BIT)
        end
        decoded.force_encoding(Encoding::UTF_8)
      end
    end
  end
end
