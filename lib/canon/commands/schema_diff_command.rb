# frozen_string_literal: true

module Canon
  module Commands
    # `canon schema-diff OLD NEW`: schema-level compatibility diff
    # (moxml/canon#544). Exit codes follow the CLI contract: 0 compatible
    # (old instances remain valid under the new schema), 1 incompatible or
    # unknown (not proven compatible), 2 error.
    class SchemaDiffCommand
      OUTPUT_FORMATS = %w[unified json sarif].freeze
      DIALECTS = %w[auto json_schema xsd dtd relax_ng].freeze

      def initialize(options = {})
        @options = options
      end

      def run(old_file, new_file)
        old_source = read_schema(old_file)
        new_source = read_schema(new_file)
        dialect = resolve_dialect
        result = Canon::Schema::Compatibility.diff(
          old_source, new_source, dialect: dialect
        )
        format = resolve_format
        rendered = Canon::Schema::Compatibility.render(
          result, format: format, source_uri: new_file
        )
        output = if rendered.is_a?(String)
                   rendered
                 else
                   Canon::JsonParsing.pretty_generate(rendered)
                 end
        write_output(output)
        exit_code_for(result)
      rescue SystemCallError => e
        warn "Error: #{e.message}"
        Cli::ExitCodes::ERROR
      rescue StandardError => e
        warn "Error: #{e.message}"
        Cli::ExitCodes::ERROR
      end

      private

      def read_schema(path)
        File.read(path, encoding: "utf-8")
      end

      def resolve_dialect
        value = @options[:dialect]
        return nil if value.nil? || value.to_s == "auto"

        unless DIALECTS.include?(value.to_s)
          raise Canon::Schema::InvalidSchemaError,
                "unsupported schema dialect: #{value.inspect}"
        end
        value.to_sym
      end

      def resolve_format
        value = (@options[:format] || @options[:output_format] || "unified")
          .to_s.downcase
        unless OUTPUT_FORMATS.include?(value)
          raise Canon::Schema::InvalidSchemaError,
                "unsupported schema diff output format: #{value.inspect} " \
                "(expected unified, json or sarif)"
        end
        value.to_sym
      end

      def write_output(output)
        text = output.end_with?("\n") ? output : "#{output}\n"
        if @options[:output]
          File.write(@options[:output], text)
        else
          print text
        end
      end

      def exit_code_for(result)
        if result.backward_verdict == :compatible
          Cli::ExitCodes::SUCCESS
        else
          Cli::ExitCodes::DIFFERENCES
        end
      end
    end
  end
end
