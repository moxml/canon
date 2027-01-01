# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity

module Canon
  module Schema
    # JSON Schema 2020-12 loader into the {Canon::Schema::IR}.
    #
    # Covers the structural and annotation vocabulary needed by the
    # schema-aware comparison layer: type sets, enum/const, numeric and
    # string facets, required/properties/patternProperties/
    # additionalProperties/unevaluatedProperties/propertyNames,
    # items/prefixItems/contains, oneOf/anyOf/allOf/not, dependency
    # keywords, default/fixed/profile identity annotations, local $ref
    # resolution and safe refusal of remote references.
    #
    # Unsupported: remote references (`RemoteRefError`), dialects other
    # than 2020-12 (`UnsupportedDialectError`) and `$dynamicRef`
    # (`InvalidSchemaError`). XML/XSD/DTD/RELAX NG and SHACL/ShEx
    # adapters are tracked in moxml/canon#546 and #552; native YAML/TOML
    # typing in #547/#548.
    module JSONSchema
      SUPPORTED_DIALECT = JSON_SCHEMA_2020_12
      TYPES = %i[object array string number integer boolean null].freeze
      TYPE_ALIASES = {
        "object" => :object, "array" => :array, "string" => :string,
        "number" => :number, "integer" => :integer,
        "boolean" => :boolean, "null" => :null
      }.freeze

      FACET_KEYS = %i[
        minimum maximum exclusiveMinimum exclusiveMaximum multipleOf
        minLength maxLength pattern format contentEncoding contentMediaType
        minItems maxItems uniqueItems minProperties maxProperties
        minContains maxContains
      ].freeze

      KNOWN_KEYWORDS = %w[
        $schema $id $anchor $comment $ref $defs definitions $dynamicRef
        type enum const default fixed properties patternProperties
        additionalProperties unevaluatedProperties propertyNames required
        items prefixItems contains minItems maxItems uniqueItems minContains
        maxContains oneOf anyOf allOf not dependentRequired dependentSchemas
        minimum maximum exclusiveMinimum exclusiveMaximum multipleOf
        minLength maxLength pattern format contentEncoding contentMediaType
        title description examples deprecated readOnly writeOnly
        x-key x-primary-key x-identity x-identities x-unique x-fixed
        x-key-name
      ].freeze

      module_function

      # Loads a JSON Schema 2020-12 document.
      #
      # @param source [Hash, String] schema Hash or JSON text; a schema
      #   may instead be given as keyword-style keys (Ruby hash-call form)
      # @param dialect [String, nil] expected dialect (must be 2020-12)
      # @return [Canon::Schema::IR]
      def load(source = nil, dialect: nil, **document)
        source = document if source.nil? && !document.empty?
        raw = parse_source(source)
        validate_source!(raw)
        resolved_dialect = if dialect
                             normalize_dialect(dialect)
                           else
                             declared_dialect(raw)
                           end
        Loader.new(raw, dialect: resolved_dialect).ir
      end

      def parse_source(source)
        case source
        when Hash, true, false then source
        when String then Canon::JsonParsing.parse(source)
        else
          raise InvalidSchemaError,
                "JSON Schema source must be a Hash or JSON String, " \
                "got #{source.class}"
        end
      end

      def validate_source!(raw)
        return if raw == true || raw == false || raw.is_a?(Hash)

        raise InvalidSchemaError,
              "JSON Schema must be an object or boolean, got #{raw.class}"
      end

      def declared_dialect(raw)
        return SUPPORTED_DIALECT unless raw.is_a?(Hash)

        value = raw["$schema"] || raw[:$schema]
        return SUPPORTED_DIALECT if value.nil?

        normalize_dialect(value)
      end

      def normalize_dialect(value)
        text = value.to_s.delete_suffix("#").sub(/\Ahttp:/, "https:")
        return SUPPORTED_DIALECT if text == SUPPORTED_DIALECT

        raise UnsupportedDialectError,
              "unsupported JSON Schema dialect: #{value.inspect} " \
              "(only 2020-12 is supported)"
      end

      # Builds the IR from the raw schema document.
      class Loader
        def initialize(raw, dialect:)
          @raw = raw
          @dialect = dialect
          @definitions = {}
          @ref_cache = {}
          @building = []
          @root = nil
        end

        def ir
          @root = build_node(@raw, path: "", pointer: "#")
          @definitions = build_definitions
          IR.new(
            dialect: @dialect,
            root: @root,
            definitions: @definitions,
            raw: @raw,
            resolver: ->(schema_ir, ref) { resolve_ref(schema_ir, ref) },
          )
        end

        private

        def build_definitions
          return {} unless @raw.is_a?(Hash)

          defs = stringify(@raw)["$defs"] || stringify(@raw)["definitions"]
          return {} unless defs.is_a?(Hash)

          defs.each_with_object({}) do |(name, schema), out|
            out[name.to_s] = build_node(
              schema, path: "/$defs/#{escape_segment(name)}",
                      pointer: "#/$defs/#{escape_segment(name)}"
            )
          end
        end

        def resolve_ref(schema_ir, ref)
          unless ref.start_with?("#")
            raise RemoteRefError, "remote schema reference refused: #{ref.inspect}"
          end
          return @ref_cache[ref] if @ref_cache.key?(ref)

          tokens = pointer_tokens(ref)
          if tokens.length == 2 &&
              %w[$defs definitions].include?(tokens[0])
            node = @definitions[tokens[1]]
            if node.nil?
              raise InvalidSchemaError,
                    "unresolved schema reference: #{ref.inspect}"
            end
            return @ref_cache[ref] = node
          end
          return @ref_cache[ref] = schema_ir.root if tokens.empty?

          if @building.include?(ref)
            return Node.new(kind: :ref, ref: ref, path: ref,
                            metadata: { cycle: true })
          end

          target = resolve_pointer(@raw, tokens)
          unless target == true || target == false || target.is_a?(Hash)
            raise InvalidSchemaError,
                  "unresolved schema reference: #{ref.inspect}"
          end

          @building << ref
          begin
            @ref_cache[ref] = build_node(
              target, path: pointer_path(tokens),
                      pointer: ref
            )
          ensure
            @building.pop
          end
        end

        def resolve_pointer(document, tokens)
          current = document
          tokens.each do |token|
            if current.is_a?(Hash)
              hash = stringify(current)
              return nil unless hash.key?(token)

              current = hash[token]
            elsif current.is_a?(Array) && token.match?(/\A\d+\z/)
              index = token.to_i
              return nil if index >= current.length

              current = current[index]
            else
              return nil
            end
          end
          current
        end

        def pointer_tokens(ref)
          pointer = ref.to_s.delete_prefix("#")
          pointer = pointer.delete_prefix("/")
          return [] if pointer.empty?

          pointer.split("/").map do |token|
            token.gsub("~1", "/").gsub("~0", "~")
          end
        end

        def pointer_path(tokens)
          "/#{tokens.map { |token| escape_segment(token) }.join('/')}"
        end

        def build_node(schema, path:, pointer:, cardinality: Cardinality.new)
          if [true, false].include?(schema)
            return Node.new(kind: schema ? :any : :never, path: path,
                            cardinality: cardinality)
          end

          unless schema.is_a?(Hash)
            raise InvalidSchemaError,
                  "schema at #{path.inspect} must be an object or boolean, " \
                  "got #{schema.class}"
          end

          hash = stringify(schema)
          if hash.key?("$dynamicRef")
            raise InvalidSchemaError,
                  "$dynamicRef is not supported (at #{path.inspect})"
          end

          ref = hash["$ref"]
          types = parse_types(hash["type"], path)
          kind = kind_for(types, hash, ref)
          format = hash["format"]
          facets = extract_facets(hash)
          datatype = datatype_for(kind, types, format, facets)
          required = Array(hash["required"]).map(&:to_s).freeze
          properties = build_properties(hash["properties"], path, pointer,
                                        required)
          pattern_properties = build_pattern_properties(
            hash["patternProperties"], path, pointer
          )
          metadata = build_metadata(hash, pointer)
          ordering = ordering_for(kind)
          identities = build_identities(hash, path)

          Node.new(
            kind: kind,
            name: nil,
            path: path,
            types: types,
            children: [],
            properties: properties,
            content_model: nil,
            cardinality: cardinality,
            nillable: nillable_schema?(types, hash),
            default: hash.key?("default") ? hash["default"] : UNDEFINED,
            fixed: if hash.key?("fixed")
                     hash["fixed"]
                   else
                     (hash.key?("x-fixed") ? hash["x-fixed"] : UNDEFINED)
                   end,
            enum: hash["enum"],
            const: hash.key?("const") ? hash["const"] : UNDEFINED,
            facets: facets,
            datatype: datatype,
            identities: identities,
            ordering: ordering,
            required: required,
            items: build_items(hash, path, pointer),
            prefix_items: build_prefix_items(hash, path, pointer),
            contains: build_optional_schema(hash["contains"],
                                            "#{path}/contains",
                                            "#{pointer}/contains"),
            additional_properties: build_boolean_or_schema(
              hash["additionalProperties"], "#{path}/additionalProperties",
              "#{pointer}/additionalProperties"
            ),
            unevaluated_properties: build_boolean_or_schema(
              hash["unevaluatedProperties"],
              "#{path}/unevaluatedProperties",
              "#{pointer}/unevaluatedProperties",
            ),
            pattern_properties: pattern_properties,
            property_names: build_optional_schema(
              hash["propertyNames"], "#{path}/propertyNames",
              "#{pointer}/propertyNames"
            ),
            ref: ref,
            any_of: build_schema_list(hash["anyOf"], "#{path}/anyOf",
                                      "#{pointer}/anyOf"),
            one_of: build_schema_list(hash["oneOf"], "#{path}/oneOf",
                                      "#{pointer}/oneOf"),
            all_of: build_schema_list(hash["allOf"], "#{path}/allOf",
                                      "#{pointer}/allOf"),
            not_schema: build_optional_schema(hash["not"], "#{path}/not",
                                              "#{pointer}/not"),
            metadata: metadata,
            dependent_required: hash["dependentRequired"] || {},
            dependent_schemas: build_property_map(
              hash["dependentSchemas"], "#{path}/dependentSchemas",
              "#{pointer}/dependentSchemas"
            ),
          )
        end

        def build_properties(raw, path, pointer, required = [])
          return {} unless raw.is_a?(Hash)

          raw.each_with_object({}) do |(name, schema), out|
            key = name.to_s
            cardinality = if required.include?(key)
                            Cardinality.new(min: 1, max: 1)
                          else
                            Cardinality.new
                          end
            out[key] = build_node(
              schema, path: "#{path}/properties/#{escape_segment(name)}",
                      pointer: "#{pointer}/properties/#{escape_segment(name)}",
                      cardinality: cardinality
            )
          end
        end
        alias build_property_map build_properties

        def build_pattern_properties(raw, path, pointer)
          return {} unless raw.is_a?(Hash)

          raw.each_with_object({}) do |(pattern, schema), out|
            out[pattern.to_s] = build_node(
              schema,
              path: "#{path}/patternProperties/#{escape_segment(pattern)}",
              pointer: "#{pointer}/patternProperties/#{escape_segment(pattern)}",
            )
          end
        end

        def build_items(hash, path, pointer)
          return nil if hash["items"].nil? || hash["items"].is_a?(Array)

          build_boolean_or_schema(hash["items"], "#{path}/items",
                                  "#{pointer}/items")
        end

        def build_prefix_items(hash, path, pointer)
          items = hash["prefixItems"] || hash["items"]
          return [] unless items.is_a?(Array)

          items.each_with_index.map do |schema, index|
            build_node(schema, path: "#{path}/prefixItems/#{index}",
                               pointer: "#{pointer}/prefixItems/#{index}")
          end
        end

        def build_optional_schema(schema, path, pointer)
          return nil if schema.nil?

          build_boolean_or_schema(schema, path, pointer)
        end

        def build_boolean_or_schema(value, path, pointer)
          return nil if value.nil?
          return Node.new(kind: :any, path: path) if value == true
          return Node.new(kind: :never, path: path) if value == false
          return build_node(value, path: path, pointer: pointer) if
            value.is_a?(Hash)

          raise InvalidSchemaError,
                "schema at #{pointer.inspect} must be an object or boolean"
        end

        def build_schema_list(list, path, pointer)
          return [] unless list.is_a?(Array)

          list.each_with_index.map do |schema, index|
            build_node(schema, path: "#{path}/#{index}",
                               pointer: "#{pointer}/#{index}")
          end
        end

        def parse_types(value, path)
          return [] if value.nil?

          list = value.is_a?(Array) ? value : [value]
          if list.empty?
            raise InvalidSchemaError, "empty type list at #{path.inspect}"
          end

          list.map do |entry|
            key = entry.to_s.downcase
            type = TYPE_ALIASES[key]
            unless type
              raise InvalidSchemaError,
                    "unsupported JSON Schema type #{entry.inspect} " \
                    "at #{path.inspect}"
            end
            type
          end.uniq.freeze
        end

        def kind_for(types, hash, ref)
          return :union if types.length > 1
          return types.first if types.length == 1
          return :ref if ref && no_constraints?(hash)

          :any
        end

        def no_constraints?(hash)
          (hash.keys - %w[$ref $schema $id $anchor $comment title description
                          examples deprecated readOnly writeOnly
                          x-key x-primary-key x-identity x-identities
                          x-key-name definitions $defs]).empty?
        end

        def nillable_schema?(types, hash)
          types.include?(:null) || hash["nullable"] == true
        end

        def ordering_for(kind)
          case kind
          when :array then :ordered
          when :object, :mapping, :table then :unordered
          end
        end

        def extract_facets(hash)
          FACET_KEYS.each_with_object({}) do |key, out|
            name = key.to_s
            next unless hash.key?(name)

            out[key] = hash[name]
          end.freeze
        end

        def build_metadata(hash, pointer)
          metadata = {}
          %w[$id $anchor $comment title description examples deprecated
             readOnly writeOnly format contentEncoding contentMediaType].each do |key|
            metadata[key.to_sym] = hash[key] if hash.key?(key)
          end
          metadata[:pointer] = pointer
          extras = hash.keys - KNOWN_KEYWORDS
          metadata[:extra] = extras.to_h { |key| [key.to_s, hash[key]] } if
            extras.any?
          metadata.freeze
        end

        def build_identities(hash, path)
          identities = []
          if hash["x-identities"].is_a?(Array)
            hash["x-identities"].each do |entry|
              next unless entry.is_a?(Hash)

              value = stringify(entry)
              identities << Identity.new(
                kind: value["kind"] || "key_hint",
                name: value["name"],
                fields: value["fields"] || value["field"],
                refer: value["refer"],
              )
            end
          end
          fields_from_hint(hash, path).each do |kind, name, fields|
            identities << Identity.new(kind: kind, name: name,
                                       fields: fields)
          end
          identities.freeze
        end

        def fields_from_hint(hash, path)
          result = []
          %w[x-key x-primary-key x-identity x-unique].each do |key|
            next unless hash.key?(key)

            value = hash[key]
            kind = key == "x-unique" ? :unique_hint : :key_hint
            property_name = path.split("/").last.to_s
              .gsub("~1", "/").gsub("~0", "~")
            fields = case value
                     when Hash
                       stringify(value)["fields"] || stringify(value)["field"]
                     when true
                       [property_name]
                     when Array, String
                       value
                     else
                       []
                     end
            name = hash["x-key-name"] ||
              (value.is_a?(Hash) && stringify(value)["name"]) ||
              (value == true ? property_name : "#{path}/#{key}")
            result << [kind, name.to_s, Array(fields).compact]
          end
          result
        end

        def datatype_for(kind, types, format, facets)
          if kind == :union || types.length > 1
            return Datatype.new(
              name: "union", value_space: ValueSpace.new(
                kind: :union,
                items: types.map { |type| value_space_for(type, nil) },
              ), facets: facets
            )
          end

          type = types.first || (kind == :string ? :string : nil)
          return nil unless type

          name, base, derived, space = datatype_descriptor(type, format)
          Datatype.new(name: name, base: base, derived_by: derived,
                       value_space: space, facets: facets)
        end

        def datatype_descriptor(type, format)
          case type
          when :string
            case format
            when "date-time"
              ["xs:dateTime", "xs:dateTime", :restriction,
               ValueSpace.new(kind: :date_time, timezone: :required)]
            when "date"
              ["xs:date", "xs:date", :restriction,
               ValueSpace.new(kind: :date, timezone: :prohibited)]
            when "time"
              ["xs:time", "xs:time", :restriction,
               ValueSpace.new(kind: :time, timezone: :required)]
            when "duration"
              ["xs:duration", "xs:duration", :restriction,
               ValueSpace.new(kind: :duration)]
            when "uri", "iri"
              ["xs:anyURI", "xs:anyURI", :restriction,
               ValueSpace.new(kind: :any_uri)]
            else
              ["xs:string", "xs:string", :restriction,
               ValueSpace.new(kind: :string)]
            end
          when :integer
            ["xs:integer", "xs:decimal", :restriction,
             ValueSpace.new(kind: :integer)]
          when :number
            ["xs:decimal", "xs:decimal", :restriction,
             ValueSpace.new(kind: :decimal)]
          when :boolean
            ["xs:boolean", "xs:boolean", :restriction,
             ValueSpace.new(kind: :boolean)]
          when :null
            ["null", nil, nil, ValueSpace.new(kind: :null)]
          when :array
            ["list", nil, :list, ValueSpace.new(kind: :list)]
          when :object
            ["map", nil, nil, ValueSpace.new(kind: :map)]
          else
            ["any", nil, nil, ValueSpace.new(kind: :any)]
          end
        end

        def value_space_for(type, format)
          datatype_descriptor(type, format).last
        end

        def stringify(hash)
          hash.each_with_object({}) do |(key, value), out|
            out[key.to_s] = value
          end
        end

        def escape_segment(value)
          value.to_s.gsub("~", "~0").gsub("/", "~1")
        end
      end
    end
  end
end
# rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
