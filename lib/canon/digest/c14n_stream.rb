# frozen_string_literal: true

module Canon
  module Digest
    # Streaming Canonical XML writer — the inclusive C14N 1.0
    # rendering (W3C xml-c14n §2): every in-scope namespace binding is
    # rendered on the element where it first comes into scope and
    # omitted where it repeats the nearest rendered ancestor's value;
    # attributes sort by (namespace URI, local name); character data
    # coalesces across parser chunks with whitespace-only text nodes
    # dropped; comments are not rendered; document-level processing
    # instructions are emitted in document order, separated by LF.
    #
    # The whole-document inclusive form is byte-identical to the
    # in-memory C14N 1.1 lane outside the ledgered cases recorded in
    # spec/canon/digest_stream_parity_spec.rb (the subset-only C14N 1.1
    # rules — xml:base fixup, inherited xml:lang/xml:space, xml:id —
    # never apply to a whole document; PI payload whitespace arrives
    # normalized from the SAX seam; the SAX seam cannot tell a literal
    # attribute newline from one a character reference produced, so
    # attribute whitespace normalizes either way).
    #
    # SAX events follow the engine-neutral Canon::Xml::Sax protocol:
    # start_element(name, attrs), end_element(name), characters(text),
    # cdata(text), comment(text), processing_instruction(name, data),
    # error(message).
    class C14nStream
      XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"
      INITIAL_SCOPE = { "xml" => XML_NAMESPACE }.freeze
      WHITESPACE_ONLY = Canon::Xml::WhitespacePolicy::STRIP_ONLY
      ATTRIBUTE_WHITESPACE = /[\t\n\r]/
      URI_SCHEME = %r{\A[a-zA-Z][a-zA-Z0-9+.-]*:}
      LEADING_WHITESPACE = /\A[ \t\r\n]+/

      def initialize(sink)
        @sink = sink
        @encoder = Canon::Xml::CharacterEncoder.new
        @scopes = [INITIAL_SCOPE]
        @depth = 0
        @root_seen = false
        @errors = []
        @fatal_error = nil
        @pending_text = nil
        @writing_text = false
      end

      def start_element(name, attributes = [])
        return if @fatal_error

        close_text_node
        if attributes.empty?
          @scopes.push(@scopes.last)
          before_root_element
          @depth += 1
          @sink << "<" << name << ">"
          return
        end

        inherited = @scopes.last
        declarations, regular = split_attributes(attributes)
        scope = inherited
        rendered = nil
        if declarations
          declarations.each_value { |uri| validate_namespace!(uri) }
          scope = inherited.merge(declarations)
          rendered = render_namespaces(declarations, inherited)
        end
        @scopes.push(scope)
        before_root_element
        @depth += 1
        @sink << open_tag(name, rendered, regular, scope)
      end

      # A document-level processing instruction before the document
      # element is separated from it by LF (the native C14N lane's
      # document-order rendering).
      def before_root_element
        return unless @depth.zero? && !@root_seen

        @sink << "\n" if @sink.bytes.positive?
        @root_seen = true
      end

      def end_element(name)
        return if @fatal_error

        close_text_node
        @depth -= 1
        @scopes.pop
        @sink << "</#{name}>"
      end

      def characters(text)
        return if @fatal_error

        append_text(text)
      end

      def cdata(text)
        return if @fatal_error

        # CDATA is its own character-data node boundary: the in-memory
        # lanes (record stream and libxml2 alike) drop a whitespace-only
        # CDATA section without merging it into the neighbouring text.
        close_text_node
        append_text(text)
        close_text_node
      end

      # Comments are excluded from the digest's canonical form
      # (with_comments: false) — the event only closes the text node.
      def comment(_text)
        return if @fatal_error

        close_text_node
      end

      def processing_instruction(name, data)
        return if @fatal_error

        close_text_node
        payload = data.to_s.sub(LEADING_WHITESPACE, "")
        out = +""
        out << "\n" if @depth.zero? && @sink.bytes.positive?
        out << "<?" << name
        out << " " << payload unless payload.empty?
        out << "?>"
        @sink << out
      end

      def error(message)
        @errors << message.to_s
      end

      def warning(_message); end

      def finish
        raise @fatal_error if @fatal_error

        unless @errors.empty?
          raise Canon::ValidationError.new(@errors.first, format: :xml)
        end

        nil
      end

      def hexdigest
        @sink.hexdigest
      end

      private

      def split_attributes(attributes)
        declarations = nil
        regular = nil
        attributes.each do |attr_name, value|
          if attr_name == "xmlns"
            (declarations ||= {})[""] = value
          elsif attr_name.start_with?("xmlns:")
            (declarations ||= {})[attr_name[6..]] = value
          else
            (regular ||= []) << [attr_name, value]
          end
        end
        [declarations, regular]
      end

      # Recorded, not raised: an exception thrown inside a native FFI
      # SAX callback is swallowed on some platforms (Windows Ruby 4.1
      # FFI lane), so the error surfaces from finish, after the parse
      # returns to Ruby.
      def validate_namespace!(uri)
        return if uri.nil? || uri.empty?
        return if uri.match?(URI_SCHEME)
        return if @fatal_error

        @fatal_error = Canon::Error.new(
          "Relative namespace URI not allowed: #{uri}",
        )
      end

      # Declarations whose binding differs from the nearest rendered
      # ancestor scope, in prefix order (the default namespace first:
      # "xmlns" sorts before "xmlns:<prefix>"). An explicit xmlns=""
      # renders only as the undeclaration of a non-empty inherited
      # default: the XPath data model has no namespace node for an
      # empty default (XPath 1.0 §5.4, canon#420).
      def render_namespaces(declarations, inherited)
        entries = []
        declarations.each do |prefix, uri|
          next if prefix == "xml"
          next if uri == inherited[prefix]
          next if prefix.empty? && uri.empty? && inherited[""].to_s.empty?

          entries << if prefix.empty?
                       ["xmlns", uri]
                     else
                       ["xmlns:#{prefix}", uri]
                     end
        end
        entries.sort_by!(&:first)
        entries
      end

      def open_tag(name, rendered, regular, scope)
        out = +"<" << name
        rendered&.each do |prefix_text, uri|
          out << " " << prefix_text << '="' <<
            @encoder.encode_attribute(uri) << '"'
        end
        if regular
          out << formatted_attributes(regular, scope)
        end
        out << ">"
      end

      # Attribute axis: sort by (namespace URI, local name) with
      # document order as the tiebreak (two prefixes for one URI are
      # invalid XML but libxml2 keeps both, in order).
      def formatted_attributes(regular, scope)
        entries = regular.each_with_index.map do |(attr_name, value), index|
          colon = attr_name.index(":")
          if colon
            uri = scope[attr_name[0...colon]].to_s
            [uri, attr_name[(colon + 1)..], index, attr_name, value]
          else
            ["", attr_name, index, attr_name, value]
          end
        end
        entries.sort_by! { |uri, local, index, _, _| [uri, local, index] }
        out = +""
        entries.each do |_, _, _, attr_name, value|
          out << " " << attr_name << '="' <<
            @encoder.encode_attribute(normalize_attribute_whitespace(value.to_s)) <<
            '"'
        end
        out
      end

      # XML 1.0 §3.3.3 attribute-value normalization: literal
      # whitespace becomes a space. The streaming SAX transport does
      # not apply it (the in-memory parse does), and at the SAX seam
      # a literal newline and one from a character reference are the
      # same character — the raw-normalization choice is the ledgered
      # approximation.
      def normalize_attribute_whitespace(value)
        return value unless value.match?(ATTRIBUTE_WHITESPACE)

        value.tr("\t\n\r", "   ")
      end

      # Text-node state machine: a text node begins with the first
      # character-data event after markup and ends at the next markup
      # event. While the node is whitespace-only it stays pending (and
      # is dropped if it never gains content); the first non-blank
      # chunk flushes the pending prefix and everything after writes
      # through. Document-level text is never output.
      def append_text(text)
        return if text.nil? || text.empty? || @depth.zero?

        if @writing_text
          @sink << @encoder.encode_text(text)
        elsif text.match?(WHITESPACE_ONLY)
          (@pending_text ||= +"") << text
        elsif @pending_text
          @writing_text = true
          combined = @pending_text + text
          @pending_text = nil
          @sink << @encoder.encode_text(combined)
        else
          @writing_text = true
          @sink << @encoder.encode_text(text)
        end
      end

      def close_text_node
        @pending_text = nil
        @writing_text = false
      end
    end
  end
end
