# frozen_string_literal: true

module Canon
  module Validators
    # XSD validation (W5.1) through the moxml XSD face: schema
    # compilation, whole-instance assessment, enumerated failures. The
    # schema is a compiled `Moxml::XSD::Schema` — callers validating many
    # documents against one schema compile once and reuse (compilation
    # is the expensive step).
    #
    #     schema = Canon::Validators::XsdValidator.compile(schema_xml)
    #     Canon::Validators::XsdValidator.validate!(xml, schema: schema)
    class XsdValidator < BaseValidator
      # Compile a schema from XSD text. Raises Canon::ValidationError
      # when the text is not well-formed XML, and when the engine
      # reports schema-level problems.
      #
      # @param schema_xml [String] the XSD document
      # @return [Moxml::XSD::Schema] the compiled schema
      def self.compile(schema_xml)
        Canon::XmlParsing.moxml_context.xsd(schema_xml)
      rescue Moxml::XSD::SchemaError, Moxml::ParseError => e
        raise Canon::ValidationError.new(
          "schema invalid: #{e.message}",
          format: :xml,
        )
      end

      # Validate an XML instance against a compiled schema
      #
      # @param input [String] the XML instance
      # @param schema [Moxml::XSD::Schema] a compiled schema
      # @raise [Canon::ValidationError] if the instance fails
      #   assessment; the message carries the first failure, details
      #   carry the full enumerated list
      # @return [void]
      def self.validate!(input, schema:)
        return if input.nil? || input.strip.empty?

        errors = schema.validate(input)
        return if errors.empty?

        raise Canon::ValidationError.new(
          errors.first.to_s,
          format: :xml,
          details: errors.join("\n"),
        )
      end
    end
  end
end
