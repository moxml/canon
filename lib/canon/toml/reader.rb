# frozen_string_literal: true

module Canon
  module Toml
    # Reads the moxml TOML face's canonical TOML emission back into the
    # parsed value tree (Hash tables in document order, Arrays, and the
    # TOML scalars, date-times as {Canon::Toml::Datetime}).
    #
    # Canon Ruby does not read the engine's Ruby object graph directly
    # because that materialization is lossy for two TOML types: a local
    # time becomes a String (indistinguishable from a string value, its
    # fraction rounded to milliseconds), and the `datetime_policy:
    # :string` view drops fractional seconds. The moxml TOML face's
    # document dump (`Moxml::TOML.document` + the retained document's
    # `#dump`) carries every value exactly, so canon parses the document
    # through `Moxml::TOML.document`, emits its canonical text with
    # `#dump`, and reads that canonical text. The text is a strict
    # subset of TOML (no comments, no multi-line strings or arrays, no
    # dotted keys — sections are `[path]` / `[[path]]` headers), so this
    # reader is a small line-oriented scanner, not a TOML parser: the
    # grammar, validation and TOML 1.1 features all belong to the moxml
    # TOML face (the teptris engine).
    #
    # The value tree it produces is the same model canon-rs builds from
    # `teptris::Value`; the node count enforces the hazard limit
    # (`Canon::Toml::MAX_NODES`).
    class Reader
      # A single TOML emission line, with the node-counting budget.
      class Parser
        BARE_CHAR = /[A-Za-z0-9_-]/
        VALUE_DELIMITERS = [",", "]", "}"].freeze
        DATE = /\A(\d{4})-(\d{2})-(\d{2})\z/
        DATETIME = /\A(\d{4})-(\d{2})-(\d{2})[Tt ](\d{2}):(\d{2})(?::(\d{2}))?(?:\.(\d+))?(?:([Zz])|([+-])(\d{2}):(\d{2}))?\z/
        TIME = /\A(\d{2}):(\d{2})(?::(\d{2}))?(?:\.(\d+))?\z/
        INTEGER = /\A[-+]?\d+\z/
        FLOAT = /\A[-+]?(?:\d+\.\d*|\.\d+|\d+)(?:[eE][-+]?\d+)?\z/

        def initialize(text, max_nodes)
          @text = text
          @max_nodes = max_nodes
          @root = {}
          @current = @root
          @nodes = 1
        end

        def parse
          @text.each_line do |raw|
            line = raw.end_with?("\n") ? raw[0...-1] : raw
            next if line.empty?

            read_line(line)
          end
          @root
        end

        private

        def read_line(line)
          if line.start_with?("[[")
            open_array_of_tables(header_path(line, "[[", "]]"))
          elsif line.start_with?("[")
            open_table(header_path(line, "[", "]"))
          else
            read_key_value(line)
          end
        end

        # -- statements -----------------------------------------------------

        def header_path(line, open, close)
          unless line.end_with?(close)
            raise TomlError, "malformed section header in TOML emission: #{line.inspect}"
          end

          inner = line[open.length...(line.length - close.length)]
          parse_key_path(inner)
        end

        def parse_key_path(text)
          path = []
          index = 0
          while index < text.length
            key, index = parse_key_component(text, index)
            path << key
            next if index >= text.length
            unless text[index] == "."
              raise TomlError, "malformed key path in TOML emission: #{text.inspect}"
            end

            index += 1
          end
          raise TomlError, "empty key path in TOML emission" if path.empty?

          path
        end

        def read_key_value(line)
          key, index = parse_key_component(line, 0)
          unless line[index, 3] == " = "
            raise TomlError, "malformed key/value line in TOML emission: #{line.inspect}"
          end

          value, finish = parse_value(line, index + 3)
          unless finish == line.length
            raise TomlError, "trailing text after value in TOML emission: #{line.inspect}"
          end

          @current[key] = value
          count_value(value)
        end

        def open_table(path)
          parent = resolve_parent(path)
          key = path.last
          existing = parent[key]
          table =
            if existing.nil?
              created = {}
              parent[key] = created
              bump!
              created
            elsif existing.is_a?(Hash)
              existing
            else
              raise TomlError, "TOML emission redefines #{path.join('.')} as a table"
            end
          @current = table
        end

        def open_array_of_tables(path)
          parent = resolve_parent(path)
          key = path.last
          existing = parent[key]
          array =
            if existing.nil?
              created = []
              parent[key] = created
              bump!
              created
            elsif existing.is_a?(Array)
              existing
            else
              raise TomlError, "TOML emission redefines #{path.join('.')} as an array of tables"
            end
          element = {}
          array << element
          bump!
          @current = element
        end

        # Resolves the parent table of a section header. A path component
        # that names an array of tables descends into its last element
        # (the section applies to the most recently opened element).
        def resolve_parent(path)
          node = @root
          path[0..-2].each do |component|
            child = node[component]
            node =
              case child
              when Hash
                child
              when Array
                child.last || raise(TomlError, "TOML emission descends into an empty array")
              when nil
                created = {}
                node[component] = created
                bump!
                created
              else
                raise TomlError, "TOML emission descends into scalar #{component.inspect}"
              end
          end
          node
        end

        # -- values ---------------------------------------------------------

        def parse_value(text, index)
          case text[index]
          when "[" then parse_array(text, index)
          when "{" then parse_inline_table(text, index)
          when "'" then parse_literal(text, index)
          when '"' then parse_basic(text, index)
          when nil
            raise TomlError, "missing value in TOML emission"
          else parse_bare_value(text, index)
          end
        end

        def parse_array(text, index)
          result = []
          index += 1
          return [result, index + 1] if text[index] == "]"

          loop do
            value, index = parse_value(text, index)
            result << value
            case text[index]
            when ","
              index += 1
              index += 1 if text[index] == " "
            when "]"
              return [result, index + 1]
            else
              raise TomlError, "malformed array in TOML emission"
            end
          end
        end

        def parse_inline_table(text, index)
          result = {}
          index += 1
          return [result, index + 1] if text[index] == "}"

          loop do
            key, index = parse_key_component(text, index)
            unless text[index, 3] == " = "
              raise TomlError, "malformed inline table in TOML emission"
            end

            value, index = parse_value(text, index + 3)
            result[key] = value
            case text[index]
            when ","
              index += 1
              index += 1 if text[index] == " "
            when "}"
              return [result, index + 1]
            else
              raise TomlError, "malformed inline table in TOML emission"
            end
          end
        end

        # Parses one key component: bare, literal-quoted or basic-quoted.
        def parse_key_component(text, index)
          case text[index]
          when "'" then parse_literal(text, index)
          when '"' then parse_basic(text, index)
          else
            start = index
            index += 1 while index < text.length && text[index].match?(BARE_CHAR)
            if index == start
              raise TomlError, "expected a key in TOML emission: #{text.inspect}"
            end

            [text[start...index], index]
          end
        end

        def parse_literal(text, index)
          raise TomlError, "malformed literal string in TOML emission" unless text[index] == "'"

          finish = index + 1
          finish += 1 while finish < text.length && text[finish] != "'"
          raise TomlError, "unterminated literal string in TOML emission" if finish >= text.length

          [text[(index + 1)...finish], finish + 1]
        end

        def parse_basic(text, index)
          raise TomlError, "malformed string in TOML emission" unless text[index] == '"'

          out = +""
          index += 1
          loop do
            char = text[index]
            raise TomlError, "unterminated string in TOML emission" if char.nil?

            case char
            when '"'
              return [out, index + 1]
            when "\\"
              escape = text[index + 1]
              case escape
              when "b" then out << "\b"
              when "t" then out << "\t"
              when "n" then out << "\n"
              when "f" then out << "\f"
              when "r" then out << "\r"
              when '"' then out << '"'
              when "\\" then out << "\\"
              when "u" then out << unicode_escape(text, index + 2, 4)
              when "U" then out << unicode_escape(text, index + 2, 8)
              else
                raise TomlError, "unknown escape \\#{escape} in TOML emission"
              end
              index += escape_width(escape)
            else
              out << char
              index += 1
            end
          end
        end

        # Characters consumed by an escape sequence including the
        # backslash: `\uXXXX` is 6, `\UXXXXXXXX` is 10, the rest 2.
        def escape_width(escape)
          case escape
          when "u" then 6
          when "U" then 10
          else 2
          end
        end

        def unicode_escape(text, index, width)
          digits = text[index, width]
          unless digits.is_a?(String) && digits.match?(/\A[0-9A-Fa-f]{#{width}}\z/)
            raise TomlError, "malformed unicode escape in TOML emission"
          end

          [digits.to_i(16)].pack("U")
        end

        def parse_bare_value(text, index)
          start = index
          index += 1 while index < text.length && !VALUE_DELIMITERS.include?(text[index])
          token = text[start...index].strip
          raise TomlError, "missing value in TOML emission" if token.empty?

          [classify_bare(token), index]
        end

        def classify_bare(token)
          case token
          when "true" then return true
          when "false" then return false
          when "nan", "+nan", "-nan" then return Float::NAN
          when "inf", "+inf" then return Float::INFINITY
          when "-inf" then return -Float::INFINITY
          end

          datetime = parse_datetime_token(token)
          return datetime unless datetime.nil?

          return Integer(token, 10) if token.match?(INTEGER)

          if token.match?(FLOAT) && token.match?(/[.eE]/)
            return Float(token)
          end

          raise TomlError, "unexpected TOML value in emission: #{token.inspect}"
        end

        def parse_datetime_token(token)
          if (match = DATE.match(token))
            return Datetime.new(kind: :date, year: match[1].to_i,
                                month: match[2].to_i, day: match[3].to_i)
          end

          if (match = DATETIME.match(token))
            if match[8]
              kind = :offset
              offset = 0
            elsif match[9]
              kind = :offset
              seconds = (match[10].to_i * 3600) + (match[11].to_i * 60)
              offset = match[9] == "-" ? -seconds : seconds
            else
              kind = :local
              offset = 0
            end
            return Datetime.new(
              kind: kind, year: match[1].to_i, month: match[2].to_i,
              day: match[3].to_i, hour: match[4].to_i, minute: match[5].to_i,
              second: (match[6] || "0").to_i, nanosecond: nanosecond(match[7]),
              offset_seconds: offset
            )
          end

          if (match = TIME.match(token))
            return Datetime.new(
              kind: :time, hour: match[1].to_i, minute: match[2].to_i,
              second: (match[3] || "0").to_i, nanosecond: nanosecond(match[4])
            )
          end

          nil
        end

        # The nanosecond value of a fractional-second digit string
        # (right-padded/truncated to 9 digits, the engine's precision).
        def nanosecond(fraction)
          return 0 if fraction.nil?

          "#{fraction}000000000"[0, 9].to_i
        end

        # -- node accounting ------------------------------------------------

        def bump!
          @nodes += 1
          if @nodes > @max_nodes
            raise SizeLimitExceededError.new(:toml_nodes, @nodes, @max_nodes)
          end
        end

        def count_value(value)
          bump!
          case value
          when Array then value.each { |item| count_value(item) }
          when Hash then value.each_value { |item| count_value(item) }
          end
        end
      end

      # Parses the engine's canonical TOML emission.
      #
      # @param text [String] the emitted canonical TOML
      # @param max_nodes [Integer] the node-count hazard limit
      # @return [Hash] the root table
      # @raise [Canon::TomlError] when the emission does not match the
      #   canonical-emission grammar
      # @raise [Canon::SizeLimitExceededError] past `max_nodes`
      def self.parse(text, max_nodes: Canon::Toml::MAX_NODES)
        Parser.new(text, max_nodes).parse
      end
    end
  end
end
