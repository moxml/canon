# frozen_string_literal: true

# rubocop:disable Metrics/ParameterLists

# rubocop:disable Metrics/ParameterLists

module Canon
  module Schema
    # One node of the Schema IR: a JSON Schema 2020-12 node, an XML
    # element/attribute/text/namespace declaration, or a YAML/TOML/JSON
    # data-model node, preserving content models, cardinality,
    # nillable/default/fixed declarations, identity declarations,
    # datatypes/facets and value-space descriptors.
    class Node
      # @return [Symbol] node kind (:object, :array, :string, :element,
      #   :mapping, :table, :union, :any, :never, :ref, ...)
      attr_reader :kind
      # @return [String, nil] property/element/attribute name
      attr_reader :name
      # @return [String] schema path (JSON Pointer style)
      attr_reader :path
      # @return [Array<Symbol>] declared type set (JSON Schema)
      attr_reader :types
      # @return [Array<Node>] positional child nodes
      attr_reader :children
      # @return [Hash{String => Node}] named property/field nodes
      attr_reader :properties
      # @return [ContentModel, nil] content model (sequence/all/choice/wildcard)
      attr_reader :content_model
      # @return [Cardinality] occurrence cardinality
      attr_reader :cardinality
      # @return [Boolean] nillable declaration
      attr_reader :nillable
      # @return [Array, nil] enum values
      attr_reader :enum
      # @return [Hash] facets (minimum, maxLength, pattern, format, ...)
      attr_reader :facets
      # @return [Datatype, nil] declared datatype
      attr_reader :datatype
      # @return [ValueSpace, nil] value-space descriptor
      attr_reader :value_space
      # @return [Array<Identity>] identity/key declarations
      attr_reader :identities
      # @return [Symbol, nil] :ordered, :unordered or :any
      attr_reader :ordering
      # @return [Array<String>] required property names
      attr_reader :required
      # @return [Node, nil] items schema (JSON Schema arrays)
      attr_reader :items
      # @return [Array<Node>] prefixItems schemas
      attr_reader :prefix_items
      # @return [Node, nil] contains schema
      attr_reader :contains
      # @return [Node, nil] additionalProperties schema (:any/:never for
      #   boolean true/false)
      attr_reader :additional_properties
      # @return [Node, nil] unevaluatedProperties schema
      attr_reader :unevaluated_properties
      # @return [Hash{String => Node}] patternProperties schemas
      attr_reader :pattern_properties
      # @return [Node, nil] propertyNames schema
      attr_reader :property_names
      # @return [String, nil] local $ref pointer
      attr_reader :ref
      # @return [Array<Node>] anyOf alternatives
      attr_reader :any_of
      # @return [Array<Node>] oneOf alternatives
      attr_reader :one_of
      # @return [Array<Node>] allOf conjuncts
      attr_reader :all_of
      # @return [Node, nil] not schema
      attr_reader :not_schema
      # @return [Hash] annotations (title, description, $id, format, ...)
      attr_reader :metadata
      # @return [Hash] dependentRequired mapping
      attr_reader :dependent_required
      # @return [Hash{String => Node}] dependentSchemas mapping
      attr_reader :dependent_schemas

      def initialize(kind:, name: nil, path: "", types: [], children: [],
                     properties: {}, content_model: nil,
                     cardinality: Cardinality.new, nillable: false,
                     default: UNDEFINED, fixed: UNDEFINED, enum: nil,
                     const: UNDEFINED, facets: {}, datatype: nil,
                     value_space: nil, identities: [], ordering: nil,
                     required: [], items: nil, prefix_items: [],
                     contains: nil, additional_properties: nil,
                     unevaluated_properties: nil, pattern_properties: {},
                     property_names: nil, ref: nil, any_of: [], one_of: [],
                     all_of: [], not_schema: nil, metadata: {},
                     dependent_required: {}, dependent_schemas: {})
        @kind = normalize_kind(kind)
        @name = name&.to_s
        @path = path.to_s
        @types = normalize_types(types)
        @children = Array(children).freeze
        @properties = normalize_properties(properties)
        @content_model = validate_content_model(content_model)
        @cardinality = validate_cardinality(cardinality)
        @nillable = nillable ? true : false
        @default_value = default
        @fixed_value = fixed
        @enum = normalize_enum(enum)
        @const_value = const
        @facets = normalize_facets(facets)
        @datatype = validate_datatype(datatype)
        @value_space = value_space || @datatype&.value_space ||
          infer_value_space
        @identities = normalize_identities(identities)
        @ordering = normalize_ordering(ordering)
        @required = Array(required).map(&:to_s).freeze
        @items = validate_optional_node(items, "items")
        @prefix_items = Array(prefix_items).freeze
        @contains = validate_optional_node(contains, "contains")
        @additional_properties = validate_optional_node(
          additional_properties, "additional_properties"
        )
        @unevaluated_properties = validate_optional_node(
          unevaluated_properties, "unevaluated_properties"
        )
        @pattern_properties = normalize_properties(pattern_properties)
        @property_names = validate_optional_node(property_names,
                                                 "property_names")
        @ref = ref&.to_s
        @any_of = Array(any_of).freeze
        @one_of = Array(one_of).freeze
        @all_of = Array(all_of).freeze
        @not_schema = validate_optional_node(not_schema, "not_schema")
        @metadata = normalize_metadata(metadata)
        @dependent_required = normalize_dependent_required(dependent_required)
        @dependent_schemas = normalize_properties(dependent_schemas)
        freeze
      end

      # Rebuilds a Node from {#to_h}.
      def self.from_h(hash)
        value = symbolize_keys(hash)
        new(
          kind: value.fetch(:kind),
          name: value[:name],
          path: value[:path] || "",
          types: value[:types] || [],
          children: Array(value[:children]).map { |item| coerce_node(item) },
          properties: coerce_node_map(value[:properties]),
          content_model: if value[:content_model].is_a?(Hash)
                           ContentModel.from_h(value[:content_model])
                         else
                           value[:content_model]
                         end,
          cardinality: if value[:cardinality]
                         Cardinality.from_h(value[:cardinality])
                       else
                         Cardinality.new
                       end,
          nillable: value[:nillable] || false,
          default: value.key?(:default) ? value[:default] : UNDEFINED,
          fixed: value.key?(:fixed) ? value[:fixed] : UNDEFINED,
          enum: value[:enum],
          const: value.key?(:const) ? value[:const] : UNDEFINED,
          facets: value[:facets] || {},
          datatype: if value[:datatype].is_a?(Hash)
                      Datatype.from_h(value[:datatype])
                    else
                      value[:datatype]
                    end,
          value_space: if value[:value_space].is_a?(Hash)
                         ValueSpace.from_h(value[:value_space])
                       else
                         value[:value_space]
                       end,
          identities: Array(value[:identities]).map do |item|
            item.is_a?(Hash) ? Identity.from_h(item) : item
          end,
          ordering: value[:ordering],
          required: value[:required] || [],
          items: coerce_node(value[:items]),
          prefix_items: Array(value[:prefix_items]).map do |item|
            coerce_node(item)
          end,
          contains: coerce_node(value[:contains]),
          additional_properties: coerce_node(value[:additional_properties]),
          unevaluated_properties: coerce_node(
            value[:unevaluated_properties],
          ),
          pattern_properties: coerce_node_map(value[:pattern_properties]),
          property_names: coerce_node(value[:property_names]),
          ref: value[:ref],
          any_of: Array(value[:any_of]).map { |item| coerce_node(item) },
          one_of: Array(value[:one_of]).map { |item| coerce_node(item) },
          all_of: Array(value[:all_of]).map { |item| coerce_node(item) },
          not_schema: coerce_node(value[:not_schema]),
          metadata: value[:metadata] || {},
          dependent_required: value[:dependent_required] || {},
          dependent_schemas: coerce_node_map(value[:dependent_schemas]),
        )
      end

      # @return [Boolean] explicit default declaration present (even nil)
      def default?
        !@default_value.equal?(UNDEFINED)
      end

      # @return [Object, nil] declared default value (nil when absent or
      #   when the declared default is explicitly nil)
      def default_value
        default? ? @default_value : nil
      end

      # @return [Boolean] fixed value declaration present
      def fixed?
        !@fixed_value.equal?(UNDEFINED)
      end

      # @return [Object, nil] declared fixed value
      def fixed_value
        fixed? ? @fixed_value : nil
      end

      # @return [Boolean] const declaration present
      def const?
        !@const_value.equal?(UNDEFINED)
      end

      # @return [Object, nil] declared const value
      def const_value
        const? ? @const_value : nil
      end

      # @return [Boolean] node kind is :any
      def any?
        @kind == :any
      end

      # @return [Boolean] node kind is :never
      def never?
        @kind == :never
      end

      # @return [Boolean] nillable declaration
      def nillable?
        @nillable
      end

      # @return [Boolean] node is a $ref placeholder
      def reference?
        @kind == :ref || !@ref.nil?
      end

      # @return [Boolean] content model or ordering is ordered
      def ordered?
        return @content_model.ordered? if @content_model

        @ordering == :ordered
      end

      # @return [Boolean] content model or ordering is unordered
      def unordered?
        return @content_model.unordered? if @content_model

        @ordering == :unordered
      end

      # Resolves a $ref node to its target through +ir+; non-ref nodes
      # return self.
      def resolved(schema_ir)
        return self unless @kind == :ref && @ref && schema_ir

        schema_ir.resolve_ref(@ref)
      end

      # @return [Hash] JSON-ready lossless declaration representation
      def to_h
        hash = {
          kind: @kind,
          name: @name,
          path: @path,
          types: @types,
          children: @children.map(&:to_h),
          properties: map_to_h(@properties),
          content_model: @content_model&.to_h,
          cardinality: @cardinality.to_h,
          nillable: @nillable,
          enum: @enum,
          facets: @facets.dup,
          datatype: @datatype&.to_h,
          value_space: @value_space&.to_h,
          identities: @identities.map(&:to_h),
          ordering: @ordering,
          required: @required,
          items: @items&.to_h,
          prefix_items: @prefix_items.map(&:to_h),
          contains: @contains&.to_h,
          additional_properties: @additional_properties&.to_h,
          unevaluated_properties: @unevaluated_properties&.to_h,
          pattern_properties: map_to_h(@pattern_properties),
          property_names: @property_names&.to_h,
          ref: @ref,
          any_of: @any_of.map(&:to_h),
          one_of: @one_of.map(&:to_h),
          all_of: @all_of.map(&:to_h),
          not_schema: @not_schema&.to_h,
          metadata: @metadata.dup,
          dependent_required: @dependent_required.dup,
          dependent_schemas: map_to_h(@dependent_schemas),
        }
        hash[:default] = @default_value if default?
        hash[:fixed] = @fixed_value if fixed?
        hash[:const] = @const_value if const?
        hash
      end

      def ==(other)
        other.is_a?(Node) && other.to_h == to_h
      end
      alias eql? ==

      def hash
        [self.class, to_h].hash
      end

      class << self
        private

        def symbolize_keys(hash)
          hash.each_with_object({}) do |(key, value), out|
            out[key.to_sym] = value
          end
        end

        def coerce_node(value)
          return nil if value.nil?
          return value if value.is_a?(Node)
          return from_h(value) if value.is_a?(Hash)

          raise InvalidSchemaError,
                "expected a schema Node or Hash, got #{value.class}"
        end

        def coerce_node_map(map)
          return {} if map.nil?

          map.each_with_object({}) do |(key, value), out|
            out[key.to_s] = coerce_node(value)
          end
        end
      end

      private

      def normalize_kind(kind)
        key = kind.to_s.tr("-", "_").downcase.to_sym
        raise InvalidSchemaError, "node kind must not be empty" if key.empty?

        key
      end

      def normalize_types(types)
        Array(types).flat_map do |type|
          type.to_s.tr("-", "_").downcase.to_sym
        end.uniq.freeze
      end

      def normalize_properties(properties)
        unless properties.nil? || properties.is_a?(Hash)
          raise InvalidSchemaError,
                "properties must be a Hash, got #{properties.class}"
        end

        (properties || {}).each_with_object({}) do |(key, value), out|
          out[key.to_s] = value
        end.freeze
      end

      def validate_content_model(value)
        return nil if value.nil?
        return value if value.is_a?(ContentModel)

        raise InvalidSchemaError,
              "content_model must be a ContentModel, got #{value.class}"
      end

      def validate_cardinality(value)
        return Cardinality.new if value.nil?
        return value if value.is_a?(Cardinality)

        raise InvalidSchemaError,
              "cardinality must be a Cardinality, got #{value.class}"
      end

      def normalize_enum(enum)
        return nil if enum.nil?
        unless enum.is_a?(Array)
          raise InvalidSchemaError, "enum must be an Array"
        end

        enum.dup.freeze
      end

      def normalize_facets(facets)
        unless facets.is_a?(Hash)
          raise InvalidSchemaError,
                "facets must be a Hash, got #{facets.class}"
        end

        facets.each_with_object({}) do |(key, value), out|
          out[key.to_sym] = value
        end.freeze
      end

      def validate_datatype(datatype)
        return nil if datatype.nil?
        return datatype if datatype.is_a?(Datatype)

        raise InvalidSchemaError,
              "datatype must be a Datatype, got #{datatype.class}"
      end

      def infer_value_space
        case @kind
        when :string then ValueSpace.new(kind: :string)
        when :integer then ValueSpace.new(kind: :integer)
        when :number then ValueSpace.new(kind: :decimal)
        when :boolean then ValueSpace.new(kind: :boolean)
        when :null then ValueSpace.new(kind: :null)
        when :array, :sequence then ValueSpace.new(kind: :list)
        when :object, :mapping, :table then ValueSpace.new(kind: :map)
        when :union
          ValueSpace.new(
            kind: :union,
            items: @types.map { |type| ValueSpace.new(kind: value_space_kind(type)) },
          )
        when :any, :ref, :never then ValueSpace.new(kind: :any)
        else ValueSpace.new(kind: :any)
        end
      end

      def value_space_kind(type)
        case type
        when :integer then :integer
        when :number then :decimal
        when :boolean then :boolean
        when :null then :null
        when :array then :list
        when :object then :map
        else :string
        end
      end

      def normalize_identities(identities)
        Array(identities).map do |item|
          case item
          when Identity then item
          when Hash then Identity.from_h(item)
          else
            raise InvalidSchemaError,
                  "identity must be an Identity or Hash, got #{item.class}"
          end
        end.freeze
      end

      def normalize_ordering(ordering)
        return nil if ordering.nil?

        key = ordering.to_s.downcase.to_sym
        return key if %i[ordered unordered any].include?(key)

        raise InvalidSchemaError,
              "unsupported ordering: #{ordering.inspect}"
      end

      def validate_optional_node(value, label)
        return nil if value.nil?
        return value if value.is_a?(Node)

        raise InvalidSchemaError,
              "#{label} must be a schema Node, got #{value.class}"
      end

      def normalize_metadata(metadata)
        unless metadata.is_a?(Hash)
          raise InvalidSchemaError,
                "metadata must be a Hash, got #{metadata.class}"
        end

        metadata.dup.freeze
      end

      def normalize_dependent_required(value)
        return {}.freeze if value.nil?
        unless value.is_a?(Hash)
          raise InvalidSchemaError,
                "dependent_required must be a Hash"
        end

        value.each_with_object({}) do |(key, list), out|
          out[key.to_s] = Array(list).map(&:to_s).freeze
        end.freeze
      end

      def map_to_h(map)
        map.each_with_object({}) do |(key, value), out|
          out[key] = value.is_a?(Node) ? value.to_h : value
        end
      end
    end
  end
end
# rubocop:enable Metrics/ParameterLists
