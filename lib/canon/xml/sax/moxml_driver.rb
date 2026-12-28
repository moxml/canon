# frozen_string_literal: true

module Canon
  module Xml
    module Sax
      # moxml SAX driver. moxml splits namespace
      # declarations out of the attribute hash and reports them separately,
      # so this driver recombines them as inline "xmlns"/"xmlns:prefix"
      # pairs to match the builder's engine-neutral protocol.
      class MoxmlDriver < Moxml::SAX::Handler
        def initialize(builder)
          super()
          @builder = builder
        end

        def parse(xml_string)
          Canon::XmlParsing.moxml_context.sax_parse(xml_string, self)
        end

        # Stream from an IO: leptris' SAX parser feeds the bridge in
        # 4096-byte chunks (the engine's streaming transport). The
        # bridge splits namespace declarations exactly as
        # moxml_context.sax_parse does. Errors arrive through
        # on_error, as in the string lane.
        def parse_io(io)
          bridge = Moxml::Adapter::Leptris::LeptrisSAXBridge.new(self)
          ::Leptris::XML::SAX::Parser.new(bridge).parse_io(io)
        rescue ::Leptris::XML::ParseError, ::Leptris::XML::Error => e
          on_error(Moxml::ParseError.new(e.message))
        end

        def on_start_element(name, attributes = {}, namespaces = {})
          attrs = attributes.to_a
          namespaces.each do |prefix, uri|
            attrs << if prefix.nil? || prefix.empty?
                       ["xmlns", uri]
                     else
                       ["xmlns:#{prefix}", uri]
                     end
          end
          @builder.start_element(name, attrs)
        end

        def on_end_element(name)
          @builder.end_element(name)
        end

        def on_characters(text)
          @builder.characters(text)
        end

        def on_cdata(text)
          @builder.cdata(text)
        end

        def on_comment(text)
          @builder.comment(text)
        end

        def on_processing_instruction(name, content)
          @builder.processing_instruction(name, content || "")
        end

        def on_error(error)
          @builder.error(error.message.to_s)
        end
      end
    end
  end
end
