# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/BlockNesting, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity

module Canon
  module Schema
    module XMLSchema
      # DTD schema reader producing the Schema IR: ELEMENT content models
      # (sequence, choice, mixed, EMPTY, ANY) and ATTLIST declarations
      # (types, defaults, #REQUIRED/#IMPLIED/#FIXED, ID/IDREF/IDREFS).
      module DTD
        QUOTE_CHARS = ['"', "'"].freeze
        SEPARATORS = [",", "|"].freeze

        module_function

        # @param source [String] DTD text or an XML document with an
        #   internal DTD subset
        # @return [Canon::Schema::IR]
        def load(source)
          raise InvalidSchemaError, "DTD source must be a String" unless
            source.is_a?(String)

          text, root_name = extract_dtd(source)
          declarations = scan_declarations(text)
          build_ir(declarations, root_name)
        end

        # Extracts the internal DTD subset from an XML document when
        # present, otherwise returns the source as-is.
        def extract_dtd(source)
          if (match = source.match(
            /\A\s*(?:<\?xml[^>]*\?>\s*)?(?:<!--.*?-->\s*)*<!DOCTYPE\s+([^\s\[]+)[^>\[]*\[(.*?)\]\s*>/mu,
          ))
            return [match[2], Support.split_qname(match[1]).last]
          end

          [source, nil]
        end

        def scan_declarations(text)
          clean = text.gsub(/<!--.*?-->/m, "")
          declarations = []
          index = 0
          while (start = clean.index("<!", index))
            body, next_index = read_declaration(clean, start + 2)
            break unless body

            declarations << body.strip
            index = next_index
          end
          declarations
        end

        def read_declaration(text, index)
          buffer = +""
          quote = nil
          while index < text.length
            char = text[index]
            if quote
              buffer << char
              quote = nil if char == quote
            elsif QUOTE_CHARS.include?(char)
              quote = char
              buffer << char
            elsif char == ">"
              return [buffer, index + 1]
            else
              buffer << char
            end
            index += 1
          end
          [nil, index]
        end

        def build_ir(declarations, root_name)
          elements = {}
          attributes = Hash.new { |hash, key| hash[key] = [] }
          metadata = {
            dialect: "dtd",
            root_element: root_name,
            unsupported: [],
          }
          declarations.each do |declaration|
            case declaration.split(/\s+/, 2).first
            when "ELEMENT"
              parse_element(declaration, elements, metadata)
            when "ATTLIST"
              parse_attlist(declaration, attributes, metadata)
            when "ENTITY", "NOTATION"
              next
            when nil then next
            else
              note_unsupported(metadata, "DTD declaration #{declaration[0, 16]}")
            end
          end
          properties = {}
          elements.each do |name, spec|
            attr_list = attributes.key?(name) ? attributes[name] : []
            attr_nodes = if attr_list.is_a?(Hash)
                           attr_list
                         else
                           build_attributes(attr_list, name)
                         end
            element_identities = []
            attr_nodes.each_value do |attr|
              attr.identities.each { |identity| element_identities << identity }
            end
            properties[name] = Node.new(
              kind: :element,
              name: name,
              path: "/elements/#{escape(name)}",
              content_model: spec[:content_model],
              properties: attr_nodes,
              identities: element_identities,
              metadata: spec[:metadata],
            )
          end
          Support.build_ir(
            dialect: :dtd,
            properties: properties,
            metadata: metadata,
          )
        end

        def note_unsupported(metadata, message)
          metadata[:unsupported] << message unless
            metadata[:unsupported].include?(message)
        end

        def parse_element(declaration, elements, metadata)
          rest = declaration.sub(/\A\s*ELEMENT\s+/, "")
          match = rest.match(/\A(\S+)\s+(.*)\z/m)
          unless match
            note_unsupported(metadata, "malformed ELEMENT declaration")
            return
          end
          name = match[1]
          model_text = match[2].strip
          model, element_metadata = parse_content_model(
            name, model_text, metadata
          )
          elements[name] = {
            content_model: model,
            metadata: element_metadata,
          }
        end

        def parse_content_model(name, text, metadata)
          base_path = "/elements/#{escape(name)}/content"
          case text
          when "EMPTY"
            [ContentModel.new(kind: :sequence, children: []),
             { dtd_content: "EMPTY", mixed: false }]
          when "ANY"
            [ContentModel.new(kind: :wildcard, namespace: "#any",
                              process_contents: :lax),
             { dtd_content: "ANY", mixed: false }]
          when /\A\(#PCDATA\)\z/
            text_node = Node.new(kind: :text, name: "#PCDATA",
                                 path: "#{base_path}/text")
            [ContentModel.new(kind: :sequence, children: [text_node]),
             { dtd_content: text, mixed: false, text_only: true }]
          else
            begin
              parser = ModelParser.new(text, base_path)
              model = parser.parse
            rescue InvalidSchemaError => e
              note_unsupported(metadata,
                               "content model for #{name}: #{e.message}")
              return [nil, { dtd_content: text }]
            end
            mixed = contains_text?(model)
            [model, { dtd_content: text, mixed: mixed }]
          end
        end

        def contains_text?(model)
          return false unless model.is_a?(ContentModel)

          model.children.any? do |child|
            if child.is_a?(Node)
              child.kind == :text ||
                (child.content_model && contains_text?(child.content_model))
            elsif child.is_a?(ContentModel)
              contains_text?(child)
            else
              false
            end
          end
        end

        def parse_attlist(declaration, attributes, metadata)
          rest = declaration.sub(/\A\s*ATTLIST\s+/, "")
          tokens = tokenize(rest)
          element_name = tokens.shift
          return unless element_name && element_name[0] == :word

          element = element_name[1]
          index = 0
          while index < tokens.length
            attr_token = tokens[index]
            index += 1
            unless attr_token && attr_token[0] == :word
              note_unsupported(metadata,
                               "malformed ATTLIST near #{element}")
              break
            end
            attr_name = attr_token[1]
            type_token = tokens[index]
            index += 1
            unless type_token
              note_unsupported(metadata,
                               "missing attribute type for #{element}/#{attr_name}")
              break
            end
            type_text = type_token[1]
            if type_token[0] == :word && type_text == "NOTATION"
              notation = tokens[index]
              index += 1
              type_text = "NOTATION #{notation[1] if notation}"
            end
            default_token = tokens[index]
            index += 1
            default_kind = :optional
            default_value = nil
            fixed_value = nil
            if default_token
              case default_token[0]
              when :quoted
                default_value = default_token[1]
              when :word
                case default_token[1]
                when "#REQUIRED"
                  default_kind = :required
                when "#IMPLIED"
                  default_kind = :optional
                when "#FIXED"
                  fixed_token = tokens[index]
                  index += 1
                  fixed_value = fixed_token ? fixed_token[1] : ""
                  default_kind = :fixed
                else
                  note_unsupported(metadata,
                                   "attribute default #{default_token[1]}")
                end
              end
            end
            attributes[element] << {
              name: attr_name,
              type: type_text,
              use: default_kind,
              default: default_value,
              fixed: fixed_value,
            }
          end
        end

        def identity_kind_for(type_text, attr_name)
          return :xml_id if attr_name == "xml:id"

          case type_text.to_s.upcase
          when "ID" then :id
          when "IDREF", "IDREFS" then :idref
          end
        end

        def tokenize(text)
          tokens = []
          index = 0
          while index < text.length
            char = text[index]
            if char.match?(/\s/)
              index += 1
            elsif QUOTE_CHARS.include?(char)
              value, index = read_quoted(text, index)
              tokens << [:quoted, value]
            elsif char == "("
              value, index = read_balanced(text, index)
              tokens << [:group, value]
            else
              start = index
              while index < text.length &&
                  !text[index].match?(/\s/) &&
                  text[index] != "(" && text[index] != ")" &&
                  text[index] != '"' && text[index] != "'"
                index += 1
              end
              token = text[start...index]
              tokens << [:word, token]
              if token.upcase == "NOTATION" && text[index] == "("
                group, index = read_balanced(text, index)
                tokens << [:group, group]
              end
            end
          end
          tokens
        end

        def read_quoted(text, index)
          quote = text[index]
          index += 1
          buffer = +""
          while index < text.length && text[index] != quote
            buffer << text[index]
            index += 1
          end
          [buffer, index + 1]
        end

        def read_balanced(text, index)
          depth = 0
          buffer = +""
          while index < text.length
            char = text[index]
            buffer << char
            depth += 1 if char == "("
            depth -= 1 if char == ")"
            index += 1
            break if depth.zero?
          end
          [buffer, index]
        end

        def build_attributes(specs, _element_name)
          specs.each_with_object({}) do |spec, out|
            node = build_attribute(spec)
            out[node.name] = node
          end
        end

        def build_attribute(spec)
          type = spec[:type]
          datatype, facets, enum_values = attribute_type(type)
          metadata = {
            dtd_type: type,
            use: spec[:use],
          }
          cardinality = case spec[:use]
                        when :required
                          Cardinality.new(min: 1, max: 1)
                        else
                          Cardinality.new(min: 0, max: 1)
                        end
          Node.new(
            kind: :attribute,
            name: spec[:name],
            path: "/attributes/#{escape(spec[:name])}",
            cardinality: cardinality,
            default: spec[:default].nil? ? UNDEFINED : spec[:default],
            fixed: spec[:fixed].nil? ? UNDEFINED : spec[:fixed],
            datatype: datatype,
            facets: facets,
            enum: enum_values,
            identities: attribute_identities(spec),
            metadata: metadata,
          )
        end

        def attribute_identities(spec)
          kind = identity_kind_for(spec[:type], spec[:name])
          return [] unless kind

          [Identity.new(kind: kind, name: spec[:name],
                        fields: ["@#{spec[:name]}"])]
        end

        def attribute_type(type)
          upper = type.to_s.upcase
          case upper
          when "CDATA"
            [datatype("xs:string", :string), {}, nil]
          when "ID"
            [datatype("xs:ID", :token, base: "xs:NCName"), {}, nil]
          when "IDREF"
            [datatype("xs:IDREF", :token, base: "xs:NCName"), {}, nil]
          when "IDREFS"
            [datatype("xs:IDREFS", :list, base: "xs:NCName",
                                          items: [ValueSpace.new(kind: :token)]), {}, nil]
          when "NMTOKEN"
            [datatype("xs:NMTOKEN", :token), {}, nil]
          when "NMTOKENS"
            [datatype("xs:NMTOKENS", :list,
                      items: [ValueSpace.new(kind: :token)]), {}, nil]
          when "ENTITY"
            [datatype("xs:ENTITY", :token), {}, nil]
          when "ENTITIES"
            [datatype("xs:ENTITIES", :list,
                      items: [ValueSpace.new(kind: :token)]), {}, nil]
          when /\ANOTATION\s+\((.*)\)\z/m
            values = split_enumeration(Regexp.last_match(1))
            [datatype("xs:NOTATION", :qname), { enumeration: values }, values]
          else
            if type.to_s.start_with?("(")
              values = split_enumeration(type.to_s)
              [datatype("xs:NMTOKEN", :token),
               { enumeration: values }, values]
            else
              [datatype("xs:string", :string), {}, nil]
            end
          end
        end

        def datatype(name, space_kind, base: nil, items: nil)
          space = if space_kind == :list
                    ValueSpace.new(kind: :list, items: items || [])
                  else
                    ValueSpace.new(kind: space_kind)
                  end
          Datatype.new(name: name, base: base, derived_by: :restriction,
                       value_space: space)
        end

        def split_enumeration(text)
          inner = text.to_s.strip
          inner = inner[1...-1] if inner.start_with?("(") && inner.end_with?(")")
          inner.split("|").map(&:strip).reject(&:empty?)
        end

        def escape(value)
          value.to_s.gsub("~", "~0").gsub("/", "~1")
        end

        # Recursive-descent content-model parser for DTD element models.
        class ModelParser
          def initialize(text, base_path)
            @text = text
            @base = base_path
            @index = 0
          end

          def parse
            skip_space
            unless peek == "("
              raise InvalidSchemaError, "expected '(' in #{@text.inspect}"
            end

            model = parse_group
            suffix = parse_occurrence
            if suffix
              model = ContentModel.new(
                kind: model.kind,
                children: model.children,
                cardinality: occurrence(suffix),
              )
            end

            skip_space
            unless eos?
              raise InvalidSchemaError,
                    "unexpected content model text #{@text[@index..].inspect}"
            end
            model
          end

          private

          def parse_group
            expect("(")
            children = []
            separator = nil
            loop do
              skip_space
              children << parse_term
              skip_space
              char = peek
              if SEPARATORS.include?(char)
                separator ||= char
                if separator != char
                  raise InvalidSchemaError,
                        "mixed separators in content model"
                end
                advance
              elsif char == ")"
                advance
                break
              else
                raise InvalidSchemaError,
                      "unexpected #{char.inspect} in content model"
              end
            end
            kind = separator == "|" ? :choice : :sequence
            ContentModel.new(kind: kind, children: children)
          end

          def parse_term
            skip_space
            if peek == "("
              model = parse_group
              suffix = parse_occurrence
              cardinality = occurrence(suffix)
              Node.new(
                kind: :group,
                path: "#{@base}/group#{@index}",
                content_model: model,
                cardinality: cardinality,
              )
            else
              name = parse_name
              kind = name == "#PCDATA" ? :text : :element
              suffix = parse_occurrence
              Node.new(
                kind: kind,
                name: name,
                path: "#{@base}/#{name}",
                cardinality: occurrence(suffix),
              )
            end
          end

          def parse_name
            start = @index
            while @index < @text.length &&
                @text[@index].match?(/[\w.:#-]/)
              @index += 1
            end
            if start == @index
              raise InvalidSchemaError,
                    "expected a name in content model at #{@index}"
            end
            @text[start...@index]
          end

          def parse_occurrence
            char = peek
            return nil unless %w[? * +].include?(char)

            advance
            char
          end

          def occurrence(suffix)
            case suffix
            when "?" then Cardinality.new(min: 0, max: 1)
            when "*" then Cardinality.new(min: 0, max: nil)
            when "+" then Cardinality.new(min: 1, max: nil)
            else Cardinality.new(min: 1, max: 1)
            end
          end

          def expect(char)
            unless peek == char
              raise InvalidSchemaError,
                    "expected #{char.inspect} at #{@index}"
            end
            advance
          end

          def peek
            @text[@index]
          end

          def advance
            @index += 1
          end

          def skip_space
            @index += 1 while @text[@index]&.match?(/\s/)
          end

          def eos?
            @index >= @text.length
          end
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/BlockNesting, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
