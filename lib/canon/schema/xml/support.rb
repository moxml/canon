# frozen_string_literal: true

module Canon
  module Schema
    module XMLSchema
      # Shared XML schema adapter helpers: moxml document reading,
      # QName resolution, XSD built-in datatype descriptors, facet
      # parsing and IR construction.
      module Support
        module_function

        # Parses an XML schema document and returns its root element.
        #
        # @param source [String]
        # @return [Moxml::Element]
        def parse_xml(source)
          raise InvalidSchemaError, "XML schema source must be a String" unless
            source.is_a?(String)

          text = source.dup.force_encoding(Encoding::UTF_8)
          unless text.valid_encoding?
            raise InvalidSchemaError,
                  "XML schema source is not valid UTF-8"
          end
          begin
            doc = Canon::XmlParsing.moxml_context.parse(text)
          rescue StandardError => e
            raise InvalidSchemaError,
                  "invalid XML schema document: #{e.message}"
          end
          root = doc.root
          unless root
            raise InvalidSchemaError, "XML schema document has no root element"
          end

          root
        end

        def element_children(node)
          Canon::XmlParsing.children(node).select do |child|
            Canon::XmlParsing.element?(child)
          end
        end

        def local_name(node)
          Canon::XmlParsing.name(node).to_s
        end

        def namespace_uri(node)
          Canon::XmlParsing.namespace_uri(node).to_s
        end

        def attr(node, name)
          value = node[name.to_s]
          value.nil? || value.to_s.empty? ? nil : value.to_s
        end

        # In-scope namespace prefix map ("" key holds the default
        # namespace) for +node+.
        def namespace_map(node)
          chain = []
          current = node
          while current.is_a?(Moxml::Element)
            chain << current
            parent = current.parent
            current = parent.is_a?(Moxml::Element) ? parent : nil
          end
          chain.reverse.each_with_object({}) do |element, map|
            element.namespace_definitions.each do |definition|
              prefix = definition.prefix
              map[prefix.to_s] = definition.href.to_s
            end
          end
        end

        def split_qname(value)
          text = value.to_s
          return [nil, text] unless text.include?(":")

          text.split(":", 2)
        end

        # Resolves a QName attribute against the in-scope namespace map.
        # Returns [namespace_uri_or_nil, local_name].
        def resolve_qname(value, prefixes)
          prefix, local = split_qname(value)
          namespace = if prefix
                        prefixes[prefix]
                      else
                        prefixes[""]
                      end
          [namespace, local]
        end

        def builtin_xsd_type(qname, prefixes)
          namespace, local = resolve_qname(qname, prefixes)
          namespace == XSD_NS ? [true, local] : [false, local]
        end

        XSD_TYPE_SPACES = {
          "string" => :string,
          "normalizedString" => :normalized_string,
          "token" => :token,
          "language" => :token,
          "Name" => :token,
          "NCName" => :token,
          "NMTOKEN" => :token,
          "NMTOKENS" => :list,
          "ID" => :token,
          "IDREF" => :token,
          "IDREFS" => :list,
          "ENTITY" => :token,
          "ENTITIES" => :list,
          "anyURI" => :any_uri,
          "boolean" => :boolean,
          "decimal" => :decimal,
          "integer" => :integer,
          "nonNegativeInteger" => :integer,
          "positiveInteger" => :integer,
          "nonPositiveInteger" => :integer,
          "negativeInteger" => :integer,
          "long" => :integer,
          "int" => :integer,
          "short" => :integer,
          "byte" => :integer,
          "unsignedLong" => :integer,
          "unsignedInt" => :integer,
          "unsignedShort" => :integer,
          "unsignedByte" => :integer,
          "float" => :float,
          "double" => :double,
          "dateTime" => :date_time,
          "date" => :date,
          "time" => :time,
          "duration" => :duration,
          "gYear" => :integer,
          "gYearMonth" => :integer,
          "gMonth" => :integer,
          "gMonthDay" => :integer,
          "gDay" => :integer,
          "base64Binary" => :base64_binary,
          "hexBinary" => :hex_binary,
          "QName" => :qname,
          "NOTATION" => :string,
          "anySimpleType" => :any,
          "anyType" => :any,
        }.freeze

        XSD_TYPE_BASE = {
          "normalizedString" => "xs:string",
          "token" => "xs:normalizedString",
          "language" => "xs:token",
          "Name" => "xs:token",
          "NCName" => "xs:Name",
          "NMTOKEN" => "xs:token",
          "NMTOKENS" => "xs:token",
          "ID" => "xs:NCName",
          "IDREF" => "xs:NCName",
          "IDREFS" => "xs:NCName",
          "ENTITY" => "xs:NCName",
          "ENTITIES" => "xs:NCName",
          "integer" => "xs:decimal",
          "nonNegativeInteger" => "xs:integer",
          "positiveInteger" => "xs:nonNegativeInteger",
          "nonPositiveInteger" => "xs:integer",
          "negativeInteger" => "xs:nonPositiveInteger",
          "long" => "xs:integer",
          "int" => "xs:long",
          "short" => "xs:int",
          "byte" => "xs:short",
          "unsignedLong" => "xs:nonNegativeInteger",
          "unsignedInt" => "xs:unsignedLong",
          "unsignedShort" => "xs:unsignedInt",
          "unsignedByte" => "xs:unsignedShort",
          "float" => "xs:anySimpleType",
          "double" => "xs:anySimpleType",
          "dateTime" => "xs:anySimpleType",
          "date" => "xs:anySimpleType",
          "time" => "xs:anySimpleType",
          "duration" => "xs:anySimpleType",
          "gYear" => "xs:anySimpleType",
          "gYearMonth" => "xs:anySimpleType",
          "gMonth" => "xs:anySimpleType",
          "gMonthDay" => "xs:anySimpleType",
          "gDay" => "xs:anySimpleType",
          "anyURI" => "xs:anySimpleType",
          "boolean" => "xs:anySimpleType",
          "base64Binary" => "xs:anySimpleType",
          "hexBinary" => "xs:anySimpleType",
          "QName" => "xs:anySimpleType",
          "NOTATION" => "xs:anySimpleType",
        }.freeze

        XSD_TIMEZONES = {
          "dateTime" => :optional,
          "date" => :optional,
          "time" => :optional,
          "gYear" => :optional,
          "gYearMonth" => :optional,
          "gMonth" => :optional,
          "gMonthDay" => :optional,
          "gDay" => :optional,
        }.freeze

        # Built-in XSD datatype descriptor, or nil for a non-built-in
        # QName.
        def builtin_datatype(qname, prefixes = {})
          return nil unless qname

          namespace, local = resolve_qname(qname, prefixes)
          unless namespace == XSD_NS
            prefix, local = split_qname(qname)
            return nil unless %w[xs xsd].include?(prefix)
          end
          build_builtin_datatype(local)
        end

        def build_builtin_datatype(local)
          space_kind = XSD_TYPE_SPACES[local]
          return nil unless space_kind

          space = if %w[dateTime date time].include?(local)
                    ValueSpace.new(kind: space_kind,
                                   timezone: XSD_TIMEZONES[local])
                  else
                    ValueSpace.new(kind: space_kind)
                  end
          if ["NMTOKENS", "IDREFS", "ENTITIES"].include?(local)
            space = ValueSpace.new(
              kind: :list,
              items: [ValueSpace.new(kind: :token)],
            )
          end
          Datatype.new(
            name: "xs:#{local}",
            base: XSD_TYPE_BASE[local] || "xs:anySimpleType",
            derived_by: if ["anySimpleType", "anyType"].include?(local)
                          nil
                        else
                          :restriction
                        end,
            value_space: space,
          )
        end

        # Parses XSD facet element children (minLength, pattern,
        # enumeration, whiteSpace, ...) into a facets hash.
        def parse_facets(elements, _prefixes = {})
          facets = {}
          elements.each do |element|
            name = local_name(element)
            value = attr(element, "value")
            next unless value

            key = name.to_sym
            converted = convert_facet_value(name, value)
            facets[key] = if key == :enumeration
                            Array(facets[key]) << converted
                          else
                            converted
                          end
          end
          facets
        end

        def convert_facet_value(name, value)
          case name
          when "length", "minLength", "maxLength", "totalDigits",
               "fractionDigits"
            Integer(value)
          when "minInclusive", "maxInclusive", "minExclusive", "maxExclusive"
            value.match?(/[.eE]/) ? Float(value) : Integer(value)

          when "whiteSpace"
            value.to_sym
          else
            value
          end
        rescue ArgumentError
          value
        end

        # Builds with a base datatype and additional facets.
        def with_facets(datatype, facets)
          return datatype if facets.nil? || facets.empty?

          Datatype.new(
            name: datatype&.name || "xs:anySimpleType",
            base: datatype&.base,
            derived_by: datatype&.derived_by,
            value_space: datatype&.value_space,
            facets: (datatype&.facets || {}).merge(facets),
          )
        end

        # Builds a root schema Node and IR around extracted declarations.
        def build_ir(dialect:, properties:, definitions: {}, metadata: {})
          root = Node.new(
            kind: :schema,
            name: dialect.to_s,
            path: "",
            properties: properties,
            metadata: metadata.merge(dialect: dialect.to_s),
          )
          IR.new(dialect: dialect.to_s, root: root,
                 definitions: definitions)
        end

        # Resolves a named reference against an XML schema IR.
        def resolve_reference(schema_ir, reference)
          return nil if reference.nil?
          return schema_ir if reference.is_a?(IR)

          local = reference.to_s.split(":").last
          ["", "group/", "attributeGroup/", "attribute/", "element/"].each do |prefix|
            key = prefix.empty? ? local : "#{prefix}#{local}"
            found = schema_ir.definition(key)
            return found if found
          end
          if schema_ir.root.properties.key?(local)
            return schema_ir.root.properties[local]
          end

          builtin_datatype(reference)
        end

        def unsupported(metadata, message)
          list = (metadata[:unsupported] ||= [])
          list << message
          metadata
        end
      end
    end
  end
end
