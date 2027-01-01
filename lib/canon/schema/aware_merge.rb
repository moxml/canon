# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Naming/MethodParameterName

module Canon
  module Schema
    # Schema-aware three-way merge (L3, moxml/canon#550).
    #
    # Consumes the L2 typed instance model (Schema IR + TypedDocument /
    # XMLTypedDocument) and merges two divergent edits of a common base
    # with schema declarations driving the match plan:
    #
    # * XML content models — xs:sequence is ordered, xs:all and RELAX NG
    #   interleave are unordered; xs:choice alternatives and substitution
    #   groups report choice/substitution conflicts; xsi:type changes
    #   report type-change conflicts;
    # * JSON/YAML/TOML data models — tables and objects are unordered
    #   maps, arrays are ordered, keyed arrays align by schema identities
    #   (x-key/x-primary-key/x-identity/x-unique, XSD xs:key/xs:unique,
    #   XML ID/xml:id) or the manual match_by override;
    # * typed value comparison — numeric (exact Rational, tolerance),
    #   temporal (offset instants vs local values), Unicode
    #   normalization, booleans and strings via ValueComparator;
    # * defaults/fixed/nil/required handling — absent properties with a
    #   schema default compare equal to the explicit default; fixed/const
    #   violations, missing required properties and nil mismatches are
    #   conflicts; the best-effort merged document is validated against
    #   the schema and any remaining violations become conflicts;
    # * optional conflict classification hook — a callable receives each
    #   conflict hash and returns labels/severity/explanation metadata.
    #
    # Schema-less Canon::Merge is unchanged; TOML remains unsupported
    # without a schema (its schema-aware lane is enabled by passing
    # `schema:`).
    module AwareMerge
      autoload :InstanceMerge, "canon/schema/aware_merge/instance_merge"
      autoload :XMLMerge, "canon/schema/aware_merge/xml_merge"
      autoload :Helpers, "canon/schema/aware_merge/helpers"

      extend Helpers

      module_function

      # Merges `base`, `ours` and `theirs` under `schema`.
      #
      # @param base [String, Hash, Array] common ancestor document
      # @param ours [String, Hash, Array] our document
      # @param theirs [String, Hash, Array] their document
      # @param schema [IR, Node, Hash, String] schema IR, JSON Schema,
      #   XML schema or filesystem path
      # @param format [Symbol, nil] :xml, :json, :yaml or :toml
      # @param dialect [Symbol, String, nil] schema dialect hint
      # @param options [Hash] tolerance, normalization, yaml_schema,
      #   match_by and conflict classifier options
      # @return [Canon::Merge::Result]
      def merge(base, ours, theirs, schema:, format: nil, dialect: nil,
                **options)
        ir = AwareDiff.load_schema(schema, dialect: dialect)
        fmt = resolve_format(format, base, ours, theirs, ir)
        opts = normalize_options(options, format: fmt)
        if fmt == :xml
          XMLMerge.new(ir, opts).merge(base, ours, theirs)
        else
          InstanceMerge.new(ir, opts).merge(base, ours, theirs)
        end
      end

      def resolve_format(format, base, ours, theirs, ir)
        normalized = normalize_format(format)
        return normalized if normalized

        return :xml if xml_schema_ir?(ir)

        [base, ours, theirs].each do |document|
          inferred = infer_format(document)
          return inferred if inferred
        end
        :json
      end

      def normalize_format(format)
        return nil if format.nil?

        value = format.to_s.downcase.to_sym
        value = :xml if %i[html html4 html5].include?(value)
        return value if %i[xml json yaml toml].include?(value)

        raise InvalidSchemaError,
              "unsupported schema-aware merge format: #{format.inspect} " \
              "(expected xml, json, yaml or toml)"
      end

      def xml_schema_ir?(ir)
        %w[xsd dtd relax_ng].include?(ir.dialect.to_s)
      end

      def infer_format(document)
        case document
        when Hash, Array then :json
        when String then infer_string_format(document)
        end
      rescue StandardError
        nil
      end

      def infer_string_format(text)
        stripped = text.lstrip
        return :xml if stripped.start_with?("<")
        return :json if stripped.start_with?("{", "[")
        return :toml if toml_like?(text)
        return :yaml if text.match?(/^\s*(?:---|[\w-]+:\s)/m)

        nil
      end

      def toml_like?(text)
        text.match?(/^\s*\[\[?[A-Za-z0-9_.-]+\]\]?\s*$/m) ||
          (text.match?(/^\s*[A-Za-z0-9_.-]+\s*=\s*/m) &&
            !text.match?(/^\s*[\w-]+:\s/m))
      end

      def normalize_options(options, format:)
        opts = options.dup
        tolerance = opts.key?(:numeric_tolerance) ? opts[:numeric_tolerance] : 0
        if opts.key?(:numeric_tolerance)
          Canon::Comparison::MatchOptions::ValueRules
            .validate_numeric_tolerance!(tolerance)
        end
        normalization = opts.fetch(:unicode_normalization, :none)
        Canon::Comparison::MatchOptions::ValueRules
          .validate_unicode_normalization!(normalization)
        yaml_schema = YAMLNative.validate_schema!(opts.fetch(:yaml_schema, :core))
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
          classifier: opts[:conflict_classifier] || opts[:classifier],
          format: format,
        )
      end

      def build_typed(document, format, ir, yaml_schema: :core)
        case format
        when :xml
          unless xml_schema_ir?(ir)
            raise InvalidSchemaError,
                  "XML documents require an XML schema dialect (XSD, DTD " \
                  "or RELAX NG), got #{ir.dialect}"
          end
          TypedXML.build(document, ir)
        else
          if xml_schema_ir?(ir)
            raise InvalidSchemaError,
                  "XML schema dialect #{ir.dialect} cannot merge #{format} documents"
          end
          if format == :yaml &&
              (document.is_a?(String) || document.is_a?(YAMLNative::Stream))
            typed = YAMLNative.build_typed(document, ir, schema: yaml_schema)
            if typed.is_a?(YAMLNative::TypedStream)
              raise InvalidSchemaError,
                    "schema-aware merge supports single-document YAML only"
            end
            return typed
          end

          TypedDocument.build(document, ir, format: format)
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Naming/MethodParameterName
