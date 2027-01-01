# frozen_string_literal: true

require "zlib"

module Canon
  module Profiles
    module Einvoice
      # Pure-Ruby extraction of the embedded XML invoice from Factur-X /
      # ZUGFeRD hybrid PDF/A-3 containers.
      #
      # The extractor reads the PDF object structure directly (no
      # third-party PDF library): indirect objects, dictionaries,
      # streams (FlateDecode), object streams (`/ObjStm`), FileSpec
      # dictionaries with an `/EF` dictionary and the embedded file
      # stream. Encrypted PDFs, unsupported filters and malformed or
      # truncated documents raise {InvalidPdfError}; inputs or decoded
      # streams above the configured byte limits raise
      # {PdfSizeLimitError}. The embedded bytes are returned unchanged.
      module FacturxPdf
        # Input PDF size limit (50 MiB).
        DEFAULT_MAX_PDF_BYTES = 50 * 1024 * 1024

        # Extracted XML size limit (10 MiB).
        DEFAULT_MAX_XML_BYTES = 10 * 1024 * 1024

        # Standard Factur-X / ZUGFeRD XML attachment names, in
        # selection priority order (case-insensitive).
        STANDARD_FILENAMES = %w[
          factur-x.xml zugferd-invoice.xml xrechnung.xml
        ].freeze

        # XML MIME types recognized on embedded file streams.
        XML_MIME_TYPES = %w[text/xml application/xml].freeze

        # Supported stream filters (PDF abbreviations included).
        FLATE_FILTERS = %w[FlateDecode Fl].freeze

        # A decoded embedded XML attachment.
        class Embedded
          # @return [String] the embedded XML bytes (binary encoding)
          attr_reader :xml

          # @return [String, nil] the attachment filename (`/UF` or `/F`)
          attr_reader :filename

          # @return [String, nil] the stream subtype (`text/xml`, ...)
          attr_reader :mime_type

          # @return [String, nil] the `/AFRelationship` value
          attr_reader :relationship

          # @return [String, nil] the `/Desc` description
          attr_reader :description

          def initialize(xml:, filename: nil, mime_type: nil,
                         relationship: nil, description: nil)
            @xml = xml.dup.force_encoding(Encoding::BINARY).freeze
            @filename = filename
            @mime_type = mime_type
            @relationship = relationship
            @description = description
          end

          # @return [Integer] embedded XML byte count
          def bytesize
            @xml.bytesize
          end

          # @return [Hash] attachment metadata (without the XML bytes)
          def to_h
            {
              filename: @filename,
              mime_type: @mime_type,
              relationship: @relationship,
              description: @description,
              bytesize: bytesize,
            }
          end

          def ==(other)
            other.is_a?(Embedded) && other.xml == @xml &&
              other.filename == @filename &&
              other.mime_type == @mime_type &&
              other.relationship == @relationship &&
              other.description == @description
          end
          alias eql? ==

          def hash
            [self.class, @xml, @filename, @mime_type, @relationship,
             @description].hash
          end
        end

        # An indirect PDF reference (`N G R`).
        Ref = Struct.new(:num, :gen)

        # A PDF name value (distinct from a PDF string value).
        Name = Struct.new(:value)

        # A PDF stream object: its dictionary and (eventually resolved)
        # raw data bytes.
        class PdfStream
          attr_reader :dict, :data_start, :length_ref
          attr_accessor :data

          def initialize(dict:, data:, data_start: nil, length_ref: nil)
            @dict = dict
            @data = data
            @data_start = data_start
            @length_ref = length_ref
          end

          # Decodes the stream (FlateDecode supported) with a hard
          # output byte limit.
          def decode(max_bytes)
            data = @data
            raise InvalidPdfError, "Unresolved PDF stream" if data.nil?

            result = data
            filters.each do |filter|
              unless FLATE_FILTERS.include?(filter)
                raise InvalidPdfError, "Unsupported PDF filter: #{filter}"
              end

              check_decode_params!
              result = bounded_inflate(result, max_bytes)
            end
            if result.bytesize > max_bytes
              raise PdfSizeLimitError,
                    "Decoded PDF stream exceeds #{max_bytes} bytes"
            end

            result
          end

          private

          def filters
            value = @dict["Filter"]
            return [] if value.nil?

            names = value.is_a?(Array) ? value : [value]
            names.map do |entry|
              unless entry.is_a?(Name)
                raise InvalidPdfError, "Malformed PDF stream filter"
              end

              entry.value
            end
          end

          def check_decode_params!
            params = @dict["DecodeParms"]
            return if params.nil?
            return if params.is_a?(Array) && params.all?(&:nil?)

            if params.is_a?(Hash)
              predictor = params["Predictor"]
              return if predictor.nil? || predictor == 1

              raise InvalidPdfError,
                    "Unsupported PDF DecodeParms predictor: #{predictor}"
            end
            raise InvalidPdfError, "Unsupported PDF DecodeParms"
          end

          # Inflates zlib data in small chunks so a compression bomb is
          # rejected as soon as the output limit is exceeded.
          def bounded_inflate(data, limit)
            inflater = Zlib::Inflate.new(Zlib::MAX_WBITS)
            out = +"".b
            offset = 0
            while offset < data.bytesize
              chunk = data.byteslice(offset, 64)
              offset += chunk.bytesize
              out << inflater.inflate(chunk)
              if out.bytesize > limit
                raise PdfSizeLimitError,
                      "Decoded PDF stream exceeds #{limit} bytes"
              end
            end
            out << inflater.finish
            if out.bytesize > limit
              raise PdfSizeLimitError,
                    "Decoded PDF stream exceeds #{limit} bytes"
            end

            out
          rescue Zlib::Error => e
            raise InvalidPdfError, "Invalid FlateDecode stream: #{e.message}"
          ensure
            inflater&.close unless inflater.nil? || inflater.closed?
          end
        end

        # Minimal PDF tokenizer and value parser over a binary string.
        class Scanner
          WHITESPACE_BYTES = [0x00, 0x09, 0x0A, 0x0C, 0x0D, 0x20].freeze
          DELIMITER_BYTES = [
            0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25
          ].freeze
          NUMBER_INTEGER = /\A[+-]?\d+\z/
          NUMBER_FLOAT = /\A[+-]?(?:\d+\.\d*|\.\d+)\z/

          attr_reader :bytes
          attr_accessor :pos

          def initialize(bytes, pos = 0)
            @bytes = bytes
            @pos = pos
          end

          def size
            @bytes.bytesize
          end

          def eof?
            @pos >= size
          end

          def byte_at(index = @pos)
            @bytes.getbyte(index)
          end

          def skip_ws_comments
            loop do
              byte = byte_at
              break if byte.nil?

              if WHITESPACE_BYTES.include?(byte)
                @pos += 1
              elsif byte == 0x25
                @pos += 1
                @pos += 1 until @pos >= size ||
                    byte_at == 0x0A || byte_at == 0x0D
              else
                break
              end
            end
          end

          def read_word
            skip_ws_comments
            start = @pos
            while @pos < size
              byte = byte_at
              break if WHITESPACE_BYTES.include?(byte) ||
                DELIMITER_BYTES.include?(byte)

              @pos += 1
            end
            return nil if @pos == start

            word = @bytes.byteslice(start, @pos - start)
            utf8 = word.dup.force_encoding(Encoding::UTF_8)
            utf8.valid_encoding? ? utf8 : word
          end

          def parse_value
            skip_ws_comments
            if eof?
              raise InvalidPdfError, "Unexpected end of PDF document"
            end

            case byte_at
            when 0x2F then parse_name_value
            when 0x28 then parse_literal_string
            when 0x3C
              if byte_at(@pos + 1) == 0x3C
                @pos += 2
                parse_dict_body
              else
                parse_hex_string
              end
            when 0x5B then parse_array
            else parse_atom
            end
          end

          private

          def parse_name_string
            unless byte_at == 0x2F
              raise InvalidPdfError, "Expected PDF name in object"
            end

            @pos += 1
            out = +"".b
            while @pos < size
              byte = byte_at
              break if WHITESPACE_BYTES.include?(byte) ||
                DELIMITER_BYTES.include?(byte)

              if byte == 0x23 && hex_digit?(byte_at(@pos + 1)) &&
                  hex_digit?(byte_at(@pos + 2))
                out << ((hex_nibble(byte_at(@pos + 1)) << 4) |
                        hex_nibble(byte_at(@pos + 2)))
                @pos += 3
              else
                out << byte
                @pos += 1
              end
            end
            utf8 = out.dup.force_encoding(Encoding::UTF_8)
            utf8.valid_encoding? ? utf8 : out
          end

          def parse_name_value
            Name.new(parse_name_string)
          end

          def parse_dict_body
            hash = {}
            loop do
              skip_ws_comments
              if eof?
                raise InvalidPdfError, "Unterminated PDF dictionary"
              end

              if byte_at == 0x3E && byte_at(@pos + 1) == 0x3E
                @pos += 2
                return hash
              end

              key = parse_name_string
              hash[key] = parse_value
            end
          end

          def parse_array
            @pos += 1
            items = []
            loop do
              skip_ws_comments
              if eof?
                raise InvalidPdfError, "Unterminated PDF array"
              end

              if byte_at == 0x5D
                @pos += 1
                return items
              end

              items << parse_value
            end
          end

          def parse_atom
            word = read_word
            if word.nil?
              raise InvalidPdfError, "Unexpected PDF token"
            end

            case word
            when "true" then true
            when "false" then false
            when "null" then nil
            else parse_atom_number(word)
            end
          end

          def parse_atom_number(word)
            if word.match?(NUMBER_INTEGER)
              return Integer(word, 10) if word.start_with?("+", "-")

              return maybe_reference(Integer(word, 10))
            end
            return Float(word) if word.match?(NUMBER_FLOAT)

            raise InvalidPdfError, "Unexpected PDF token: #{word.inspect}"
          end

          # Checks for the `int int R` form after an unsigned integer.
          def maybe_reference(num)
            save = @pos
            second = read_word
            if second&.match?(/\A\d+\z/)
              third = read_word
              if third == "R"
                return Ref.new(num, Integer(second, 10))
              end
            end
            @pos = save
            num
          end

          def parse_literal_string
            @pos += 1
            depth = 1
            out = +"".b
            while @pos < size
              byte = byte_at
              @pos += 1
              case byte
              when 0x5C
                out << parse_string_escape
              when 0x28
                depth += 1
                out << byte
              when 0x29
                depth -= 1
                break if depth.zero?

                out << byte
              else
                out << byte
              end
            end
            unless depth.zero?
              raise InvalidPdfError, "Unterminated PDF string"
            end

            out
          end

          def parse_string_escape
            byte = byte_at
            @pos += 1
            case byte
            when nil then raise InvalidPdfError, "Unterminated PDF escape"
            when 0x6E then "\n".b
            when 0x72 then "\r".b
            when 0x74 then "\t".b
            when 0x62 then "\b".b
            when 0x66 then "\f".b
            when 0x28, 0x29, 0x5C then byte.chr.b
            when 0x0D
              @pos += 1 if byte_at == 0x0A
              "".b
            when 0x0A then "".b
            when 0x30..0x37
              digits = byte.chr
              2.times do
                next_byte = byte_at
                break unless next_byte&.between?(0x30, 0x37)

                digits << next_byte.chr
                @pos += 1
              end
              (digits.to_i(8) & 0xFF).chr.b
            else byte.chr.b
            end
          end

          def parse_hex_string
            @pos += 1
            hex = +""
            loop do
              if eof?
                raise InvalidPdfError, "Unterminated PDF hex string"
              end

              byte = byte_at
              @pos += 1
              break if byte == 0x3E
              next if WHITESPACE_BYTES.include?(byte)
              raise InvalidPdfError, "Invalid PDF hex string" unless
                hex_digit?(byte)

              hex << byte.chr
            end
            hex << "0" if hex.length.odd?
            [hex].pack("H*").b
          end

          def hex_digit?(byte)
            !byte.nil? &&
              (byte.between?(0x30, 0x39) ||
               byte.between?(0x41, 0x46) ||
               byte.between?(0x61, 0x66))
          end

          def hex_nibble(byte)
            return byte - 0x30 if byte <= 0x39
            return byte - 0x41 + 10 if byte <= 0x46

            byte - 0x61 + 10
          end
        end

        # State-pair parser over a PDF byte stream.
        class Parser
          attr_reader :objects, :embedded_files

          def initialize(bytes, max_xml_bytes:)
            @bytes = bytes
            @max_xml_bytes = max_xml_bytes
            @scanner = Scanner.new(bytes.b)
            @objects = {}
            @trailers = []
            @pending_streams = []
            @embedded_files = []
          end

          def parse
            scan_objects
            check_encryption!
            load_object_streams
            resolve_pending_streams
            @embedded_files = collect_embedded_files
            self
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
              raise InvalidPdfError, "Malformed PDF trailer"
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
              raise InvalidPdfError, "Invalid PDF stream length"
            end

            data = @bytes.byteslice(data_start, length).b
            @scanner.pos = data_start + length
            expect_keyword!("endstream")
            PdfStream.new(dict: dict, data: data)
          end

          def deferred_stream(dict, length_ref, data_start)
            marker = @bytes.index("endstream".b, data_start)
            unless marker
              raise InvalidPdfError, "Unterminated PDF stream"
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
              raise InvalidPdfError, "Malformed PDF stream start"
            end
          end

          def expect_keyword!(keyword)
            @scanner.skip_ws_comments
            word = @scanner.read_word
            unless word == keyword
              raise InvalidPdfError,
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

            raise InvalidPdfError,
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
            decoded = stream.decode(@max_xml_bytes)
            count = resolve(stream.dict["N"])
            first = resolve(stream.dict["First"])
            validate_object_stream_header!(count, first, decoded)
            header = decoded.byteslice(0, first)
              .force_encoding(Encoding::UTF_8)
            unless header.valid_encoding?
              raise InvalidPdfError, "Malformed PDF object stream header"
            end

            entries = header.split(/\s+/).reject(&:empty?)
            if entries.length < count * 2
              raise InvalidPdfError, "Malformed PDF object stream header"
            end

            entries.first(count * 2).each_slice(2) do |num_str, offset_str|
              load_object_stream_entry(decoded, num_str, offset_str, first)
            end
          end

          def validate_object_stream_header!(count, first, decoded)
            unless count.is_a?(Integer) && count >= 0 &&
                first.is_a?(Integer) && first >= 0 &&
                first <= decoded.bytesize
              raise InvalidPdfError, "Malformed PDF object stream header"
            end
          end

          def load_object_stream_entry(decoded, num_str, offset_str, first)
            num = Integer(num_str, 10)
            offset = Integer(offset_str, 10)
            if offset.negative?
              raise InvalidPdfError, "Malformed PDF object stream offset"
            end

            position = first + offset
            if position >= decoded.bytesize
              raise InvalidPdfError, "Malformed PDF object stream offset"
            end

            scanner = Scanner.new(decoded, position)
            @objects[[num, 0]] ||= scanner.parse_value
          rescue ArgumentError
            raise InvalidPdfError, "Malformed PDF object stream header"
          end

          def resolve_pending_streams
            @pending_streams.each do |stream|
              length = resolve(stream.length_ref)
              unless length.is_a?(Integer) && length >= 0
                raise InvalidPdfError, "Invalid PDF stream length"
              end

              end_pos = stream.data_start + length
              if end_pos > @bytes.bytesize
                raise InvalidPdfError, "Invalid PDF stream length"
              end

              stream.data = @bytes.byteslice(stream.data_start, length).b
            end
          end

          def resolve(value)
            10.times do
              return value unless value.is_a?(Ref)

              value = @objects[[value.num, value.gen]]
            end
            nil
          end

          def type_name(value)
            return value.value if value.is_a?(Name)
            return value if value.is_a?(String)

            nil
          end

          def collect_embedded_files
            specs = []
            seen = {}.compare_by_identity
            @objects.each_value do |value|
              collect_filespecs(value, specs, seen, 0)
            end
            specs
          end

          def collect_filespecs(value, specs, seen, depth)
            if depth > 64
              raise InvalidPdfError, "PDF object nesting exceeds 64 levels"
            end

            case value
            when Hash
              collect_filespec_hash(value, specs, seen)
              value.each_value do |child|
                collect_filespecs(child, specs, seen, depth + 1)
              end
            when Array
              value.each do |child|
                collect_filespecs(child, specs, seen, depth + 1)
              end
            end
          end

          def collect_filespec_hash(hash, specs, seen)
            ef = hash["EF"]
            return unless ef.is_a?(Hash)

            stream = resolve(ef["UF"]) || resolve(ef["F"])
            return unless stream.is_a?(PdfStream)
            return if seen.key?(stream)

            seen[stream] = true
            specs << build_spec(hash, stream)
          end

          def build_spec(filespec, stream)
            Spec.new(
              stream: stream,
              filename: pdf_text(filespec["UF"]) ||
                pdf_text(filespec["F"]),
              mime_type: type_name(stream.dict["Subtype"]),
              relationship: pdf_name_or_text(filespec["AFRelationship"]),
              description: pdf_text(filespec["Desc"]),
            )
          end

          def pdf_name_or_text(value)
            return value.value if value.is_a?(Name)

            pdf_text(value)
          end

          def pdf_text(value)
            return nil unless value.is_a?(String)

            bytes = value.b
            text = decode_pdf_bytes(bytes)
            return text if text&.valid_encoding?

            bytes.dup.force_encoding(Encoding::BINARY)
          end

          def decode_pdf_bytes(bytes)
            if bytes.start_with?("\xFE\xFF".b)
              utf16_decode(bytes.byteslice(2..))
            elsif bytes.start_with?("\xFF\xFE".b)
              utf16_le_decode(bytes.byteslice(2..))
            else
              bytes.dup.force_encoding(Encoding::UTF_8)
            end
          end

          def utf16_decode(bytes)
            bytes.dup.force_encoding(Encoding::UTF_16BE)
              .encode(Encoding::UTF_8)
          rescue Encoding::InvalidByteSequenceError,
                 Encoding::UndefinedConversionError
            nil
          end

          def utf16_le_decode(bytes)
            bytes.dup.force_encoding(Encoding::UTF_16LE)
              .encode(Encoding::UTF_8)
          rescue Encoding::InvalidByteSequenceError,
                 Encoding::UndefinedConversionError
            nil
          end
        end

        # An embedded-file candidate discovered in a FileSpec dictionary.
        Spec = Struct.new(
          :stream, :filename, :mime_type, :relationship, :description,
          keyword_init: true
        )

        module_function

        # Extracts the embedded XML attachment from a Factur-X / ZUGFeRD
        # PDF. Returns an {Embedded} with the exact embedded bytes.
        #
        # @param pdf [String] the PDF document bytes
        # @param max_pdf_bytes [Integer] input PDF byte limit
        # @param max_xml_bytes [Integer] decoded stream byte limit
        # @return [Embedded]
        # @raise [InvalidPdfError] malformed, encrypted or unsupported PDF
        # @raise [MissingEmbeddedXmlError] no XML attachment found
        # @raise [AmbiguousPdfAttachmentError] multiple XML attachments
        # @raise [PdfSizeLimitError] PDF or decoded stream over limit
        def extract(pdf, max_pdf_bytes: DEFAULT_MAX_PDF_BYTES,
                    max_xml_bytes: DEFAULT_MAX_XML_BYTES)
          validate_limits!(max_pdf_bytes, max_xml_bytes)
          bytes = coerce_bytes(pdf)
          if bytes.bytesize > max_pdf_bytes
            raise PdfSizeLimitError,
                  "PDF exceeds #{max_pdf_bytes} bytes"
          end

          validate_pdf_markers!(bytes)
          parser = Parser.new(bytes, max_xml_bytes: max_xml_bytes).parse
          attachment = select_attachment(parser.embedded_files)
          xml = attachment.stream.decode(max_xml_bytes)
          Embedded.new(
            xml: xml,
            filename: attachment.filename,
            mime_type: attachment.mime_type,
            relationship: attachment.relationship,
            description: attachment.description,
          )
        end

        # Returns just the extracted XML bytes.
        def extract_xml(pdf, **options)
          extract(pdf, **options).xml
        end

        def validate_limits!(max_pdf_bytes, max_xml_bytes)
          unless max_pdf_bytes.is_a?(Integer) && max_pdf_bytes.positive?
            raise ArgumentError, "max_pdf_bytes must be a positive Integer"
          end
          unless max_xml_bytes.is_a?(Integer) && max_xml_bytes.positive?
            raise ArgumentError, "max_xml_bytes must be a positive Integer"
          end
        end

        def coerce_bytes(pdf)
          unless pdf.is_a?(String)
            raise TypeError,
                  "Factur-X PDF input must be a String, got #{pdf.class}"
          end

          pdf.b
        end

        def validate_pdf_markers!(bytes)
          header = bytes.byteslice(0, 1024) || bytes
          unless header.match?(/%PDF-\d\.\d/n)
            raise InvalidPdfError,
                  "Not a PDF document (missing %PDF header)"
          end
          unless bytes.include?("%%EOF".b)
            raise InvalidPdfError,
                  "Malformed PDF document (missing %%EOF marker)"
          end
        end

        def select_attachment(specs)
          candidates = specs.select { |spec| xml_attachment?(spec) }
          if candidates.empty?
            raise MissingEmbeddedXmlError,
                  "No embedded XML attachment found in PDF"
          end
          return candidates.first if candidates.length == 1

          STANDARD_FILENAMES.each do |name|
            matches = candidates.select do |spec|
              spec.filename.to_s.downcase == name
            end
            return matches.first if matches.length == 1
          end

          raise AmbiguousPdfAttachmentError,
                "Multiple embedded XML attachments found: " \
                "#{candidates.map { |spec| spec.filename.inspect }.join(', ')}"
        end

        def xml_attachment?(spec)
          mime = spec.mime_type.to_s.downcase
          return true if XML_MIME_TYPES.include?(mime)

          spec.filename.to_s.downcase.end_with?(".xml")
        end
      end
    end
  end
end
