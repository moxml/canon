# frozen_string_literal: true

module Canon
  module Digest
    # Streaming Canonical XML writer — the inclusive C14N 1.0
    # rendering (W3C xml-c14n §2): every in-scope namespace binding is
    # rendered on the element where it first comes into scope and
    # omitted where it repeats the nearest rendered ancestor's value;
    # attributes sort by (namespace URI, local name); character data
    # coalesces across parser chunks; whitespace-only text nodes are
    # dropped under the in-memory lanes' per-element classification
    # (libxml2 XML_PARSE_NOBLANKS areBlanks, mirrored by the Ruby lane
    # and WhitespacePolicy.prune_ignorable_blanks: a blank run survives
    # when it is the element's only content, when its preceding kept
    # sibling is a text node, when the element's first kept child is a
    # text node, or while the element is under an inherited
    # xml:space="preserve" — see #close_text); comments are not
    # rendered; document-level
    # processing instructions are emitted in document order, separated
    # by LF.
    #
    # The whole-document inclusive form is byte-identical to the
    # in-memory C14N 1.1 lane outside the ledgered cases recorded in
    # spec/canon/digest_stream_parity_spec.rb (the subset-only C14N 1.1
    # apex-attribute rules — xml:base fixup, inherited xml:lang/xml:space
    # rendering, xml:id — never apply to a whole document; xml:space is
    # consulted by the blank-run classification in both lanes; PI
    # payload whitespace arrives normalized from the SAX seam; the SAX
    # seam cannot tell a literal attribute newline from one a character
    # reference produced, so attribute whitespace normalizes either
    # way; the SAX seam cannot tell a whitespace run a character
    # reference produced from a literal one, so a character-reference
    # blank run between element children follows the literal-run rule).
    #
    # SAX events follow the engine-neutral Canon::Xml::Sax protocol:
    # start_element(name, attrs), end_element(name), characters(text),
    # cdata(text), comment(text), processing_instruction(name, data),
    # error(message).
    #
    # Bytes are assembled in a fixed-size write buffer and handed to
    # the sink in large chunks: the sink's per-call bookkeeping and
    # method dispatch is the streaming writer's single largest cost on
    # a many-small-events document, and one buffered chunk per 64 KB
    # costs the same bounded memory as the sink's own buffer.
    class C14nStream
      include Canon::Xml::Sax::DirectHandler

      XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"
      INITIAL_SCOPE = { "xml" => XML_NAMESPACE }.freeze
      WHITESPACE_ONLY = Canon::Xml::WhitespacePolicy::STRIP_ONLY
      ATTRIBUTE_WHITESPACE = /[\t\n\r]/
      ATTRIBUTE_ESCAPABLE = /[&<"\t\n\r]/
      TEXT_ESCAPABLE = Canon::Xml::CharacterEncoder::TEXT_ESCAPABLE
      URI_SCHEME = %r{\A[a-zA-Z][a-zA-Z0-9+.-]*:}
      LEADING_WHITESPACE = /\A[ \t\r\n]+/
      WRITE_BUFFER = 65_536
      SPACE = 0x20

      def initialize(sink)
        @sink = sink
        @encoder = Canon::Xml::CharacterEncoder.new
        @scope = INITIAL_SCOPE
        @scope_depth = 0
        @scope_stack = []
        @depth = 0
        # Per-open-element whitespace classification state (parallel to
        # the element stack, indexed by depth - 1), mirroring libxml2's
        # areBlanks heuristic: whether the element's first kept child is
        # a text node, whether its most recent kept child is a text
        # node, whether it has any kept child at all, and the effective
        # xml:space preserve state inherited from its ancestors (until
        # the element's own xml:space sets it).
        @first_text = []
        @prev_text = []
        @has_children = []
        @space_preserve = []
        @root_seen = false
        @errors = []
        @fatal_error = nil
        @text = nil
        @out = +""
        @regular_attrs = []
        @output_started = false
      end

      def start_element(name, attributes = [])
        return if @fatal_error

        close_text(false)
        out = @out
        if !@root_seen && @depth.zero?
          out << "\n" if @output_started
          @root_seen = true
          @output_started = true
        elsif @depth.positive?
          @has_children[@depth - 1] = true
          @prev_text[@depth - 1] = false
        end
        @depth += 1
        @first_text << false
        @prev_text << false
        @has_children << false
        if attributes.empty?
          @space_preserve << (@space_preserve.last || false)
          out << "<" << name << ">"
        else
          write_attributed_tag(out, name, attributes)
          @space_preserve << xml_space_preserve(attributes)
        end
        if out.bytesize >= WRITE_BUFFER
          @sink << out
          out.clear
        end
      end

      def end_element(name)
        return if @fatal_error

        close_text(true)
        @first_text.pop
        @prev_text.pop
        @has_children.pop
        @space_preserve.pop
        if @scope_depth == @depth
          @scope_depth, @scope = @scope_stack.pop
        end
        @depth -= 1
        out = @out
        out << "</" << name << ">"
        if out.bytesize >= WRITE_BUFFER
          @sink << out
          out.clear
        end
      end

      # Text-node state machine: a text node begins with the first
      # character-data event after markup and ends at the next markup
      # event. While the node is whitespace-only it stays pending until
      # the boundary decides whether it survives (#close_text); the
      # first non-blank chunk attaches the node (element has a text
      # child) and flushes the pending prefix, and everything after
      # writes through. Document-level text is never output.
      #
      # @text holds the whole state in one variable: nil (closed),
      # true (writing through) or the pending whitespace buffer.
      def characters(text)
        return if @fatal_error
        return if text.nil? || text.empty? || @depth.zero?

        out = @out
        state = @text
        if state.nil?
          byte = text.getbyte(0)
          if byte <= SPACE && text.match?(WHITESPACE_ONLY)
            @text = text.dup
            return
          end
          @text = true
          attach_text
          out << (text.match?(TEXT_ESCAPABLE) ? @encoder.encode_text(text) : text)
        elsif state == true
          out << (text.match?(TEXT_ESCAPABLE) ? @encoder.encode_text(text) : text)
        else
          byte = text.getbyte(0)
          if byte <= SPACE && text.match?(WHITESPACE_ONLY)
            state << text
            return
          end
          @text = true
          attach_text
          state << text
          out << @encoder.encode_text(state)
        end
        if out.bytesize >= WRITE_BUFFER
          @sink << out
          out.clear
        end
      end

      # CDATA is its own character-data node: a blank run inside it is
      # literal content (the in-memory lanes keep a whitespace-only
      # CDATA section verbatim), and a CDATA child is never a text node
      # for the blank-run classification (libxml2's xmlNodeIsText is
      # false for CDATA), so it counts neither as the element's first
      # child text nor as a preceding text sibling.
      def cdata(text)
        return if @fatal_error

        close_text(false)
        mark_child
        return if text.nil? || text.empty? || @depth.zero?

        out = @out
        out << (text.match?(TEXT_ESCAPABLE) ? @encoder.encode_text(text) : text)
        if out.bytesize >= WRITE_BUFFER
          @sink << out
          out.clear
        end
      end

      # Comments are excluded from the digest's canonical form
      # (with_comments: false) — the event closes the text node and is
      # a child for the blank-run classification.
      def comment(_text)
        return if @fatal_error

        close_text(false)
        mark_child
      end

      def processing_instruction(name, data)
        return if @fatal_error

        close_text(false)
        mark_child
        payload = data.to_s.sub(LEADING_WHITESPACE, "")
        out = @out
        if @depth.zero?
          out << "\n" if @output_started
          @output_started = true
        end
        out << "<?" << name
        out << " " << payload unless payload.empty?
        out << "?>"
        if out.bytesize >= WRITE_BUFFER
          @sink << out
          out.clear
        end
      end

      # The leptris SAX error callback carries source position; the
      # engine-neutral protocol's error(message) is the first argument.
      def error(message, _line = 0, _column = 0)
        @errors << message.to_s
      end

      alias cdata_block cdata

      def warning(_message); end

      def finish
        raise @fatal_error if @fatal_error

        unless @errors.empty?
          raise Canon::ValidationError.new(@errors.first, format: :xml)
        end

        flush_output
        nil
      end

      def hexdigest
        flush_output
        @sink.hexdigest
      end

      private

      # Close the pending character-data node at a markup boundary and
      # classify a whitespace-only run the way the in-memory lanes do
      # (libxml2 XML_PARSE_NOBLANKS's areBlanks heuristic, mirrored by
      # WhitespacePolicy.prune_ignorable_blanks): a blank run is dropped
      # unless it is the element's only content before its end tag (a
      # whitespace-only leaf such as `<spec>\n</spec>`), its immediately
      # preceding kept sibling is a text node, its element's first kept
      # child is a text node (the last-child-text / first-child-text
      # mixed-content checks — text between elements that is not the
      # first child does not keep a later blank run), or the element is
      # under an inherited xml:space="preserve" (until a descendant sets
      # xml:space="default"). A run that became non-blank is already
      # attached and needs no decision; a kept run becomes a text child
      # for the checks above.
      #
      # @param before_end_tag [Boolean] the markup is the closing tag
      #   of the current element
      def close_text(before_end_tag)
        state = @text
        @text = nil
        return unless state.is_a?(String)
        return if @depth.zero?

        depth = @depth - 1
        return unless @space_preserve[depth] || @prev_text[depth] ||
          @first_text[depth] || (before_end_tag && !@has_children[depth])

        @first_text[depth] = true unless @has_children[depth]
        @has_children[depth] = true
        @prev_text[depth] = true
        out = @out
        # Whitespace is usually spaces/tabs/newlines; a kept CR (from
        # `&#xD;`, the only way a literal CR reaches the text lane) must
        # serialize as the character reference C14N 1.1 §2.3 prescribes.
        out << (state.match?(TEXT_ESCAPABLE) ? @encoder.encode_text(state) : state)
        return unless out.bytesize >= WRITE_BUFFER

        @sink << out
        out.clear
      end

      # Effective xml:space state for the element being opened. Attribute
      # names arrive lexically prefixed from the SAX transport, so the
      # binding is resolved through the element's in-scope namespaces
      # (@scope, already updated with the element's own declarations by
      # #write_attributed_tag): an xml:space attribute with value
      # "preserve" forces preservation, "default" ends inherited
      # preservation, and any other value (or no attribute) inherits the
      # parent's effective state.
      def xml_space_preserve(attributes)
        inherited = @space_preserve.last || false
        attributes.each do |pair|
          attr_name = pair[0]
          colon = attr_name.index(":")
          next unless colon
          next unless attr_name[(colon + 1)..] == "space"
          next unless @scope[attr_name[0...colon]] == XML_NAMESPACE

          value = pair[1].to_s
          return true if value == "preserve"
          return false if value == "default"

          return inherited
        end
        inherited
      end

      # A non-blank chunk attached (or finished) the current text node:
      # the element now has a text child.
      def attach_text
        depth = @depth - 1
        @first_text[depth] = true unless @has_children[depth]
        @has_children[depth] = true
        @prev_text[depth] = true
      end

      # Mark a non-text child (element, CDATA, comment, PI) on the
      # open parent element.
      def mark_child
        return if @depth.zero?

        depth = @depth - 1
        @has_children[depth] = true
        @prev_text[depth] = false
      end

      def flush_output
        return if @out.empty?

        @sink << @out
        @out.clear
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

      # An element carrying attributes: split namespace declarations
      # from the regular attributes, open the element's namespace
      # scope, and render the tag — declarations first in prefix order,
      # then the attribute axis sorted by (namespace URI, local name)
      # with document order as the tiebreak (two prefixes for one URI
      # are invalid XML but libxml2 keeps both, in order). Unprefixed
      # attributes carry the empty namespace URI, so the common
      # all-unprefixed, already-sorted case emits in one pass without
      # building or sorting entries.
      def write_attributed_tag(out, name, attributes)
        inherited = @scope
        declarations = nil
        regular = @regular_attrs
        regular.clear
        plain = true
        sorted = true
        previous = nil
        attributes.each do |pair|
          attr_name = pair[0]
          # A namespace declaration is "xmlns" or "xmlns:" followed by a
          # non-empty prefix. The malformed name "xmlns:" (empty prefix)
          # is not a declaration: libxml2 and the Ruby lane keep it as a
          # literal unprefixed attribute (namespaces/err_1.xml).
          if attr_name.start_with?("xmlns") &&
              (attr_name.bytesize == 5 ||
               (attr_name.bytesize > 6 && attr_name.getbyte(5) == 58))
            if attr_name.bytesize == 5
              (declarations ||= {})[""] = pair[1]
            else
              (declarations ||= {})[attr_name[6..]] = pair[1]
            end
          else
            if plain
              colon = attr_name.index(":")
              if colon && colon < attr_name.bytesize - 1
                plain = false
              else
                sorted = false if previous && attr_name < previous
                previous = attr_name
              end
            end
            regular << pair
          end
        end
        scope = inherited
        rendered = nil
        if declarations
          declarations.each_value { |uri| validate_namespace!(uri) }
          @scope_stack << [@scope_depth, inherited]
          @scope_depth = @depth
          scope = inherited.merge(declarations)
          @scope = scope
          rendered = render_namespaces(declarations, inherited)
        end
        out << "<" << name
        rendered&.each do |prefix_text, uri|
          out << " " << prefix_text << '="' <<
            @encoder.encode_attribute(uri) << '"'
        end
        if plain
          if sorted
            emit_attributes(out, regular)
          else
            emit_attributes(out, sort_plain_attributes(regular))
          end
        else
          emit_namespaced_attributes(out, regular, scope)
        end
        out << ">"
      end

      # Insertion sort by name — stable (equal names keep document
      # order) and allocation-free beyond the duplicated array; the
      # attribute axis of a real element is a handful of names.
      def sort_plain_attributes(regular)
        sorted = regular.dup
        index = 1
        while index < sorted.size
          current = sorted[index]
          cursor = index - 1
          while cursor >= 0 && sorted[cursor][0] > current[0]
            sorted[cursor + 1] = sorted[cursor]
            cursor -= 1
          end
          sorted[cursor + 1] = current
          index += 1
        end
        sorted
      end

      def emit_attributes(out, pairs)
        pairs.each do |pair|
          attr_name = pair[0]
          value = pair[1].to_s
          out << " " << attr_name << '="'
          out << if value.match?(ATTRIBUTE_ESCAPABLE)
                   @encoder.encode_attribute(
                     normalize_attribute_whitespace(value),
                   )
                 else
                   value
                 end
          out << '"'
        end
      end

      def emit_namespaced_attributes(out, regular, scope)
        entries = regular.each_with_index.map do |pair, index|
          attr_name = pair[0]
          colon = attr_name.index(":")
          if colon
            uri = scope[attr_name[0...colon]].to_s
            [uri, attr_name[(colon + 1)..], index, attr_name, pair[1]]
          else
            ["", attr_name, index, attr_name, pair[1]]
          end
        end
        entries.sort_by! { |uri, local, index, _, _| [uri, local, index] }
        entries.each do |_, _, _, attr_name, value|
          value = value.to_s
          out << " " << attr_name << '="'
          out << if value.match?(ATTRIBUTE_ESCAPABLE)
                   @encoder.encode_attribute(
                     normalize_attribute_whitespace(value),
                   )
                 else
                   value
                 end
          out << '"'
        end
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
    end
  end
end
