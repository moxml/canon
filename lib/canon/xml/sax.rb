# frozen_string_literal: true

module Canon
  module Xml
    # SAX engine selection and driving for the data-model builder.
    #
    # The builder (SaxBuilder) owns tree construction and speaks a single
    # engine-neutral event protocol (Nokogiri-shaped: qname + attribute
    # pairs with xmlns entries inline). Each driver adapts one engine's SAX
    # API to that protocol. OCP: a new engine is a new driver plus one line
    # here; the builder never changes.
    #
    # Engine choice follows the resolved adapter — independent of the
    # DOM engine default: leptris SAX (corruption leptris#625 and the
    # missing xmlns reporting leptris-ruby#99 both fixed) builds canon
    # trees at parity with or faster than Nokogiri SAX, CI-gated. The
    # DOM engine default stays Nokogiri until the record conversion
    # passes the same gate (see XmlBackend). With leptris absent the
    # driver calls Nokogiri directly.
    module Sax
      autoload :NokogiriDriver, "canon/xml/sax/nokogiri_driver"
      autoload :MoxmlDriver, "canon/xml/sax/moxml_driver"
      autoload :Probe, "canon/xml/sax/probe"

      # Marker for a builder that accepts the leptris SAX callback
      # protocol directly — the builder's own method names are the
      # engine's (start_element/end_element/characters/comment/
      # cdata_block/processing_instruction/error(message, line,
      # column)), and attribute pairs arrive in source order with
      # namespace declarations inline. parse_io drives the leptris
      # parser on such a builder without the namespace bridge.
      module DirectHandler; end

      class << self
        # A leading UTF-8 BOM is legal (XML 1.0 §2.2 / Annex F) and the
        # DOM lane skips it, but the leptris SAX engine rejects it
        # ("Expected '<' at top level"). The driver records the error
        # instead of raising, so the builder would silently yield an
        # empty tree — the nil-tree crash of canon#331 (TBX fixtures
        # start with a BOM).
        UTF8_BOM = "\xEF\xBB\xBF".b.freeze

        def strip_bom(xml_string)
          return xml_string unless xml_string.is_a?(String) &&
            xml_string.encoding.ascii_compatible? &&
            xml_string.byteslice(0, 3).b == UTF8_BOM

          xml_string.byteslice(3..).force_encoding(xml_string.encoding)
        end

        # Drive `builder` with the runtime's SAX engine.
        def parse(xml_string, builder)
          Canon::Limits.check_xml_input!(xml_string, format: :xml)
          xml_string = strip_bom(xml_string)
          if Canon::XmlParsing.moxml_adapter_name == :nokogiri
            NokogiriDriver.new(builder).parse(xml_string)
          else
            MoxmlDriver.new(builder).parse(xml_string)
          end
          nil
        end

        # Drive `builder` from an IO in chunks — the streaming lane
        # never holds the document. Both engines read the IO in
        # fixed-size chunks. The moxml (leptris) lane wraps the io: the
        # engine's SAX feed neither strips a leading UTF-8 BOM nor
        # applies XML 1.0 §2.11 line-end normalization (raw CRLF
        # reaches the callbacks; libxml2 normalizes it in the DOM
        # lane), so the wrapper normalizes the byte stream ahead of
        # the parser.
        def parse_io(io, builder)
          if Canon::XmlParsing.moxml_adapter_name == :nokogiri
            NokogiriDriver.new(builder).parse_io(io)
          elsif builder.is_a?(DirectHandler)
            MoxmlDriver.parse_io_direct(NormalizingIO.new(io), builder)
          else
            MoxmlDriver.new(builder).parse_io(NormalizingIO.new(io))
          end
          nil
        end

        # Streaming input wrapper for the leptris SAX lane: drops a
        # leading UTF-8 BOM (the engine's SAX feed rejects one) and
        # applies XML 1.0 §2.11 line-end normalization (CRLF and lone
        # CR → LF) across chunk boundaries, holding a trailing CR until
        # the next chunk says whether an LF follows.
        class NormalizingIO
          LF = 0x0A
          CR = 0x0D

          def initialize(io)
            @io = io
            @first = true
            @carry_cr = false
            @done = false
          end

          def read(length = nil)
            return nil if @done

            loop do
              chunk = @io.read(length)
              return finish_at_eof if chunk.nil?

              data = prepare(chunk)
              return data unless data.empty?
            end
          end

          private

          def finish_at_eof
            @done = true
            return nil unless @carry_cr

            @carry_cr = false
            "\n"
          end

          def prepare(chunk)
            data = chunk.encoding.ascii_compatible? ? chunk : chunk.b
            if @first
              @first = false
              data = data.byteslice(3..) || +"".b if
                data.byteslice(0, 3) == UTF8_BOM
            end
            if @carry_cr
              data = +"\r" << data
              @carry_cr = false
            end
            if !data.empty? && data.getbyte(data.bytesize - 1) == CR
              @carry_cr = true
              data = data.byteslice(0, data.bytesize - 1)
            end
            return data unless data.include?("\r")

            data = data.b unless data.encoding == Encoding::BINARY
            data.gsub(/\r\n?/n, "\n")
          end
        end

        # Tree-free scan through the runtime's SAX engine: answers
        # recover errors and an attribute-name-order signature for
        # `xml_string` without building anything.
        def probe(xml_string)
          probe = Probe.new
          xml_string = strip_bom(xml_string)
          if Canon::XmlParsing.moxml_adapter_name == :nokogiri
            NokogiriDriver.new(probe).parse(xml_string)
          else
            MoxmlDriver.new(probe).parse(xml_string)
          end
          probe
        end
      end
    end
  end
end
