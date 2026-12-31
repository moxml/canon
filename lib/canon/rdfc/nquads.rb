# frozen_string_literal: true

module Canon
  module Rdfc
    # An RDF IRI term: the unescaped character string inside `<...>`.
    class Iri
      # @return [String] the unescaped IRI
      attr_reader :value

      # @param value [String] the unescaped IRI
      def initialize(value)
        @value = value
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(Iri) && other.value == @value
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @value].hash
      end
    end

    # An RDF blank node term: the label without its `_:` prefix.
    class BlankNode
      # @return [String] the label without `_:`
      attr_reader :label

      # @param label [String] the label without `_:`
      def initialize(label)
        @label = label
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(BlankNode) && other.label == @label
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @label].hash
      end
    end

    # An RDF literal term: lexical form, datatype IRI and optional
    # language tag.
    class Literal
      # @return [String] unescaped lexical form
      attr_reader :lexical_form

      # @return [String] datatype IRI ({XSD_STRING} for a plain literal,
      #   {RDF_LANGSTRING} for a language-tagged literal, or the explicit
      #   datatype)
      attr_reader :datatype

      # @return [String, nil] language tag without `@`, or nil
      attr_reader :language

      # @param lexical_form [String] the unescaped lexical form
      # @param datatype [String] the datatype IRI
      # @param language [String, nil] the language tag without `@`
      def initialize(lexical_form, datatype, language = nil)
        @lexical_form = lexical_form
        @datatype = datatype
        @language = language
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(Literal) &&
          other.lexical_form == @lexical_form &&
          other.datatype == @datatype &&
          other.language == @language
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @lexical_form, @datatype, @language].hash
      end
    end

    # One RDF quad: a triple plus its graph.
    class Quad
      # @return [Iri, BlankNode] subject
      attr_reader :subject

      # @return [String] predicate IRI (unescaped)
      attr_reader :predicate

      # @return [Iri, BlankNode, Literal] object
      attr_reader :object

      # @return [Iri, BlankNode, nil] graph label; nil is the default
      #   graph
      attr_reader :graph

      # @param subject [Iri, BlankNode] subject
      # @param predicate [String] predicate IRI (unescaped)
      # @param object [Iri, BlankNode, Literal] object
      # @param graph [Iri, BlankNode, nil] graph label
      def initialize(subject, predicate, object, graph = nil)
        @subject = subject
        @predicate = predicate
        @object = object
        @graph = graph
      end

      # @param other [Object] another value
      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(Quad) &&
          other.subject == @subject && other.predicate == @predicate &&
          other.object == @object && other.graph == @graph
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @subject, @predicate, @object, @graph].hash
      end
    end

    # An RDF dataset: a set of quads (identical quads are stored once),
    # in first-appearance order.
    class Dataset
      # @return [Array<Quad>] the quads in first-appearance order
      attr_reader :quads

      # @param quads [Array<Quad>] the dataset quads
      def initialize(quads = [])
        @quads = quads
      end

      # @return [Integer] number of quads
      def size
        @quads.length
      end
      alias length size

      # @return [Boolean] true when the dataset has no quads
      def empty?
        @quads.empty?
      end

      # @param other [Object] another value
      # @return [Boolean] value equality (quads in order)
      def ==(other)
        other.is_a?(Dataset) && other.quads == @quads
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @quads].hash
      end
    end

    # The N-Quads syntax surface: a strict RDF 1.1 N-Quads parser and
    # the canonical N-Quads serializer (RDFC-1.0 Appendix A).
    #
    # Parsing follows the [N-Quads](https://www.w3.org/TR/n-quads/)
    # grammar: IRIs are `<...>` with `\u`/`\U` escapes and must be
    # absolute; literals are `"..."` with `ECHAR`/`UCHAR` escapes,
    # optional `@langtag` (datatype `rdf:langString`) or
    # `^^<datatype>` (datatype `xsd:string` when absent); blank node
    # labels follow the Turtle `BLANK_NODE_LABEL` productions; the
    # optional fourth term names the graph (absent = default graph).
    # Comments (`#` outside an IRI or literal to end of line) and
    # horizontal whitespace are tokens; statements are line-terminated
    # (`LF`, `CR` or `CRLF`).
    #
    # Serialization writes one statement per line, single spaces,
    # `ECHAR` for `BS HT LF FF CR " \`, `UCHAR` with uppercase hex for
    # `U+0000..=U+0007`, `U+000B`, `U+000E..=U+001F`, `U+007F` and the
    # XML 1.1 non-characters `U+FFFE`/`U+FFFF`, native characters
    # everywhere else, an omitted `xsd:string` datatype IRI, and each
    # statement ending ` .\n`.
    class NQuads
      # Characters that must be written as an uppercase `UCHAR` inside a
      # literal: `U+0000..=U+0007`, `U+000B`, `U+000E..=U+001F`,
      # `U+007F` and `U+FFFE`/`U+FFFF`.
      UCHAR_RANGES = [0x00..0x07, 0x0B..0x0B, 0x0E..0x1F].freeze
      UCHAR_SINGLES = [0x7F, 0xFFFE, 0xFFFF].freeze

      # `ECHAR` short escapes for literal lexical forms, keyed by code
      # point.
      LITERAL_ESCAPES = {
        0x08 => "\\b", 0x09 => "\\t", 0x0A => "\\n", 0x0C => "\\f",
        0x0D => "\\r", 0x22 => '\\"', 0x5C => "\\\\"
      }.freeze

      # Characters not allowed literally in an `IRIREF` (apart from
      # `U+0000..=U+0020`, checked by code point).
      IRI_REF_FORBIDDEN = /[<>"{}|^`\\]/

      class << self
        # Parses a strict N-Quads document into a dataset.
        #
        # @param input [String] a strict N-Quads document
        # @return [Dataset] the parsed dataset (duplicate quads collapse)
        # @raise [Canon::NQuadsParseError] malformed input
        # @raise [Canon::SizeLimitExceededError] past {MAX_QUADS}
        def parse(input)
          LineParser.parse_dataset(input)
        end

        # Serializes a dataset to canonical N-Quads, sorting the
        # statements into code point order and joining them (each ends
        # with ` .\n`). Blank nodes keep their current labels; callers
        # relabel them with the issued identifiers map first.
        #
        # @param dataset [Dataset] the dataset to serialize
        # @return [String] canonical N-Quads
        def serialize(dataset)
          statements = dataset.quads.map { |quad| serialize_quad(quad) }
          statements.sort!
          statements.join
        end

        # Serializes one quad to a canonical N-Quads statement ending in
        # ` .\n`, keeping its blank node labels.
        #
        # @param quad [Quad] the quad to serialize
        # @return [String] one canonical N-Quads statement
        def serialize_quad(quad)
          serialize_quad_with(quad)
        end

        # Serializes a quad in canonical N-Quads form with blank node
        # labels resolved by the block (the returned label replaces the
        # input label after `_:`). Used by the canonicalization hashes
        # to emit `_:a`/`_:z` placeholders.
        #
        # @param quad [Quad] the quad to serialize
        # @yieldparam label [String] the blank node label without `_:`
        # @yieldreturn [String] the label to write
        # @return [String] one canonical N-Quads statement
        def serialize_quad_with(quad, &resolve)
          out = +""
          write_term(quad.subject, out, &resolve)
          out << " " << write_iri(quad.predicate) << " "
          write_term(quad.object, out, &resolve)
          if quad.graph
            out << " "
            write_term(quad.graph, out, &resolve)
          end
          out << " .\n"
          out
        end

        # Serializes one term in canonical N-Quads form (no trailing
        # space).
        #
        # @param term [Iri, BlankNode, Literal] the term
        # @return [String] the canonical term
        def serialize_term(term)
          out = +""
          write_term(term, out)
          out
        end

        private

        # Writes one term to +out+; a blank node label is resolved
        # through +resolve+ when given.
        def write_term(term, out, &resolve)
          case term
          when Iri
            out << write_iri(term.value)
          when BlankNode
            label = resolve ? yield(term.label) : term.label
            out << "_:" << label
          when Literal
            write_literal(term, out)
          else
            raise Canon::RdfcError, "unknown RDF term: #{term.class}"
          end
        end

        # Writes a literal: quoted canonical lexical form, then `@lang`
        # or a non-`xsd:string` `^^<datatype>`.
        def write_literal(literal, out)
          out << '"'
          write_literal_lexical(literal.lexical_form, out)
          out << '"'
          if literal.language
            out << "@" << literal.language
          elsif literal.datatype != XSD_STRING
            out << "^^" << write_iri(literal.datatype)
          end
        end

        # Writes an IRI in canonical N-Quads `IRIREF` form: characters
        # outside the `IRIREF` production become uppercase `\uXXXX`
        # escapes; every other character is native.
        def write_iri(iri)
          out = +"<"
          iri.each_char do |ch|
            code = ch.ord
            out << (iri_forbidden?(ch, code) ? format("\\u%04X", code) : ch)
          end
          out << ">"
          out
        end

        # Writes a literal lexical form in canonical N-Quads
        # `STRING_LITERAL_QUOTE` form (RDFC-1.0 Appendix A).
        def write_literal_lexical(lexical, out)
          lexical.each_char do |ch|
            code = ch.ord
            escape = LITERAL_ESCAPES[code]
            out << if escape
                     escape
                   elsif must_uchar?(code)
                     format("\\u%04X", code)
                   else
                     ch
                   end
          end
        end

        # True when the character must be written as `UCHAR` inside a
        # literal.
        def must_uchar?(code)
          UCHAR_SINGLES.include?(code) ||
            UCHAR_RANGES.any? { |range| range.cover?(code) }
        end

        # True for characters not allowed literally in an `IRIREF`.
        def iri_forbidden?(char, code)
          code <= 0x20 || IRI_REF_FORBIDDEN.match?(char)
        end
      end

      # The line-oriented strict N-Quads statement parser.
      #
      # Internal to the N-Quads surface: constructed per input line with
      # its 1-based line number. Errors are {Canon::NQuadsParseError}s
      # carrying "line N, column M: ...".
      class LineParser
        # Unicode ranges of the Turtle `PN_CHARS_BASE` production.
        PN_CHARS_BASE_RANGES = [
          0x41..0x5A, 0x61..0x7A, 0xC0..0xD6, 0xD8..0xF6, 0xF8..0x2FF,
          0x370..0x37D, 0x37F..0x1FFF, 0x200C..0x200D, 0x2070..0x218F,
          0x2C00..0x2FEF, 0x3001..0xD7FF, 0xF900..0xFDCF, 0xFDF0..0xFFFD,
          0x10000..0xEFFFF
        ].freeze

        # Unicode ranges of the Turtle `PN_CHARS` additional characters.
        PN_CHARS_EXTRA_RANGES = [0x300..0x36F, 0x203F..0x2040].freeze

        # Horizontal whitespace tokens of the N-Quads grammar.
        HORIZONTAL_WS = [" ", "\t"].freeze

        # Decoded `ECHAR` escapes for literal lexical forms.
        LITERAL_ESCAPE_DECODE = {
          "t" => "\t", "b" => "\b", "n" => "\n", "r" => "\r",
          "f" => "\f", '"' => '"', "'" => "'", "\\" => "\\"
        }.freeze

        # Markers introducing a `UCHAR` escape.
        UCHAR_ESCAPE_MARKERS = %w[u U].freeze

        SUBJECT_ERROR =
          "where an IRI or blank node subject is required"
        OBJECT_ERROR =
          "where an IRI, blank node or literal object is required"
        GRAPH_ERROR =
          "where an IRI or blank node graph label is required"

        class << self
          # Parses a whole N-Quads document line by line (CR, LF or CRLF
          # terminated), deduplicating quads and enforcing {MAX_QUADS}.
          def parse_dataset(input)
            text = normalize_input(input)
            quads = []
            seen = {}
            line_number = 0
            split_lines(text).each do |line|
              line_number += 1
              quad = new(line, line_number).parse_line
              next if quad.nil? || seen.key?(quad)

              if quads.length >= MAX_QUADS
                raise Canon::SizeLimitExceededError.new(
                  :rdfc_quads, MAX_QUADS + 1, MAX_QUADS
                )
              end
              seen[quad] = true
              quads << quad
            end
            Dataset.new(quads)
          end

          private

          # Coerces +input+ to a valid UTF-8 String (without mutating it).
          def normalize_input(input)
            unless input.is_a?(String)
              raise Canon::NQuadsParseError,
                    "N-Quads input must be a String (got #{input.class})"
            end
            text = if input.encoding == Encoding::UTF_8
                     input
                   else
                     input.dup.force_encoding(Encoding::UTF_8)
                   end
            unless text.valid_encoding?
              raise Canon::NQuadsParseError,
                    "N-Quads input is not valid UTF-8"
            end
            text
          end

          # Splits on CR, LF or CRLF (one EOL each).
          def split_lines(text)
            text.split(/\r\n|\r|\n/, -1)
          end
        end

        # @param line [String] the line content without its terminator
        # @param line_number [Integer] 1-based line number
        def initialize(line, line_number)
          @line = line
          @line_number = line_number
          @pos = 0
        end

        # Parses one line into a {Quad}, or nil for a blank or
        # comment-only line.
        #
        # @return [Quad, nil] the parsed quad
        # @raise [Canon::NQuadsParseError] malformed statement
        def parse_line
          skip_ws_and_comment
          return nil if at_end?

          quad = parse_statement
          skip_ws_and_comment
          raise error("unexpected content after statement terminator") unless at_end?

          quad
        end

        private

        # Builds a positioned parse error (1-based line and column).
        def error(message)
          column = @pos + 1
          Canon::NQuadsParseError.new(
            "line #{@line_number}, column #{column}: #{message}",
            line: @line_number, column: column,
          )
        end

        def at_end?
          @pos >= @line.length
        end

        def peek
          @line[@pos]
        end

        def starts_with?(prefix)
          @line[@pos, prefix.length] == prefix
        end

        # Skips spaces, tabs and a trailing `#` comment (which consumes
        # the rest of the line).
        def skip_ws_and_comment
          loop do
            case peek
            when " ", "\t"
              @pos += 1
            when "#"
              @pos = @line.length
              return
            else
              return
            end
          end
        end

        def skip_horizontal_ws
          loop do
            ch = peek
            break unless HORIZONTAL_WS.include?(ch)

            @pos += 1
          end
        end

        def parse_statement
          subject = parse_subject
          skip_ws_and_comment
          predicate = parse_predicate
          skip_ws_and_comment
          object = parse_object
          skip_horizontal_ws
          graph = parse_graph_term
          Quad.new(subject, predicate, object, graph)
        end

        def parse_graph_term
          case peek
          when "."
            @pos += 1
            nil
          when nil
            raise error("expected '.' terminator")
          else
            graph = parse_graph_label
            skip_ws_and_comment
            raise error("expected '.' terminator") unless peek == "."

            @pos += 1
            graph
          end
        end

        def parse_subject
          ch = peek
          case ch
          when "<" then Iri.new(parse_iri_ref)
          when "_" then parse_blank_node_term(ch, SUBJECT_ERROR)
          when '"' then raise error("a literal is not allowed as subject")
          when nil then raise error("expected subject")
          else raise error("unexpected character #{ch.inspect} #{SUBJECT_ERROR}")
          end
        end

        def parse_predicate
          ch = peek
          case ch
          when "<" then parse_iri_ref
          when nil then raise error("expected predicate")
          else
            raise error("unexpected character #{ch.inspect} " \
                        "where an IRI predicate is required")
          end
        end

        def parse_object
          ch = peek
          case ch
          when "<" then Iri.new(parse_iri_ref)
          when "_" then parse_blank_node_term(ch, OBJECT_ERROR)
          when '"' then parse_literal
          when nil then raise error("expected object")
          else raise error("unexpected character #{ch.inspect} #{OBJECT_ERROR}")
          end
        end

        def parse_graph_label
          ch = peek
          case ch
          when "<" then Iri.new(parse_iri_ref)
          when "_" then parse_blank_node_term(ch, GRAPH_ERROR)
          when nil
            raise error("expected graph label or '.' terminator")
          else raise error("unexpected character #{ch.inspect} #{GRAPH_ERROR}")
          end
        end

        # Parses a blank node in subject/object/graph position, or raises
        # the position's +message+ when `_:` does not follow.
        def parse_blank_node_term(char, message)
          unless starts_with?("_:")
            raise error("unexpected character #{char.inspect} #{message}")
          end

          BlankNode.new(parse_blank_node_label)
        end

        # Parses an `IRIREF` (the unescaped IRI string); validates that
        # it is absolute.
        def parse_iri_ref
          @pos += 1
          iri = +""
          loop do
            ch = peek
            raise error("unterminated IRI: expected '>'") if ch.nil?

            case ch
            when ">"
              @pos += 1
              break
            when "\\"
              @pos += 1
              iri << parse_uchar_escape
            else
              raise error(invalid_iri_char_message(ch)) if iri_char_forbidden?(ch)

              @pos += 1
              iri << ch
            end
          end
          problem = absolute_iri_problem(iri)
          raise error("invalid IRI <#{iri}>: #{problem}") if problem

          iri
        end

        def invalid_iri_char_message(char)
          format("invalid character U+%04X in IRI (use a \\u escape)",
                 char.ord)
        end

        # Characters not allowed literally in an `IRIREF`.
        def iri_char_forbidden?(char)
          char.ord <= 0x20 || IRI_REF_FORBIDDEN.match?(char)
        end

        # Parses the `uXXXX` or `UXXXXXXXX` part of a `UCHAR` escape (the
        # backslash has already been consumed).
        def parse_uchar_escape
          digits = uchar_digit_count
          @pos += 1
          code = 0
          digits.times do
            ch = peek
            raise error("truncated \\u escape sequence") if ch.nil?

            value = hex_digit(ch)
            if value.nil?
              raise error(format("invalid hex digit %s in \\u escape sequence",
                                 ch.inspect))
            end
            @pos += 1
            code = (code * 16) + value
          end
          unicode_scalar(code)
        end

        def uchar_digit_count
          case peek
          when "u" then 4
          when "U" then 8
          when nil then raise error("unterminated escape sequence")
          else
            ch = peek
            raise error("invalid escape '\\#{ch}' " \
                        "(expected \\uXXXX, \\UXXXXXXXX or an ECHAR)")
          end
        end

        # Numeric value of one hex digit, or nil.
        def hex_digit(char)
          code = char.ord
          return code - 0x30 if code.between?(0x30, 0x39)
          return code - 0x41 + 10 if code.between?(0x41, 0x46)
          return code - 0x61 + 10 if code.between?(0x61, 0x66)

          nil
        end

        # Converts +code+ to a character, refusing surrogates and values
        # beyond U+10FFFF.
        def unicode_scalar(code)
          if code > 0x10FFFF || code.between?(0xD800, 0xDFFF)
            raise error(format("escape \\u%X is not a Unicode scalar value",
                               code))
          end

          [code].pack("U")
        end

        # Parses a `STRING_LITERAL_QUOTE` plus its optional language tag
        # or datatype.
        def parse_literal
          @pos += 1
          lexical_form = +""
          loop do
            char = peek
            raise error("unterminated string literal: expected '\"'") if char.nil?

            if char == '"'
              @pos += 1
              break
            end
            if char == "\\"
              @pos += 1
              lexical_form << parse_literal_escape
            else
              lexical_form << char
              @pos += 1
            end
          end
          parse_literal_suffix(lexical_form)
        end

        # Parses the language tag or `^^<datatype>` after the closing
        # quote (or restores the position for a plain literal).
        def parse_literal_suffix(lexical_form)
          after_quote = @pos
          skip_horizontal_ws
          if peek == "@"
            return Literal.new(lexical_form, RDF_LANGSTRING,
                               parse_language_tag)
          end
          if starts_with?("^^")
            @pos += 2
            skip_horizontal_ws
            raise error("expected an IRI after '^^'") unless peek == "<"

            return Literal.new(lexical_form, parse_iri_ref)
          end
          @pos = after_quote
          Literal.new(lexical_form, XSD_STRING)
        end

        # Parses an `ECHAR` or `UCHAR` escape inside a string literal
        # (the backslash has already been consumed).
        def parse_literal_escape
          char = peek
          if (decoded = LITERAL_ESCAPE_DECODE[char])
            @pos += 1
            decoded
          elsif UCHAR_ESCAPE_MARKERS.include?(char)
            parse_uchar_escape
          elsif char.nil?
            raise error("unterminated escape sequence")
          else
            raise error("invalid escape '\\#{char}' in string literal")
          end
        end

        # Parses a language tag after `@`.
        def parse_language_tag
          @pos += 1
          start = @pos
          @pos += 1 while ascii_letter?(peek)
          if @pos == start
            raise error("invalid language tag: expected [A-Za-z]+ after '@'")
          end

          while peek == "-"
            @pos += 1
            subtag_start = @pos
            @pos += 1 while ascii_alphanumeric?(peek)
            if @pos == subtag_start
              raise error("invalid language tag: empty subtag after '-'")
            end
          end
          @line[start...@pos]
        end

        # Parses a Turtle `BLANK_NODE_LABEL` after `_:`.
        def parse_blank_node_label
          @pos += 2
          rest = @line[@pos..] || ""
          first = rest[0]
          raise error("expected a blank node label after '_:'") if first.nil?

          unless pn_chars_u?(first) || ascii_digit?(first)
            raise error("invalid blank node label: #{first.inspect} " \
                        "cannot start a label")
          end
          label_length = blank_node_label_length(rest)
          label = rest[0, label_length]
          @pos += label_length
          label
        end

        # Length in characters of a valid blank node label starting at
        # the beginning of +rest+ (trailing dots are not part of it).
        def blank_node_label_length(rest)
          last_valid_end = 1
          index = 1
          while index < rest.length
            ch = rest[index]
            if pn_chars?(ch)
              last_valid_end = index + 1
            elsif ch != "."
              break
            end
            index += 1
          end
          last_valid_end
        end

        def ascii_letter?(char)
          return false if char.nil?

          code = char.ord
          code.between?(0x41, 0x5A) || code.between?(0x61, 0x7A)
        end

        def ascii_digit?(char)
          return false if char.nil?

          code = char.ord
          code.between?(0x30, 0x39)
        end

        def ascii_alphanumeric?(char)
          ascii_letter?(char) || ascii_digit?(char)
        end

        def pn_chars_base?(char)
          code = char.ord
          PN_CHARS_BASE_RANGES.any? { |range| range.cover?(code) }
        end

        def pn_chars_u?(char)
          pn_chars_base?(char) || char == "_" || char == ":"
        end

        def pn_chars?(char)
          return true if pn_chars_u?(char)
          return true if char == "-" || ascii_digit?(char) || char == "\u00B7"

          code = char.ord
          PN_CHARS_EXTRA_RANGES.any? { |range| range.cover?(code) }
        end

        # Returns why +iri+ is not an absolute IRI (an RFC 3987 IRI with
        # a scheme), or nil when it is.
        def absolute_iri_problem(iri)
          first = iri[0]
          if first.nil?
            return "an IRI must not be empty"
          end
          unless ascii_letter?(first)
            return "an IRI scheme must start with an ASCII letter"
          end

          iri[1..].each_char do |ch|
            return nil if ch == ":"
            next if ascii_alphanumeric?(ch) || ch == "+" || ch == "-" ||
              ch == "."

            return "an IRI must begin with an absolute scheme (scheme ':')"
          end
          "an IRI must begin with an absolute scheme (scheme ':')"
        end
      end
    end
  end
end
