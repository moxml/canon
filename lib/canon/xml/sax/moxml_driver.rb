# frozen_string_literal: true

module Canon
  module Xml
    module Sax
      # Streaming bridge from the leptris SAX parser to the
      # engine-neutral builder protocol. The engine already delivers
      # attributes as [name, value] pairs with namespace declarations
      # inline as "xmlns"/"xmlns:prefix" entries — the builder
      # protocol's own shape — so the bridge forwards them without the
      # moxml bridge's split-to-hashes round trip. Namespace
      # declarations are moved after the regular attributes to match
      # the order the string lane's namespace splitter produces.
      class StreamBridge
        def initialize(builder)
          @builder = builder
        end

        def start_element(name, attributes = [])
          unless attributes.empty?
            attributes.each do |pair|
              attr_name = pair[0]
              next unless attr_name.start_with?("xmlns")

              if attr_name.bytesize == 5 || attr_name.getbyte(5) == 58
                return @builder.start_element(
                  name, reordered_attributes(attributes)
                )
              end
            end
          end
          @builder.start_element(name, attributes)
        end

        def end_element(name)
          @builder.end_element(name)
        end

        def characters(text)
          @builder.characters(text)
        end

        def comment(text)
          @builder.comment(text)
        end

        def cdata_block(text)
          @builder.cdata(text)
        end

        def processing_instruction(name, content)
          @builder.processing_instruction(name, content || "")
        end

        def error(message, _line = 0, _column = 0)
          @builder.error(Moxml::ParseError.new(message.to_s).message.to_s)
        end

        private

        def reordered_attributes(attributes)
          regular = []
          declarations = []
          attributes.each do |pair|
            target = namespace_pair?(pair[0]) ? declarations : regular
            target << pair
          end
          regular.concat(declarations)
        end

        def namespace_pair?(attr_name)
          return false unless attr_name.start_with?("xmlns")

          attr_name.bytesize == 5 || attr_name.getbyte(5) == 58
        end
      end

      # moxml SAX driver. moxml splits namespace
      # declarations out of the attribute hash and reports them separately,
      # so this driver recombines them as inline "xmlns"/"xmlns:prefix"
      # pairs to match the builder's engine-neutral protocol.
      class MoxmlDriver < Moxml::SAX::Handler
        # Shared empty attribute list for the attribute-less, declaration-less
        # element fast path.
        NO_ATTRIBUTES = [].freeze

        # Drive a builder that implements the leptris SAX callback
        # protocol directly (Canon::Xml::Sax::DirectHandler): the
        # parser calls the builder without a bridge. Parse errors
        # reach the builder as its error event, as on the bridged
        # lane.
        def self.parse_io_direct(io, handler)
          ::Leptris::XML::SAX::Parser.new(handler).parse_io(io)
        rescue ::Leptris::XML::ParseError, ::Leptris::XML::Error => e
          handler.error(Moxml::ParseError.new(e.message).message.to_s)
        end

        def initialize(builder)
          super()
          @builder = builder
        end

        def parse(xml_string)
          Canon::XmlParsing.moxml_context.sax_parse(xml_string, self)
        end

        # Stream from an IO: leptris' SAX parser feeds the bridge in
        # 4096-byte chunks (the engine's streaming transport). Errors
        # arrive through on_error, as in the string lane.
        def parse_io(io)
          bridge = StreamBridge.new(@builder)
          ::Leptris::XML::SAX::Parser.new(bridge).parse_io(io)
        rescue ::Leptris::XML::ParseError, ::Leptris::XML::Error => e
          on_error(Moxml::ParseError.new(e.message))
        end

        def on_start_element(name, attributes = {}, namespaces = {})
          if attributes.empty? && namespaces.empty?
            @builder.start_element(name, NO_ATTRIBUTES)
            return
          end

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
