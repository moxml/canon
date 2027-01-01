# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/ParameterLists, Metrics/PerceivedComplexity

require "date"

module Canon
  module Schema
    # One validity annotation produced while building a typed instance.
    class TypedViolation
      # @return [String] instance path (JSON Pointer style)
      attr_reader :path
      # @return [String] schema path
      attr_reader :schema_path
      # @return [Symbol] violated keyword (:type, :required, :enum, ...)
      attr_reader :keyword
      # @return [String] human-readable message
      attr_reader :message

      def initialize(path:, schema_path:, keyword:, message:)
        @path = path.to_s
        @schema_path = schema_path.to_s
        @keyword = keyword.to_sym
        @message = message.to_s
        freeze
      end

      def to_h
        {
          path: @path,
          schema_path: @schema_path,
          keyword: @keyword,
          message: @message,
        }
      end

      def ==(other)
        other.is_a?(TypedViolation) && other.to_h == to_h
      end
      alias eql? ==

      def hash
        [self.class, to_h].hash
      end
    end

    # A node of the typed instance graph: its schema declaration, typed
    # value (defaults resolved), format-native tag, ordering, children
    # and local validity annotations.
    class TypedNode
      # @return [String] instance path (JSON Pointer style; root "")
      attr_reader :path
      # @return [Node] schema node governing this instance node
      attr_reader :schema_node
      # @return [Object] typed value (defaulted nodes hold the default)
      attr_reader :value
      # @return [Object] original parsed value before default materialization
      attr_reader :raw_value
      # @return [Boolean] key/index was explicitly present in the input
      attr_reader :present
      # @return [Boolean] value materialized from a schema default
      attr_reader :defaulted
      # @return [Symbol] format-native tag (:mapping, :sequence, :table,
      #   :datetime, :date, :time, :integer, :float, :string, ...)
      attr_reader :tag
      # @return [Datatype, nil] governing datatype
      attr_reader :datatype
      # @return [ValueSpace, nil] governing value-space descriptor
      attr_reader :value_space
      # @return [Symbol, nil] :ordered, :unordered or nil
      attr_reader :ordering
      # @return [Array<TypedNode>] positional children (arrays/sequences)
      attr_reader :children
      # @return [Hash{String => TypedNode}] named children (objects/tables)
      attr_reader :properties
      # @return [Array<TypedViolation>] local validity annotations
      attr_reader :violations
      # @return [String, nil] native YAML resolved tag (e.g. "!!int")
      attr_reader :yaml_tag
      # @return [String, nil] YAML anchor name (presentation metadata)
      attr_reader :yaml_anchor

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(path:, schema_node:, value:, present: true,
                     defaulted: false, tag: nil, datatype: nil,
                     value_space: nil, ordering: nil, children: [],
                     properties: {}, violations: [], raw_value: UNDEFINED,
                     yaml_tag: nil, yaml_anchor: nil)
        @path = path.to_s
        @schema_node = schema_node
        @value = value
        @raw_value = raw_value
        @present = present ? true : false
        @defaulted = defaulted ? true : false
        @tag = tag
        @datatype = datatype
        @value_space = value_space
        @ordering = ordering
        @children = children.dup.freeze
        @properties = properties.dup.freeze
        @violations = violations.dup.freeze
        @yaml_tag = yaml_tag
        @yaml_anchor = yaml_anchor
        freeze
      end

      def self.from_h(hash)
        value = hash.each_with_object({}) { |(k, v), out| out[k.to_sym] = v }
        new(
          path: value.fetch(:path),
          schema_node: Node.from_h(value.fetch(:schema_node)),
          value: value[:value],
          present: value.fetch(:present),
          defaulted: value.fetch(:defaulted),
          tag: value[:tag]&.to_sym,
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
          ordering: value[:ordering]&.to_sym,
          children: Array(value[:children]).map { |item| from_h(item) },
          properties: (value[:properties] || {}).each_with_object({}) do |(k, v), out|
            out[k] = from_h(v)
          end,
          violations: Array(value[:violations]).map do |item|
            violation_from_h(item)
          end,
          yaml_tag: value[:yaml_tag],
          yaml_anchor: value[:yaml_anchor],
        )
      end

      def self.violation_from_h(item)
        value = item.each_with_object({}) do |(k, v), out|
          out[k.to_sym] = v
        end
        TypedViolation.new(path: value.fetch(:path),
                           schema_path: value.fetch(:schema_path),
                           keyword: value.fetch(:keyword),
                           message: value.fetch(:message))
      end
      private_class_method :violation_from_h

      def explicit?
        @present
      end

      def defaulted?
        @defaulted
      end

      def absent?
        !@present && !@defaulted
      end

      def resolved?
        @present || @defaulted
      end

      def nil?
        @value.nil?
      end

      # @return [Object] value with schema defaults materialized recursively
      def resolved_value
        if @value.is_a?(Hash)
          @properties.each_with_object({}) do |(key, node), out|
            out[key] = node.resolved_value
          end
        elsif @value.is_a?(Array)
          @children.map(&:resolved_value)
        else
          @value
        end
      end

      def valid?
        @violations.empty?
      end

      def property(name)
        @properties[name.to_s]
      end

      def child(index)
        @children[index]
      end

      # Looks up a descendant by JSON-Pointer-style instance path.
      def node_at(pointer)
        tokens = pointer.to_s.split("/").reject(&:empty?)
        return self if tokens.empty?

        current = self
        tokens.each do |token|
          token = token.gsub("~1", "/").gsub("~0", "~")
          if current.properties.key?(token)
            current = current.properties[token]
          elsif token.match?(/\A\d+\z/) && current.children[token.to_i]
            current = current.children[token.to_i]
          else
            return nil
          end
        end
        current
      end

      # @return [Hash] JSON-ready typed node with schema declarations
      def to_h
        hash = {
          path: @path,
          schema_node: @schema_node.to_h,
          value: @value,
          present: @present,
          defaulted: @defaulted,
          tag: @tag,
          datatype: @datatype&.to_h,
          value_space: @value_space&.to_h,
          ordering: @ordering,
          valid: valid?,
          violations: @violations.map(&:to_h),
          children: @children.map(&:to_h),
          properties: @properties.each_with_object({}) do |(key, node), out|
            out[key] = node.to_h
          end,
        }
        hash[:yaml_tag] = @yaml_tag unless @yaml_tag.nil?
        hash[:yaml_anchor] = @yaml_anchor unless @yaml_anchor.nil?
        hash
      end

      def ==(other)
        other.is_a?(TypedNode) && other.to_h == to_h
      end
      alias eql? ==

      def hash
        [self.class, to_h].hash
      end
    end

    # A schema-typed instance document: the parsed value tree together
    # with the governing Schema IR, typed nodes, resolved defaults, tags,
    # TOML/YAML temporal values and validity annotations. Wire canonical
    # bytes and digests are never modified by this model.
    class TypedDocument
      # @return [Canon::Schema::IR] governing schema IR
      attr_reader :schema
      # @return [Symbol] :json, :yaml or :toml
      attr_reader :format
      # @return [TypedNode] typed root node
      attr_reader :root
      # @return [Array<TypedViolation>] all validity annotations
      attr_reader :violations

      def initialize(schema:, format:, root:, violations: nil)
        @schema = schema
        @format = format.to_sym
        @root = root
        @violations = (violations || collect_violations(root)).freeze
        freeze
      end

      def self.from_h(hash)
        value = hash.each_with_object({}) { |(k, v), out| out[k.to_sym] = v }
        schema = value.fetch(:schema)
        ir = schema.is_a?(IR) ? schema : IR.from_h(schema)
        new(
          schema: ir,
          format: value.fetch(:format),
          root: TypedNode.from_h(value.fetch(:root)),
        )
      end

      # Builds a typed document from text or a parsed Ruby value tree.
      #
      # @param document [String, Object] JSON/YAML/TOML text or value tree
      # @param schema [IR, Node, Hash, String] schema IR/node/document
      # @param format [Symbol] :json, :yaml or :toml
      # @return [TypedDocument]
      def self.build(document, schema, format: :json, yaml_meta: nil)
        format = format.to_s.downcase.to_sym
        unless %i[json yaml toml].include?(format)
          raise InvalidSchemaError,
                "unsupported typed-instance format: #{format.inspect}"
        end

        ir = coerce_schema(schema)
        if format == :yaml && document.is_a?(String) && yaml_meta.nil?
          return YAMLNative.typed_document(document, ir)
        end

        data = parse_document(document, format)
        root = Builder.new(ir, format, yaml_meta: yaml_meta).build(
          data, ir.root, path: "", present: true, defaulted: false
        )
        new(schema: ir, format: format, root: root)
      end

      def valid?
        @violations.empty?
      end

      def node_at(pointer)
        @root.node_at(pointer)
      end

      # @return [Hash] JSON-ready representation preserving schema
      #   declarations
      def to_h
        {
          format: @format,
          schema: @schema.to_h,
          root: @root.to_h,
          valid: valid?,
          violations: @violations.map(&:to_h),
        }
      end

      def ==(other)
        other.is_a?(TypedDocument) && other.to_h == to_h
      end
      alias eql? ==

      def hash
        [self.class, to_h].hash
      end

      class << self
        private

        def coerce_schema(schema)
          case schema
          when IR then schema
          when Node then IR.new(dialect: "inline", root: schema)
          when Hash, String then JSONSchema.load(schema)
          else
            raise InvalidSchemaError,
                  "schema must be an IR, Node, Hash or JSON String, " \
                  "got #{schema.class}"
          end
        end

        def parse_document(document, format)
          return document unless document.is_a?(String)

          case format
          when :json then Canon::JsonParsing.parse(document)
          when :yaml then Canon::YamlParsing.safe_load(document)
          when :toml then Canon::Toml.parse(document)
          end
        end
      end

      private

      def collect_violations(node)
        list = node.violations.dup
        node.children.each { |child| list.concat(collect_violations(child)) }
        node.properties.each_value do |child|
          list.concat(collect_violations(child))
        end
        list
      end

      # Builds a TypedNode tree from a Ruby value and a Schema IR node.
      class Builder
        def initialize(schema_ir, format, yaml_meta: nil)
          @ir = schema_ir
          @format = format
          @yaml_meta = yaml_meta || {}
        end

        def build(value, schema_node, path:, present:, defaulted:,
                  raw_value: value)
          node = effective_schema(schema_node)
          violations = []
          tag = tag_for(value)
          datatype = node.datatype || inferred_datatype(value, tag)
          value_space = if node.datatype
                          node.value_space || node.datatype.value_space
                        elsif datatype
                          datatype.value_space
                        else
                          node.value_space
                        end
          validate_node(value, node, path, violations)
          build_children(value, node, path, violations)
          meta = defaulted ? nil : @yaml_meta[path]
          node_result = TypedNode.new(
            path: path,
            schema_node: node,
            value: value,
            raw_value: raw_value,
            present: present,
            defaulted: defaulted,
            tag: tag,
            datatype: datatype,
            value_space: value_space,
            ordering: node.ordering || inferred_ordering(tag),
            children: @children || [],
            properties: @properties || {},
            violations: violations,
            yaml_tag: meta&.fetch(:tag, nil),
            yaml_anchor: meta&.fetch(:anchor, nil),
          )
          @children = nil
          @properties = nil
          node_result
        end

        private

        def effective_schema(node)
          return Node.new(kind: :any, path: "") unless node
          return @ir.resolve_ref(node.ref) || node if
            node.kind == :ref && node.ref

          node
        end

        def build_children(value, node, path, violations)
          if value.is_a?(Hash)
            build_object_children(value, node, path, violations)
          elsif value.is_a?(Array)
            build_array_children(value, node, path, violations)
          else
            @children = []
            @properties = {}
          end
        end

        def build_object_children(value, node, path, violations)
          properties = {}
          schema = effective_schema(node)
          schema_properties = schema.properties
          required = schema.required
          required.each do |name|
            next if value.key?(name) || value.key?(name.to_sym)
            next if schema_properties[name]&.default?

            violations << violation(path, schema.path, :required,
                                    "required property '#{name}' is missing")
          end
          value.each do |key, item|
            name = key.to_s
            child_schema = property_schema_for(schema, name, path, violations)
            child_path = join_path(path, name)
            properties[name] = build(
              item, child_schema || Node.new(kind: :any, path: schema.path),
              path: child_path, present: true, defaulted: false
            )
          end
          schema_properties.each do |name, child_schema|
            next if value.key?(name) || value.key?(name.to_sym)
            next unless child_schema.default?

            child_path = join_path(path, name)
            properties[name] = build(
              child_schema.default_value, child_schema,
              path: child_path, present: false, defaulted: true,
              raw_value: Canon::Schema::UNDEFINED
            )
            if required.include?(name)
              # required refers to explicit presence; keep a violation even
              # when a default is materialized.
              violations << violation(
                path, schema.path, :required,
                "required property '#{name}' is missing"
              )
            end
          end
          check_object_facets(value, schema, path, violations)
          @properties = properties
          @children = []
        end

        def property_schema_for(schema, name, path, violations)
          return schema.properties[name] if schema.properties.key?(name)

          schema.pattern_properties.each do |pattern, child|
            next unless pattern_matches?(pattern, name)

            return child
          end
          if schema.additional_properties
            if schema.additional_properties.never?
              violations << violation(path, schema.path, :additionalProperties,
                                      "unexpected property '#{name}'")
              return Node.new(kind: :any,
                              path: "#{schema.path}/additionalProperties")
            end
            return schema.additional_properties
          end
          if schema.unevaluated_properties
            if schema.unevaluated_properties.never?
              violations << violation(path, schema.path, :unevaluatedProperties,
                                      "unevaluated property '#{name}'")
              return Node.new(kind: :any,
                              path: "#{schema.path}/unevaluatedProperties")
            end
            return schema.unevaluated_properties
          end

          Node.new(kind: :any, path: "#{schema.path}/additionalProperties")
        end

        def pattern_matches?(pattern, name)
          Regexp.new(pattern).match?(name)
        rescue RegexpError
          false
        end

        def build_array_children(value, node, path, violations)
          schema = effective_schema(node)
          children = value.each_with_index.map do |item, index|
            child_schema = if index < schema.prefix_items.length
                             schema.prefix_items[index]
                           elsif schema.items
                             schema.items
                           else
                             Node.new(kind: :any, path: schema.path)
                           end
            build(item, child_schema, path: join_path(path, index.to_s),
                                      present: true, defaulted: false)
          end
          check_array_facets(value, schema, path, violations)
          @children = children
          @properties = {}
        end

        def check_object_facets(value, schema, path, violations)
          count = value.length
          if schema.facets[:minProperties] &&
              count < schema.facets[:minProperties]
            violations << violation(
              path, schema.path, :minProperties,
              "object has #{count} properties, minimum " \
              "#{schema.facets[:minProperties]}"
            )
          end
          if schema.facets[:maxProperties] &&
              count > schema.facets[:maxProperties]
            violations << violation(
              path, schema.path, :maxProperties,
              "object has #{count} properties, maximum " \
              "#{schema.facets[:maxProperties]}"
            )
          end
          schema.dependent_required.each do |trigger, required|
            next unless value.key?(trigger) || value.key?(trigger.to_sym)

            required.each do |name|
              next if value.key?(name) || value.key?(name.to_sym)

              violations << violation(
                path, schema.path, :dependentRequired,
                "property '#{name}' is required when '#{trigger}' is present"
              )
            end
          end
        end

        def check_array_facets(value, schema, path, violations)
          count = value.length
          if schema.facets[:minItems] && count < schema.facets[:minItems]
            violations << violation(
              path, schema.path, :minItems,
              "array has #{count} items, minimum #{schema.facets[:minItems]}"
            )
          end
          if schema.facets[:maxItems] && count > schema.facets[:maxItems]
            violations << violation(
              path, schema.path, :maxItems,
              "array has #{count} items, maximum #{schema.facets[:maxItems]}"
            )
          end
          if schema.facets[:uniqueItems] && value.uniq.length != count
            violations << violation(path, schema.path, :uniqueItems,
                                    "array items are not unique")
          end
          return unless schema.contains

          matches = value.count { |item| validates?(item, schema.contains) }
          min = schema.facets[:minContains] || 1
          max = schema.facets[:maxContains]
          if matches < min || (max && matches > max)
            violations << violation(
              path, schema.path, :contains,
              "array contains #{matches} matching items"
            )
          end
        end

        def validate_node(value, node, path, violations)
          if node.never?
            violations << violation(path, node.path, :never,
                                    "schema rejects every value")
            return
          end

          types = allowed_types(node)
          if types.any?
            actual = actual_type(value)
            unless type_allowed?(actual, types, node)
              violations << violation(
                path, node.path, :type,
                "expected #{types.join(' or ')}, got #{actual}"
              )
            end
          end
          check_value_constraints(value, node, path, violations)
          check_combinators(value, node, path, violations)
        end

        def allowed_types(node)
          return node.types if node.types.any?

          case node.kind
          when :object, :array, :string, :number, :integer, :boolean, :null
            [node.kind]
          else []
          end
        end

        def actual_type(value)
          case value
          when nil then :null
          when true, false then :boolean
          when Integer then :integer
          when Float then :number
          when String then :string
          when Hash then :object
          when Array then :array
          when Date, Time, DateTime, Canon::Toml::Datetime then :temporal
          else :scalar
          end
        end

        def type_allowed?(actual, types, node)
          return true if types.include?(actual)
          return true if actual == :integer && types.include?(:number)
          return true if actual == :temporal && types.include?(:string)
          return true if actual == :null && node.nillable

          false
        end

        def check_value_constraints(value, node, path, violations)
          if node.fixed? && value != node.fixed_value
            violations << violation(path, node.path, :fixed,
                                    "value does not equal fixed value")
          end
          if node.const? && value != node.const_value
            violations << violation(path, node.path, :const,
                                    "value does not equal const value")
          end
          if node.enum && !node.enum.include?(value)
            violations << violation(path, node.path, :enum,
                                    "value is not in enum")
          end
          check_numeric_facets(value, node, path, violations) if value.is_a?(Numeric)
          check_string_facets(value, node, path, violations) if value.is_a?(String)
          check_toml_temporal_kind(value, node, path, violations)
        end

        def check_toml_temporal_kind(value, node, path, violations)
          return unless defined?(Canon::Toml::Datetime) &&
            value.is_a?(Canon::Toml::Datetime)

          space = node.value_space
          return unless space && %i[date_time date time].include?(space.kind)

          actual = case value.kind
                   when :offset, :local then :date_time
                   when :date then :date
                   when :time then :time
                   end
          return if actual == space.kind

          violations << violation(
            path, node.path, :type,
            "expected #{space.kind}, got TOML #{value.kind}"
          )
        end

        def check_numeric_facets(value, node, path, violations)
          facets = node.facets
          if facets[:minimum].is_a?(Numeric) && value < facets[:minimum]
            violations << violation(path, node.path, :minimum,
                                    "value fails minimum #{facets[:minimum]}")
          end
          if facets[:maximum].is_a?(Numeric) && value > facets[:maximum]
            violations << violation(path, node.path, :maximum,
                                    "value fails maximum #{facets[:maximum]}")
          end
          if facets[:exclusiveMinimum].is_a?(Numeric) &&
              value <= facets[:exclusiveMinimum]
            violations << violation(
              path, node.path, :exclusiveMinimum,
              "value fails exclusiveMinimum #{facets[:exclusiveMinimum]}"
            )
          end
          if facets[:exclusiveMaximum].is_a?(Numeric) &&
              value >= facets[:exclusiveMaximum]
            violations << violation(
              path, node.path, :exclusiveMaximum,
              "value fails exclusiveMaximum #{facets[:exclusiveMaximum]}"
            )
          end
          multiple = facets[:multipleOf]
          return unless multiple.is_a?(Numeric) && multiple.positive?

          quotient = value.to_f / multiple
          unless (quotient - quotient.round).abs < 1e-9
            violations << violation(path, node.path, :multipleOf,
                                    "value is not a multiple of #{multiple}")
          end
        end

        def check_string_facets(value, node, path, violations)
          facets = node.facets
          length = value.length
          if facets[:minLength] && length < facets[:minLength]
            violations << violation(
              path, node.path, :minLength,
              "string length #{length} below #{facets[:minLength]}"
            )
          end
          if facets[:maxLength] && length > facets[:maxLength]
            violations << violation(
              path, node.path, :maxLength,
              "string length #{length} above #{facets[:maxLength]}"
            )
          end
          return unless facets[:pattern]

          unless Regexp.new(facets[:pattern].to_s).match?(value)
            violations << violation(path, node.path, :pattern,
                                    "string does not match pattern")
          end
        rescue RegexpError
          violations << violation(path, node.path, :pattern,
                                  "invalid pattern in schema")
        end

        def check_combinators(value, node, path, violations)
          if node.any_of.any? &&
              node.any_of.none? { |child| validates?(value, child) }
            violations << violation(path, node.path, :anyOf,
                                    "value matches no anyOf branch")
          end
          if node.one_of.any?
            matches = node.one_of.count { |child| validates?(value, child) }
            if matches != 1
              violations << violation(path, node.path, :oneOf,
                                      "value matches #{matches} oneOf branches")
            end
          end
          if node.all_of.any? &&
              node.all_of.any? { |child| !validates?(value, child) }
            violations << violation(path, node.path, :allOf,
                                    "value fails an allOf branch")
          end
          if node.not_schema && validates?(value, node.not_schema)
            violations << violation(path, node.path, :not,
                                    "value matches the not schema")
          end
        end

        # Lightweight validity check used for combinators and contains;
        # the typed-node violations remain the authoritative annotations.
        def validates?(value, schema, depth = 0)
          return false if depth > 100

          schema = effective_schema(schema)
          return false if schema.never?

          types = allowed_types(schema)
          if types.any? && !type_allowed?(actual_type(value), types, schema)
            return false
          end
          return false if schema.fixed? && value != schema.fixed_value
          return false if schema.const? && value != schema.const_value
          return false if schema.enum && !schema.enum.include?(value)
          return false unless scalar_facets_valid?(value, schema)
          return false unless combinators_valid?(value, schema, depth)

          validate_children?(value, schema, depth)
        end

        def combinators_valid?(value, schema, depth)
          if schema.any_of.any? &&
              schema.any_of.none? { |child| validates?(value, child, depth + 1) }
            return false
          end

          if schema.one_of.any?
            matches = schema.one_of.count do |child|
              validates?(value, child, depth + 1)
            end
            return false if matches != 1
          end
          if schema.all_of.any? &&
              schema.all_of.any? { |child| !validates?(value, child, depth + 1) }
            return false
          end
          if schema.not_schema && validates?(value, schema.not_schema, depth + 1)
            return false
          end

          true
        end

        def scalar_facets_valid?(value, schema)
          violations = []
          if value.is_a?(Numeric)
            check_numeric_facets(value, schema, "", violations)
          elsif value.is_a?(String)
            check_string_facets(value, schema, "", violations)
          end
          violations.empty?
        end

        def validate_children?(value, schema, depth)
          case value
          when Hash
            schema.required.each do |name|
              return false unless value.key?(name) || value.key?(name.to_sym)
            end
            value.each do |key, item|
              name = key.to_s
              child_schema = schema.properties[name]
              unless child_schema
                pattern = schema.pattern_properties.find do |pattern_key, _|
                  pattern_matches?(pattern_key, name)
                end
                if pattern
                  return false unless validates?(item, pattern.last, depth + 1)

                  next
                end
                child_schema = schema.additional_properties ||
                  schema.unevaluated_properties
                next unless child_schema
                return false if child_schema.never?
              end
              return false unless validates?(item, child_schema, depth + 1)
            end
          when Array
            value.each_with_index do |item, index|
              child_schema = schema.prefix_items[index] || schema.items
              if child_schema && !validates?(item, child_schema, depth + 1)
                return false
              end
            end
          end
          true
        end

        def inferred_datatype(value, tag)
          space = inferred_value_space(tag, value)
          return nil unless space

          Datatype.new(name: datatype_name_for(tag, value),
                       value_space: space)
        end

        def inferred_value_space(tag, value)
          case tag
          when :integer then ValueSpace.new(kind: :integer)
          when :float, :number then ValueSpace.new(kind: :decimal)
          when :boolean then ValueSpace.new(kind: :boolean)
          when :null then ValueSpace.new(kind: :null)
          when :string then ValueSpace.new(kind: :string)
          when :date then ValueSpace.new(kind: :date, timezone: :prohibited)
          when :time then ValueSpace.new(kind: :time, timezone: :required)
          when :date_time
            timezone = if value.is_a?(Canon::Toml::Datetime) && value.kind == :local
                         :prohibited
                       else
                         :required
                       end
            ValueSpace.new(kind: :date_time, timezone: timezone)
          when :duration then ValueSpace.new(kind: :duration)
          when :mapping, :table then ValueSpace.new(kind: :map)
          when :sequence, :array, :array_of_tables
            ValueSpace.new(kind: :list)
          else ValueSpace.new(kind: :any)
          end
        end

        def datatype_name_for(tag, _value)
          case tag
          when :date_time then "xs:dateTime"
          when :date then "xs:date"
          when :time then "xs:time"
          when :duration then "xs:duration"
          when :integer then "xs:integer"
          when :float, :number then "xs:decimal"
          when :boolean then "xs:boolean"
          when :mapping, :table then "map"
          when :sequence, :array, :array_of_tables then "list"
          else "xs:string"
          end
        end

        def tag_for(value)
          case value
          when nil then :null
          when true, false then :boolean
          when Integer then :integer
          when Float then :float
          when String then :string
          when Hash then @format == :toml ? :table : :mapping
          when Array then @format == :toml ? :array : :sequence
          when Canon::Toml::Datetime
            case value.kind
            when :date then :date
            when :time then :time
            else :date_time
            end
          when DateTime then :date_time
          when Time then :date_time
          when Date then :date
          else :scalar
          end
        end

        def inferred_ordering(tag)
          case tag
          when :array, :array_of_tables, :sequence then :ordered
          when :mapping, :table, :inline_table then :unordered
          end
        end

        def join_path(path, segment)
          "#{path}/#{escape_segment(segment)}"
        end

        def escape_segment(value)
          value.to_s.gsub("~", "~0").gsub("/", "~1")
        end

        def violation(path, schema_path, keyword, message)
          TypedViolation.new(path: path, schema_path: schema_path,
                             keyword: keyword, message: message)
        end
      end
    end
  end
end
# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/ParameterLists, Metrics/PerceivedComplexity
