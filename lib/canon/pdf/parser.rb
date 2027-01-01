# frozen_string_literal: true

module Canon
  module Pdf
    # Parses a PDF byte stream into indirect objects, resolves the
    # catalog and page tree, decodes page content streams and extracts
    # each page's text through {ContentExtractor}.
    class Parser
      attr_reader :objects

      def initialize(bytes, max_stream_bytes:)
        @bytes = bytes.b
        @max_stream_bytes = max_stream_bytes
        @scanner = Scanner.new(@bytes)
        @objects = {}
        @trailers = []
        @pending_streams = []
        @font_cache = {}
      end

      # Parse the document and extract its page text model.
      #
      # @param max_pages [Integer] extracted page count limit
      # @param max_text_bytes [Integer] extracted text size limit
      # @return [Document] the extracted document
      def parse_document(max_pages: Pdf::DEFAULT_MAX_PAGES,
                         max_text_bytes: Pdf::DEFAULT_MAX_TEXT_BYTES)
        scan_objects
        check_encryption!
        load_object_streams
        resolve_pending_streams
        catalog = resolve_catalog
        pages = collect_pages(catalog, max_pages, max_text_bytes)
        Document.new(pages: pages)
      end

      # Resolve an indirect reference through the object table.
      #
      # @param value [Object] a value or {Ref}
      # @return [Object] the resolved value (nil when missing)
      def resolve(value)
        16.times do
          return value unless value.is_a?(Ref)

          value = @objects[[value.num, value.gen]]
        end
        nil
      end

      # @param value [Object] a value or {Name}
      # @return [String, nil] the name string when the value is a name
      def type_name(value)
        resolved = resolve(value)
        return resolved.value if resolved.is_a?(Name)
        return resolved if resolved.is_a?(String)

        nil
      end

      private

      def scan_objects
        loop do
          @scanner.skip_ws_comments
          break if @scanner.eof?

          start = @scanner.pos
          word = @scanner.read_word
          if word.nil?
            @scanner.pos += 1
            next
          end

          if word == "trailer"
            parse_trailer
          elsif word.match?(/\A\d+\z/)
            scan_indirect_object(word, start)
          end
        end
      end

      def parse_trailer
        dict = @scanner.parse_value
        unless dict.is_a?(Hash)
          raise MalformedPdfError, "Malformed PDF trailer"
        end

        @trailers << dict
      end

      def scan_indirect_object(number_word, start)
        gen_word = @scanner.read_word
        obj_word = @scanner.read_word
        unless gen_word&.match?(/\A\d+\z/) && obj_word == "obj"
          @scanner.pos = start + number_word.bytesize
          return
        end

        value = @scanner.parse_value
        stream = maybe_parse_stream(value)
        @objects[[Integer(number_word, 10), Integer(gen_word, 10)]] =
          stream || value
      end

      def maybe_parse_stream(value)
        return nil unless value.is_a?(Hash)

        save = @scanner.pos
        word = @scanner.read_word
        unless word == "stream"
          @scanner.pos = save
          return nil
        end

        consume_stream_eol!
        data_start = @scanner.pos
        length = value["Length"]
        if length.is_a?(Integer)
          direct_stream(value, length, data_start)
        else
          deferred_stream(value, length, data_start)
        end
      end

      def direct_stream(dict, length, data_start)
        if length.negative? || data_start + length > @bytes.bytesize
          raise MalformedPdfError, "Invalid PDF stream length"
        end

        data = @bytes.byteslice(data_start, length).b
        @scanner.pos = data_start + length
        expect_keyword!("endstream")
        PdfStream.new(dict: dict, data: data)
      end

      def deferred_stream(dict, length_ref, data_start)
        marker = @bytes.index("endstream".b, data_start)
        unless marker
          raise MalformedPdfError, "Unterminated PDF stream"
        end

        @scanner.pos = marker + "endstream".bytesize
        stream = PdfStream.new(dict: dict, data: nil,
                               data_start: data_start,
                               length_ref: length_ref)
        @pending_streams << stream
        stream
      end

      def consume_stream_eol!
        byte = @scanner.byte_at
        case byte
        when 0x0D
          @scanner.pos += 1
          @scanner.pos += 1 if @scanner.byte_at == 0x0A
        when 0x0A
          @scanner.pos += 1
        else
          raise MalformedPdfError, "Malformed PDF stream start"
        end
      end

      def expect_keyword!(keyword)
        @scanner.skip_ws_comments
        word = @scanner.read_word
        unless word == keyword
          raise MalformedPdfError,
                "Malformed PDF stream (expected #{keyword})"
        end
      end

      def check_encryption!
        dicts = @trailers.dup
        @objects.each_value do |value|
          next unless value.is_a?(PdfStream)

          dicts << value.dict if type_name(value.dict["Type"]) == "XRef"
        end
        return unless dicts.any? { |dict| dict.key?("Encrypt") }

        raise EncryptedPdfError,
              "Encrypted PDF documents are not supported"
      end

      def load_object_streams
        streams = @objects.each_value.select do |value|
          value.is_a?(PdfStream) &&
            type_name(value.dict["Type"]) == "ObjStm"
        end
        streams.each { |stream| load_object_stream(stream) }
      end

      def load_object_stream(stream)
        decoded = stream.decode(@max_stream_bytes)
        count = resolve(stream.dict["N"])
        first = resolve(stream.dict["First"])
        validate_object_stream_header!(count, first, decoded)
        header = decoded.byteslice(0, first)
          .force_encoding(Encoding::UTF_8)
        unless header.valid_encoding?
          raise MalformedPdfError, "Malformed PDF object stream header"
        end

        entries = header.split(/\s+/).reject(&:empty?)
        if entries.length < count * 2
          raise MalformedPdfError, "Malformed PDF object stream header"
        end

        entries.first(count * 2).each_slice(2) do |num_str, offset_str|
          load_object_stream_entry(decoded, num_str, offset_str, first)
        end
      end

      def validate_object_stream_header!(count, first, decoded)
        unless count.is_a?(Integer) && count >= 0 &&
            first.is_a?(Integer) && first >= 0 &&
            first <= decoded.bytesize
          raise MalformedPdfError, "Malformed PDF object stream header"
        end
      end

      def load_object_stream_entry(decoded, num_str, offset_str, first)
        num = Integer(num_str, 10)
        offset = Integer(offset_str, 10)
        if offset.negative?
          raise MalformedPdfError, "Malformed PDF object stream offset"
        end

        position = first + offset
        if position >= decoded.bytesize
          raise MalformedPdfError, "Malformed PDF object stream offset"
        end

        scanner = Scanner.new(decoded, position)
        @objects[[num, 0]] ||= scanner.parse_value
      rescue ArgumentError
        raise MalformedPdfError, "Malformed PDF object stream header"
      end

      def resolve_pending_streams
        @pending_streams.each do |stream|
          length = resolve(stream.length_ref)
          unless length.is_a?(Integer) && length >= 0
            raise MalformedPdfError, "Invalid PDF stream length"
          end

          end_pos = stream.data_start + length
          if end_pos > @bytes.bytesize
            raise MalformedPdfError, "Invalid PDF stream length"
          end

          stream.data = @bytes.byteslice(stream.data_start, length).b
        end
      end

      def resolve_catalog
        candidates =
          @trailers.reverse_each.map { |dict| dict["Root"] } +
          xref_dicts.reverse_each.map { |dict| dict["Root"] }
        root = candidates.find { |value| !value.nil? }
        if root.nil?
          raise MalformedPdfError, "PDF catalog not found"
        end

        catalog = resolve(root)
        unless catalog.is_a?(Hash)
          raise MalformedPdfError, "PDF catalog is not a dictionary"
        end

        type = type_name(catalog["Type"])
        if type && type != "Catalog"
          raise MalformedPdfError, "Unexpected PDF catalog type #{type.inspect}"
        end

        catalog
      end

      def xref_dicts
        @objects.each_value.filter_map do |value|
          next unless value.is_a?(PdfStream)

          value.dict if type_name(value.dict["Type"]) == "XRef"
        end
      end

      def collect_pages(catalog, max_pages, max_text_bytes)
        pages_ref = catalog["Pages"]
        if pages_ref.nil?
          raise MalformedPdfError, "PDF catalog has no pages tree"
        end

        @page_limit = max_pages
        @text_limit = max_text_bytes
        @text_bytes = 0
        @seen_pages = {}
        pages = []
        walk_pages(pages_ref, nil, pages)
        pages
      end

      def walk_pages(node_ref, inherited_resources, pages)
        track_page_node!(node_ref)
        node = resolve(node_ref)
        unless node.is_a?(Hash)
          raise MalformedPdfError, "Malformed PDF page tree node"
        end

        type = type_name(node["Type"])
        if pages_node?(node, type)
          walk_pages_node(node, inherited_resources, pages)
        elsif page_node?(node, type)
          add_page(node, inherited_resources, pages)
        else
          raise MalformedPdfError,
                "Unexpected PDF page tree node type #{type.inspect}"
        end
      end

      def pages_node?(node, type)
        type == "Pages" || (type.nil? && node.key?("Kids"))
      end

      def page_node?(node, type)
        type == "Page" || (type.nil? && node.key?("Contents"))
      end

      def track_page_node!(node_ref)
        return unless node_ref.is_a?(Ref)

        key = [node_ref.num, node_ref.gen]
        if @seen_pages[key]
          raise MalformedPdfError, "PDF page tree cycle detected"
        end

        @seen_pages[key] = true
      end

      def walk_pages_node(node, inherited_resources, pages)
        resources = page_resources(node["Resources"]) || inherited_resources
        kids = resolve(node["Kids"])
        unless kids.is_a?(Array)
          raise MalformedPdfError, "PDF pages node has no Kids array"
        end

        kids.each { |kid| walk_pages(kid, resources, pages) }
      end

      def add_page(node, inherited_resources, pages)
        if pages.length >= @page_limit
          raise PdfSizeLimitError,
                "PDF page count exceeds #{@page_limit}"
        end

        resources = page_resources(node["Resources"]) ||
          inherited_resources
        pages << extract_page(node, resources, pages.length + 1)
      end

      def page_resources(value)
        resolved = resolve(value)
        return nil if resolved.nil?
        unless resolved.is_a?(Hash)
          raise MalformedPdfError, "Malformed PDF resources dictionary"
        end

        resolved
      end

      def extract_page(node, resources, number)
        content = page_content(node["Contents"])
        fonts = build_fonts(resources)
        lines = ContentExtractor.new(
          content,
          fonts: fonts,
          default_font: Font.new({}, self, max_stream_bytes: @max_stream_bytes),
        ).extract
        track_text_size!(lines)
        Page.new(number: number, lines: lines)
      end

      def page_content(value)
        resolved = resolve(value)
        return "".b if resolved.nil?

        if resolved.is_a?(PdfStream)
          return resolved.decode(@max_stream_bytes)
        end
        unless resolved.is_a?(Array)
          raise MalformedPdfError, "Malformed PDF page Contents"
        end

        resolved.map do |entry|
          stream = resolve(entry)
          unless stream.is_a?(PdfStream)
            raise MalformedPdfError, "Malformed PDF page Contents stream"
          end

          stream.decode(@max_stream_bytes)
        end.join("\n".b)
      end

      def build_fonts(resources)
        return {} if resources.nil?

        font_dict = resolve(resources["Font"])
        return {} if font_dict.nil?
        unless font_dict.is_a?(Hash)
          raise MalformedPdfError, "Malformed PDF Font resource dictionary"
        end

        font_dict.each_with_object({}) do |(name, value), fonts|
          fonts[name.to_s] = build_font(value, name)
        end
      end

      def build_font(value, name)
        key = value.is_a?(Ref) ? [value.num, value.gen] : nil
        if key && @font_cache.key?(key)
          return @font_cache[key]
        end

        dict = resolve(value)
        unless dict.is_a?(Hash)
          raise MalformedPdfError,
                "Unresolved or malformed PDF font #{name.inspect}"
        end

        font = Font.new(dict, self, max_stream_bytes: @max_stream_bytes)
        @font_cache[key] = font if key
        font
      end

      def track_text_size!(lines)
        total = lines.sum { |line| line.to_s.bytesize }
        @text_bytes += total
        return if @text_bytes <= @text_limit

        raise PdfSizeLimitError,
              "extracted text exceeds #{@text_limit} bytes"
      end
    end
  end
end
