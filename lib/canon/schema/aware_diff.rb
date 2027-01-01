# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName

module Canon
  module Schema
    # Schema-aware diff engine (L3): consumes the L2 typed instance model
    # and drives comparison from schema declarations — ordering
    # (xs:sequence vs xs:all, objects/tables unordered, arrays ordered),
    # identity (xs:key/xs:unique/ID/xml:id/JSON Schema/TOML hints and
    # match_by overrides), choice/substitution/xsi:type alternatives,
    # typed value spaces (numeric tolerance and Unicode normalization
    # overrides, lexical fallback for schema-invalid values), and
    # defaults/fixed/nillable declarations. Every produced DiffNode
    # carries schema annotations (schema path, declared type,
    # required/optional, identity key, change kind). Schema-less
    # comparison stays byte-for-byte unchanged.
    module AwareDiff
      autoload :JSONDiff, "canon/schema/aware_diff/json_diff"
      autoload :XMLDiff, "canon/schema/aware_diff/xml_diff"

      # Comparison outcome of a schema-aware diff run.
      class Result
        attr_reader :differences, :format, :algorithm, :schema, :expected,
                    :received

        def initialize(differences:, format:, algorithm:, schema:,
                       expected:, received:)
          @differences = differences.freeze
          @format = format
          @algorithm = algorithm
          @schema = schema
          @expected = expected
          @received = received
          freeze
        end

        def equivalent?
          @differences.none?(&:normative?)
        end

        def normative_differences
          @differences.select(&:normative?)
        end

        def informative_differences
          @differences.select(&:informative?)
        end

        def schema_annotated?
          @differences.any?(&:schema_annotated?)
        end

        def to_h
          {
            format: @format,
            algorithm: @algorithm,
            dialect: @schema.dialect,
            equivalent: equivalent?,
            differences: @differences.map(&:to_h),
          }
        end
      end

      # Shared helpers for the typed JSON/YAML/TOML and XML diff engines.
      module Helpers
        # Builds an annotated DiffNode.
        def build_diff(path:, dimension:, reason:, before: nil, after: nil,
                       schema_node: nil, schema_path: nil, schema_type: nil,
                       schema_required: nil, identity_key: nil,
                       change_kind: nil, normative: true, node1: nil,
                       node2: nil, kind: nil)
          annotated_path = schema_path || schema_node&.path
          annotated_type = schema_type || declared_type(schema_node)
          required = if schema_required.nil? && schema_node
                       schema_node.cardinality.required?
                     elsif schema_required.nil?
                       false
                     else
                       schema_required
                     end
          schema_kind = kind || change_kind
          Canon::Diff::DiffNode.new(
            node1: node1,
            node2: node2,
            dimension: dimension,
            reason: reason,
            path: path,
            serialized_before: display_value(before),
            serialized_after: display_value(after),
            schema_path: annotated_path,
            schema_type: annotated_type,
            schema_required: required,
            identity_key: identity_key,
            schema_change_kind: schema_kind,
            normative: normative,
          )
        end

        # Applies normative after construction (initializer does not take
        # a normative keyword on DiffNode itself).
        def make_diff(**kwargs)
          node = build_diff(**kwargs)
          node.normative = kwargs.fetch(:normative, true)
          node
        end

        def declared_type(node)
          return nil unless node

          metadata = node.metadata || {}
          type = metadata[:type] || metadata[:type_local]
          return type.to_s if type.is_a?(String) && !type.empty?

          datatype = node.datatype
          if datatype&.name && !datatype.name.empty?
            return datatype.name
          end

          types = node.types
          return types.join("|") unless types.empty?

          kind = node.kind.to_s
          kind == "schema" ? nil : kind
        end

        def value_required?(node)
          node ? node.cardinality.required? : false
        end

        def display_value(value)
          case value
          when nil then "nil"
          when String then value
          when Numeric, TrueClass, FalseClass then value.to_s
          when Array, Hash then Canon::JsonParsing.generate(value)
          else
            value.respond_to?(:to_s) ? value.to_s : value.inspect
          end
        rescue StandardError
          value.to_s
        end

        def scalar_options
          {
            tolerance: @tolerance,
            unicode_normalization: @unicode_normalization,
            semantic_types: @semantic_types,
          }
        end

        def compare_scalar(value1, value2, schema_node:, lexical:,
                           namespaces: nil)
          Canon::Schema::ValueComparator.compare(
            value1, value2,
            node: schema_node,
            tolerance: @tolerance,
            unicode_normalization: @unicode_normalization,
            namespaces: namespaces,
            lexical: lexical
          )
        end

        def scalar_dimension(result)
          result.typed? ? :typed_value : :value
        end

        def scalar_change_kind(result)
          if result.lexical_fallback?
            :schema_invalid_value
          elsif result.typed?
            :typed_value
          else
            :value
          end
        end

        def scalar_reason(result, before, after)
          base = "typed value differs"
          if result.lexical_fallback?
            "lexical fallback: #{result.reason} " \
              "(#{display_value(before)} vs #{display_value(after)})"
          elsif result.typed?
            "#{base} (#{result.before} vs #{result.after})"
          else
            "value differs (#{display_value(before)} vs " \
              "#{display_value(after)})"
          end
        end

        def validation_change_kind(keyword)
          case keyword.to_sym
          when :required then :missing_required
          when :fixed, :const then :fixed_violation
          when :type then :type_mismatch
          when :order then :order
          when :identity then :identity_violation
          when :nil, :xsiType then :value_semantics
          else :facet_violation
          end
        end

        def normalize_fields(fields)
          Array(fields).compact.map(&:to_s)
        end
      end

      extend Helpers

      module_function

      # Runs a schema-aware comparison and returns a {Result}.
      #
      # @param obj1 [Object] expected document (String or parsed object/node)
      # @param obj2 [Object] received document
      # @param schema [IR, Node, Hash, String] schema IR, inline node,
      #   JSON Schema Hash/text, XML schema text/path or file path
      # @param format [Symbol, nil] :xml, :json, :yaml or :toml
      # @param dialect [String, Symbol, nil] optional schema dialect hint
      # @param algorithm [Symbol] :dom or :semantic
      # @param options [Hash] comparison overrides (numeric_tolerance,
      #   unicode_normalization, semantic_types, match_by, ...)
      # @return [Result]
      def diff(obj1, obj2, schema:, format: nil, dialect: nil,
               algorithm: :dom, **options)
        ir = load_schema(schema, dialect: dialect)
        fmt = resolve_format(format, obj1, obj2, ir)
        options = normalize_options(options, format: fmt,
                                             algorithm: algorithm)
        expected = build_typed(obj1, fmt, ir,
                               yaml_schema: options[:yaml_schema])
        received = build_typed(obj2, fmt, ir,
                               yaml_schema: options[:yaml_schema])
        differences = []
        emit_validation_diffs(expected, received, fmt, differences, ir)
        engine = engine_for(fmt, options)
        engine.compare_documents(expected, received, differences)
        Result.new(
          differences: differences,
          format: fmt,
          algorithm: options[:algorithm],
          schema: ir,
          expected: expected,
          received: received,
        )
      end

      # Boolean/ComparisonResult facade mirroring Comparison.equivalent?.
      def compare(obj1, obj2, schema:, format: nil, dialect: nil,
                  algorithm: :dom, verbose: false, **options)
        result = diff(obj1, obj2, schema: schema, format: format,
                                  dialect: dialect, algorithm: algorithm,
                                  **options)
        return result.equivalent? unless verbose

        comparison_result(result, obj1, obj2, options, algorithm)
      end

      # Builds the unified ComparisonResult carrying schema DiffNodes.
      def comparison_result(result, obj1, obj2, options, algorithm)
        Canon::Comparison::ComparisonResult.new(
          differences: result.differences,
          preprocessed_strings: [display_source(obj1), display_source(obj2)],
          original_strings: [display_source(obj1), display_source(obj2)],
          format: result.format,
          match_options: options.merge(schema: result.schema),
          algorithm: algorithm.to_sym,
        )
      end

      def display_source(obj)
        return obj if obj.is_a?(String)

        case obj
        when Hash, Array then Canon::JsonParsing.pretty_generate(obj)
        else obj.to_s
        end
      rescue StandardError
        obj.to_s
      end

      # Loads/coerces a schema source into an IR.
      def load_schema(schema, dialect: nil)
        case schema
        when IR then schema
        when Node then IR.new(dialect: "inline", root: schema)
        when Hash then JSONSchema.load(schema)
        when String then load_schema_string(schema, dialect)
        else
          raise InvalidSchemaError,
                "schema must be an IR, Node, Hash or String, " \
                "got #{schema.class}"
        end
      end

      def load_schema_string(schema, dialect)
        text = schema
        if !looks_like_schema_text?(text) && file_path?(text)
          text = File.read(text)
        end
        if dialect && xml_dialect?(dialect)
          return XMLSchema.load(text, dialect: normalize_dialect(dialect))
        end
        if dialect && !xml_dialect?(dialect)
          return JSONSchema.load(text)
        end

        stripped = text.lstrip
        if stripped.start_with?("<")
          XMLSchema.load(text)
        else
          JSONSchema.load(text)
        end
      rescue Errno::ENOENT => e
        raise InvalidSchemaError, "schema file not found: #{e.message}"
      end

      def looks_like_schema_text?(text)
        stripped = text.lstrip
        stripped.start_with?("<", "{", "[", "true", "false")
      end

      def file_path?(text)
        !text.include?("\n") && File.file?(text)
      rescue StandardError
        false
      end

      def normalize_dialect(dialect)
        value = dialect.to_s.downcase.tr("-", "_")
        case value
        when "xsd", "xml", "xmlschema" then :xsd
        when "dtd" then :dtd
        when "relax_ng", "relaxng", "rng" then :relax_ng
        when "json", "json_schema", "jsonschema" then :json_schema
        else
          raise InvalidSchemaError, "unsupported schema dialect: #{dialect.inspect}"
        end
      end

      def xml_dialect?(dialect)
        value = dialect.to_s.downcase.tr("-", "_")
        %w[xsd xml xmlschema dtd relax_ng relaxng rng].include?(value)
      end

      def xml_schema_ir?(ir)
        %w[xsd dtd relax_ng].include?(ir.dialect.to_s)
      end

      # Resolves the document format.
      def resolve_format(format, obj1, obj2, ir)
        fmt = normalize_format(format)
        return fmt if fmt

        if xml_schema_ir?(ir)
          return :xml
        end

        inferred = infer_format(obj1) || infer_format(obj2)
        inferred ||= :json
        inferred = :json if %i[ruby_object string].include?(inferred)
        inferred
      end

      def normalize_format(format)
        return nil if format.nil?

        value = format.to_s.downcase.to_sym
        value = :xml if %i[html html4 html5].include?(value)
        return value if %i[xml json yaml toml].include?(value)

        raise InvalidSchemaError,
              "unsupported schema-aware format: #{format.inspect} " \
              "(expected xml, json, yaml or toml)"
      end

      def infer_format(obj)
        case obj
        when Hash, Array then :json
        when String
          stripped = obj.lstrip
          return :xml if stripped.start_with?("<")
          return :json if stripped.start_with?("{", "[")
          return :toml if toml_like?(obj)
          return :yaml if yaml_like?(obj)

          nil
        else
          return :xml if Canon::Comparison::NodeInspector.xml_node?(obj)

          nil
        end
      rescue StandardError
        nil
      end

      def toml_like?(text)
        text.match?(/^\s*\[\[?[A-Za-z0-9_.-]+\]\]?\s*$/m) ||
          (text.match?(/^\s*[A-Za-z0-9_.-]+\s*=\s*/m) && !text.match?(/^\s*[\w-]+:\s/m))
      end

      def yaml_like?(text)
        text.match?(/^\s*(?:---|[\w-]+:\s)/m)
      end

      def normalize_options(options, format:, algorithm:)
        opts = options.dup
        opts[:algorithm] = normalize_algorithm(algorithm || opts[:diff_algorithm])
        tolerance = opts.key?(:numeric_tolerance) ? opts[:numeric_tolerance] : 0
        if opts.key?(:numeric_tolerance)
          Canon::Comparison::MatchOptions::ValueRules.validate_numeric_tolerance!(tolerance)
        end
        normalization = opts.fetch(:unicode_normalization, :none)
        Canon::Comparison::MatchOptions::ValueRules.validate_unicode_normalization!(normalization)
        yaml_schema = Canon::Schema::YAMLNative.validate_schema!(
          opts.fetch(:yaml_schema, :core),
        )
        match_by = opts[:match_by]
        spec = unless match_by.nil?
                 Canon::Comparison::MatchOptions::MatchBy.parse(format, match_by)
               end
        opts.merge(
          tolerance: tolerance,
          unicode_normalization: normalization.to_sym,
          semantic_types: opts[:semantic_types] == true,
          match_by_spec: spec,
          yaml_schema: yaml_schema,
          format: format,
        )
      end

      def normalize_algorithm(algorithm)
        value = (algorithm || :dom).to_sym
        return :semantic if %i[semantic semantic_tree].include?(value)
        return :dom if value == :dom

        raise InvalidSchemaError, "unsupported diff algorithm: #{algorithm.inspect}"
      end

      def build_typed(obj, format, ir, yaml_schema: :core)
        if format == :xml
          unless xml_schema_ir?(ir)
            raise InvalidSchemaError,
                  "XML documents require an XML schema dialect (XSD, DTD " \
                  "or RELAX NG), got #{ir.dialect}"
          end
          TypedXML.build(obj, ir)
        else
          if xml_schema_ir?(ir)
            raise InvalidSchemaError,
                  "XML schema dialect #{ir.dialect} cannot type #{format} documents"
          end
          if (format == :yaml) && (obj.is_a?(String) || obj.is_a?(YAMLNative::Stream))
            return YAMLNative.build_typed(obj, ir, schema: yaml_schema)
          end

          TypedDocument.build(obj, ir, format: format)
        end
      end

      def engine_for(format, options)
        if format == :xml
          XMLDiff.new(options)
        else
          JSONDiff.new(options)
        end
      end

      def emit_validation_diffs(expected, received, _format, differences, ir)
        [[expected, "expected"], [received, "received"]].each do |typed, side|
          typed.violations.each do |violation|
            schema_node = schema_node_at(ir, violation.schema_path)
            diff = Canon::Diff::DiffNode.new(
              node1: nil,
              node2: nil,
              dimension: :schema_validation,
              reason: "schema violation (#{side}): #{violation.message}",
              path: violation.path,
              schema_path: violation.schema_path,
              schema_type: declared_type(schema_node),
              schema_required: if violation.keyword == :required ||
                schema_node&.cardinality&.required?
                                 true
                               else
                                 false
                               end,
              schema_change_kind: validation_change_kind(violation.keyword),
              normative: true,
            )
            differences << diff
          end
        end
      end

      def schema_node_at(ir, schema_path)
        ir.node_at(schema_path)
      rescue InvalidSchemaError
        nil
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName
