# frozen_string_literal: true

module Canon
  module Schema
    # Schema-level compatibility diff (moxml/canon#544).
    #
    # Compares two schema versions structurally and returns conservative
    # compatibility verdicts and granular change records. Direction-neutral
    # by design: each change carries an impact on the set of accepted
    # instances, and callers read the backward verdict (old instances under
    # the new schema) and/or the forward verdict (new instances under the
    # old schema). Application policies (direction, producer/consumer rules)
    # belong to the policy layer (moxml/canon#549).
    #
    # @example
    #   result = Canon::Schema::Compatibility.diff(old_schema, new_schema)
    #   result.verdict              # => :compatible, :incompatible or :unknown
    #   result.changes.map(&:kind)  # => [:required_added, ...]
    module Compatibility
      IMPACTS = %i[widening narrowing incompatible neutral unknown].freeze
      VERDICTS = %i[compatible incompatible unknown].freeze

      autoload :Change, "canon/schema/compatibility/change"
      autoload :Result, "canon/schema/compatibility/result"
      autoload :TextView, "canon/schema/compatibility/text_view"
      autoload :SarifView, "canon/schema/compatibility/sarif_view"
      autoload :JSONSchemaComparer, "canon/schema/compatibility/json_schema"
      autoload :XMLSchemaComparer, "canon/schema/compatibility/xml"

      module_function

      # Compares two schema versions.
      #
      # @param old_schema [IR, Node, Hash, String] old schema
      # @param new_schema [IR, Node, Hash, String] new schema
      # @param dialect [Symbol, String, nil] explicit dialect
      #   (:json_schema, :xsd, :dtd, :relax_ng); detected from IR/source
      #   when omitted
      # @return [Canon::Schema::Compatibility::Result]
      def diff(old_schema, new_schema, dialect: nil)
        old_ir = load_schema(old_schema, dialect: dialect)
        new_ir = load_schema(new_schema, dialect: dialect)
        comparator = comparer_for(old_ir, new_ir)
        changes = comparator.compare(old_ir, new_ir)
        Result.new(
          changes: changes,
          old_schema: old_ir,
          new_schema: new_ir,
          dialect: dialect_name(old_ir, new_ir),
        )
      end

      def compare(old_schema, new_schema, dialect: nil)
        diff(old_schema, new_schema, dialect: dialect)
      end

      # Loads a schema source into an IR for comparison.
      #
      # @param source [IR, Node, Hash, String]
      # @param dialect [Symbol, String, nil]
      # @return [Canon::Schema::IR]
      def load_schema(source, dialect: nil)
        return source if source.is_a?(IR)

        if source.is_a?(Node)
          ir = IR.new(
            dialect: if dialect
                       dialect.to_s
                     else
                       source.metadata[:dialect] ||
                                   "json_schema"
                     end,
            root: source,
          )
          return ir
        end

        resolved = dialect || detectable_dialect(source)
        case normalize_dialect(resolved)
        when :json_schema
          JSONSchema.load(source)
        when :xsd, :dtd, :relax_ng
          XMLSchema.load(source, dialect: resolved)
        end
      end

      def ir_dialect(schema_ir)
        return nil unless schema_ir.is_a?(IR)

        value = schema_ir.dialect.to_s
        return nil if value.empty? || value == "inline"

        value
      end

      def detectable_dialect(source)
        if source.is_a?(String)
          stripped = source.lstrip
          if stripped.start_with?("<")
            return peek_xml_dialect(stripped)
          end
          return :dtd if stripped.start_with?("<!")
        end
        :json_schema
      end

      def peek_xml_dialect(text)
        return :dtd if text.start_with?("<!")

        root = text[/<([A-Za-z_][\w.-]*:)?([A-Za-z_][\w.-]*)[^>]*>/m]
        return :dtd if root.nil? || root.start_with?("<!")

        if text.include?(XMLSchema::RELAXNG_NS)
          :relax_ng
        else
          :xsd
        end
      end

      def normalize_dialect(dialect)
        return :json_schema if dialect.nil?

        text = dialect.to_s
        if text == JSON_SCHEMA_2020_12 ||
            text.start_with?("https://json-schema.org/",
                             "http://json-schema.org/")
          return :json_schema
        end

        key = text.downcase.tr("-", "_").to_sym
        return :json_schema if %i[json json_schema jsonschema].include?(key)
        return :json_schema if key.to_s == "2020_12"
        return :relax_ng if %i[relax_ng relaxng rng].include?(key)
        return :xsd if %i[xml xsd xmlschema].include?(key)
        return :dtd if key == :dtd

        raise InvalidSchemaError,
              "unsupported schema diff dialect: #{dialect.inspect}"
      end

      def dialect_name(old_ir, new_ir)
        old_dialect = old_ir.dialect.to_s
        if old_dialect == JSON_SCHEMA_2020_12 ||
            %w[json_schema json].include?(old_dialect)
          "json_schema"
        elsif XMLSchema::DIALECTS.map(&:to_s).include?(old_dialect)
          old_dialect
        else
          normalize_dialect(new_ir.dialect).to_s
        end
      end

      def comparer_for(old_ir, new_ir)
        dialect = dialect_name(old_ir, new_ir)
        if dialect == "json_schema"
          JSONSchemaComparer.new
        else
          XMLSchemaComparer.new
        end
      end

      # Renders a result as unified text, JSON-ready Hash, or SARIF.
      def render(result, format: :unified, source_uri: nil)
        case format.to_s.downcase.to_sym
        when :unified, :text
          TextView.render(result)
        when :json
          result.to_h
        when :sarif
          SarifView.render(result, source_uri: source_uri)
        else
          raise InvalidSchemaError,
                "unsupported schema diff output format: #{format.inspect}"
        end
      end
    end
  end
end
