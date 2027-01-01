# frozen_string_literal: true

module Canon
  module Schema
    # Occurrence cardinality (min/max; max nil means unbounded).
    class Cardinality
      # @return [Integer] minimum occurrences
      attr_reader :min
      # @return [Integer, nil] maximum occurrences (nil = unbounded)
      attr_reader :max

      def initialize(min: 0, max: nil)
        @min = validate_bound(min, "min")
        @max = validate_max(max, @min)
        freeze
      end

      def self.from_h(hash)
        new(min: hash[:min] || hash["min"] || 0,
            max: hash.key?(:max) ? hash[:max] : hash["max"])
      end

      def required?
        @min.positive?
      end

      def optional?
        @min.zero?
      end

      def unbounded?
        @max.nil?
      end

      def allows?(count)
        return false unless count.is_a?(Integer) && count >= @min

        @max.nil? || count <= @max
      end
      alias exact? allows?

      def to_h
        { min: @min, max: @max }
      end

      def to_s
        @max.nil? ? "#{@min}..*" : "#{@min}..#{@max}"
      end

      def ==(other)
        other.is_a?(Cardinality) && other.min == @min && other.max == @max
      end
      alias eql? ==

      def hash
        [self.class, @min, @max].hash
      end

      private

      def validate_bound(value, label)
        unless value.is_a?(Integer) && value >= 0
          raise InvalidSchemaError,
                "cardinality #{label} must be a non-negative Integer, " \
                "got #{value.inspect}"
        end
        value
      end

      def validate_max(value, min)
        return nil if value.nil?

        unless value.is_a?(Integer) && value >= 0
          raise InvalidSchemaError,
                "cardinality max must be a non-negative Integer or nil, " \
                "got #{value.inspect}"
        end
        if value < min
          raise InvalidSchemaError,
                "cardinality max (#{value}) must be >= min (#{min})"
        end
        value
      end
    end

    # Content model for XML/structured schemas: ordered sequence, all
    # (unordered), choice or wildcard.
    class ContentModel
      KINDS = %i[sequence all choice wildcard].freeze

      # @return [Symbol] :sequence, :all, :choice or :wildcard
      attr_reader :kind
      # @return [Array<ContentModel, Node, Object>] particle children
      attr_reader :children
      # @return [Cardinality] occurrence cardinality of the particle
      attr_reader :cardinality
      # @return [String, nil] wildcard namespace constraint
      attr_reader :namespace
      # @return [Symbol, nil] wildcard processContents (:strict/:lax/:skip)
      attr_reader :process_contents

      def initialize(kind:, children: [], cardinality: Cardinality.new,
                     namespace: nil, process_contents: nil)
        @kind = self.class.normalize_kind(kind)
        unless children.is_a?(Array)
          raise InvalidSchemaError, "content model children must be an Array"
        end

        @children = children.dup.freeze
        @cardinality = cardinality.is_a?(Cardinality) ? cardinality : Cardinality.new
        @namespace = namespace
        @process_contents = validate_process_contents(process_contents)
        freeze
      end

      def self.normalize_kind(kind)
        key = kind.to_s.tr("-", "_").downcase.to_sym
        key = :all if key == :unordered
        key = :sequence if key == :ordered
        return key if KINDS.include?(key)

        raise InvalidSchemaError,
              "unsupported content model kind: #{kind.inspect} " \
              "(expected sequence, all/unordered, choice or wildcard)"
      end

      def self.from_h(hash)
        value = symbolize(hash)
        children = Array(value[:children]).map do |child|
          child.is_a?(Hash) ? Node.from_h(child) : child
        end
        new(
          kind: value.fetch(:kind),
          children: children,
          cardinality: if value[:cardinality]
                         Cardinality.from_h(value[:cardinality])
                       else
                         Cardinality.new
                       end,
          namespace: value[:namespace],
          process_contents: value[:process_contents],
        )
      end

      def self.symbolize(hash)
        hash.each_with_object({}) do |(key, value), out|
          out[key.to_sym] = value
        end
      end
      private_class_method :symbolize

      def ordered?
        @kind == :sequence
      end

      def unordered?
        @kind == :all
      end

      def choice?
        @kind == :choice
      end

      def wildcard?
        @kind == :wildcard
      end

      def to_h
        {
          kind: @kind,
          children: @children.map do |child|
            child.is_a?(Node) ? child.to_h : child
          end,
          cardinality: @cardinality.to_h,
          namespace: @namespace,
          process_contents: @process_contents,
        }
      end

      def ==(other)
        other.is_a?(ContentModel) && other.kind == @kind &&
          other.children == @children &&
          other.cardinality == @cardinality &&
          other.namespace == @namespace &&
          other.process_contents == @process_contents
      end
      alias eql? ==

      def hash
        [self.class, @kind, @children, @cardinality, @namespace,
         @process_contents].hash
      end

      private

      def validate_process_contents(value)
        return nil if value.nil?

        key = value.to_s.downcase.to_sym
        return key if %i[strict lax skip].include?(key)

        raise InvalidSchemaError,
              "unsupported processContents: #{value.inspect}"
      end
    end

    # Identity/key declaration (xs:key, xs:unique, xs:ID, xml:id, or a
    # JSON Schema/TOML profile key hint).
    class Identity
      KINDS = %i[key unique keyref id idref xml_id key_hint
                 unique_hint].freeze

      # @return [Symbol] declaration kind
      attr_reader :kind
      # @return [String, nil] identity name
      attr_reader :name
      # @return [Array<String>] identity field paths
      attr_reader :fields
      # @return [String, nil] keyref target name
      attr_reader :refer
      # @return [String, nil] selector XPath (XSD key/unique/keyref)
      attr_reader :selector

      def initialize(kind:, name: nil, fields: [], refer: nil,
                     selector: nil)
        @kind = self.class.normalize_kind(kind)
        @name = name&.to_s
        @fields = normalize_fields(fields)
        @refer = refer&.to_s
        @selector = selector&.to_s
        freeze
      end

      def self.normalize_kind(kind)
        key = kind.to_s.tr("-", "_").downcase.to_sym
        return key if KINDS.include?(key)

        raise InvalidSchemaError,
              "unsupported identity kind: #{kind.inspect}"
      end

      def self.from_h(hash)
        value = hash.each_with_object({}) { |(k, v), out| out[k.to_sym] = v }
        new(kind: value.fetch(:kind), name: value[:name],
            fields: value[:fields] || [], refer: value[:refer],
            selector: value[:selector])
      end

      def to_h
        hash = { kind: @kind, name: @name, fields: @fields, refer: @refer }
        hash[:selector] = @selector if @selector
        hash
      end

      def ==(other)
        other.is_a?(Identity) && other.kind == @kind &&
          other.name == @name && other.fields == @fields &&
          other.refer == @refer && other.selector == @selector
      end
      alias eql? ==

      def hash
        [self.class, @kind, @name, @fields, @refer, @selector].hash
      end

      private

      def normalize_fields(fields)
        list = Array(fields).compact.map(&:to_s)
        if list.empty? && @kind == :xml_id
          list = ["@xml:id"]
        end
        list.freeze
      end
    end

    # Descriptor of a datatype's value space and typed-comparison rules.
    class ValueSpace
      KINDS = %i[
        any string integer decimal float double boolean null date_time date
        time duration day_time month_day year_month year_month_day
        any_uri qname base64_binary hex_binary token normalized_string
        list union map
      ].freeze
      TIMEZONES = %i[required optional prohibited].freeze

      # @return [Symbol] value-space kind
      attr_reader :kind
      # @return [Symbol, nil] timezone requirement
      attr_reader :timezone
      # @return [Boolean] lexical comparison fallback enabled
      attr_reader :lexical
      # @return [Array<ValueSpace>] member spaces for list/union
      attr_reader :items

      def initialize(kind:, timezone: nil, lexical: true, items: [])
        @kind = self.class.normalize_kind(kind)
        @timezone = validate_timezone(timezone)
        @lexical = lexical ? true : false
        @items = Array(items).map do |item|
          item.is_a?(ValueSpace) ? item : ValueSpace.new(kind: item)
        end.freeze
        freeze
      end

      def self.normalize_kind(kind)
        key = kind.to_s.tr("-", "_").downcase.to_sym
        return key if KINDS.include?(key)

        raise InvalidSchemaError,
              "unsupported value-space kind: #{kind.inspect}"
      end

      def self.from_h(hash)
        value = hash.each_with_object({}) { |(k, v), out| out[k.to_sym] = v }
        new(
          kind: value.fetch(:kind),
          timezone: value[:timezone],
          lexical: value.key?(:lexical) ? value[:lexical] : true,
          items: Array(value[:items]).map do |item|
            item.is_a?(Hash) ? from_h(item) : item
          end,
        )
      end

      def numeric?
        %i[integer decimal float double].include?(@kind)
      end

      def temporal?
        %i[date_time date time duration day_time month_day year_month
           year_month_day].include?(@kind)
      end

      def lexical_fallback?
        @lexical
      end

      def to_h
        {
          kind: @kind,
          timezone: @timezone,
          lexical: @lexical,
          items: @items.map(&:to_h),
        }
      end

      def ==(other)
        other.is_a?(ValueSpace) && other.kind == @kind &&
          other.timezone == @timezone && other.lexical == @lexical &&
          other.items == @items
      end
      alias eql? ==

      def hash
        [self.class, @kind, @timezone, @lexical, @items].hash
      end

      private

      def validate_timezone(value)
        return nil if value.nil?

        key = value.to_s.downcase.to_sym
        return key if TIMEZONES.include?(key)

        raise InvalidSchemaError,
              "unsupported timezone requirement: #{value.inspect} " \
              "(expected required, optional or prohibited)"
      end
    end

    # Datatype declaration with base type, derivation method, value
    # space and facets.
    class Datatype
      DERIVATIONS = %i[restriction extension list union].freeze

      # @return [String] datatype name (e.g. "xs:string", "string")
      attr_reader :name
      # @return [String, nil] base datatype name
      attr_reader :base
      # @return [Symbol, nil] :restriction, :extension, :list or :union
      attr_reader :derived_by
      # @return [ValueSpace, nil] value-space descriptor
      attr_reader :value_space
      # @return [Hash] facets (e.g. minimum, maxLength, pattern)
      attr_reader :facets

      def initialize(name:, base: nil, derived_by: nil, value_space: nil,
                     facets: {})
        @name = validate_name(name)
        @base = base&.to_s
        @derived_by = validate_derivation(derived_by)
        @value_space = validate_value_space(value_space)
        @facets = normalize_facets(facets)
        freeze
      end

      def self.from_h(hash)
        value = hash.each_with_object({}) { |(k, v), out| out[k.to_sym] = v }
        facets = value[:facets].is_a?(Hash) ? value[:facets] : {}
        new(
          name: value.fetch(:name),
          base: value[:base],
          derived_by: value[:derived_by],
          value_space: if value[:value_space].is_a?(Hash)
                         ValueSpace.from_h(value[:value_space])
                       else
                         value[:value_space]
                       end,
          facets: facets,
        )
      end

      def facet(name)
        @facets[name.to_sym]
      end

      def to_h
        {
          name: @name,
          base: @base,
          derived_by: @derived_by,
          value_space: @value_space&.to_h,
          facets: @facets.dup,
        }
      end

      def ==(other)
        other.is_a?(Datatype) && other.name == @name &&
          other.base == @base && other.derived_by == @derived_by &&
          other.value_space == @value_space && other.facets == @facets
      end
      alias eql? ==

      def hash
        [self.class, @name, @base, @derived_by, @value_space, @facets].hash
      end

      private

      def validate_name(name)
        text = name.to_s
        raise InvalidSchemaError, "datatype name must not be empty" if text.empty?

        text
      end

      def validate_derivation(value)
        return nil if value.nil?

        key = value.to_s.downcase.to_sym
        return key if DERIVATIONS.include?(key)

        raise InvalidSchemaError,
              "unsupported datatype derivation: #{value.inspect}"
      end

      def validate_value_space(value)
        return nil if value.nil?
        return value if value.is_a?(ValueSpace)

        raise InvalidSchemaError,
              "datatype value_space must be a ValueSpace, got #{value.class}"
      end

      def normalize_facets(facets)
        unless facets.is_a?(Hash)
          raise InvalidSchemaError,
                "datatype facets must be a Hash, got #{facets.class}"
        end

        facets.each_with_object({}) do |(key, value), out|
          out[key.to_sym] = value
        end.freeze
      end
    end
  end
end
