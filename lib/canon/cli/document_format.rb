# frozen_string_literal: true

module Canon
  class Cli
    # Document text helpers shared by the `format` and `diff` commands
    # (moxml/canon#453): parsing document content into the comparison
    # inputs, rendering content in canon's pretty-printed display form,
    # and the per-format file-size guard.
    module DocumentFormat
      module_function

      # Parse raw content into a Ruby document: JSON and YAML parse to
      # Ruby objects; XML and HTML return the text unchanged.
      #
      # @param content [String] the document text
      # @param format [Symbol] the document format
      # @return [String, Object] the parsed document
      # @raise [Canon::Error] for an unsupported format
      def parse(content, format)
        case format
        when :xml, :html, :html4, :html5
          content
        when :json
          Canon::JsonParsing.parse(content)
        when :yaml
          Canon::YamlParsing.safe_load(content)
        when :toml
          Canon::Toml.parse(content)
        else
          raise Canon::Error, "Unsupported format: #{format}"
        end
      end

      # Comparison inputs for a document pair (moxml/canon#453): XML and
      # HTML compare as their text without a format hint (as before);
      # JSON and YAML ride the structured comparators as document text
      # with the format hint — the comparators parse the text
      # themselves. A mixed JSON/YAML pair is normalised to JSON text.
      #
      # @param content1 [String] first document text
      # @param format1 [Symbol] first format
      # @param content2 [String] second document text
      # @param format2 [Symbol] second format
      # @return [Array(String, String, Symbol, nil)] inputs and hint
      def comparison_inputs(content1, format1, content2, format2)
        hint = comparison_hint(format1, format2)
        return [content1, content2, nil] unless hint

        if hint == :yaml
          validate_yaml(content1)
          validate_yaml(content2)
          return [content1, content2, :yaml]
        end
        if hint == :toml
          Canon::Toml.parse(content1)
          Canon::Toml.parse(content2)
          return [content1, content2, :toml]
        end

        [json_text(content1, format1), json_text(content2, format2), :json]
      end

      # The comparison format hint for a document pair, or nil when the
      # pair needs none (XML/HTML).
      #
      # @param format1 [Symbol] first format
      # @param format2 [Symbol] second format
      # @return [Symbol, nil] :json or :yaml
      def comparison_hint(format1, format2)
        return :toml if format1 == :toml && format2 == :toml
        return nil unless tree_format?(format1) || tree_format?(format2)
        return :yaml if format1 == :yaml && format2 == :yaml

        :json
      end

      # Render content in canon's pretty-printed display form.
      #
      # @param content [String] the document text
      # @param format [Symbol] the document format
      # @param indent [Integer] indentation amount
      # @param indent_type [String] "space" or "tab"
      # @return [String] the rendered document
      # @raise [Canon::Error] for an unsupported format
      def render(content, format, indent: 2, indent_type: "space")
        case format
        when :xml
          Canon::PrettyPrinter::Xml.new(
            indent: indent, indent_type: indent_type,
          ).format(content)
        when :json
          Canon::PrettyPrinter::Json.new(
            indent: indent, indent_type: indent_type,
          ).format(content)
        when :html, :html4, :html5
          Canon::PrettyPrinter::Html.new(
            indent: indent, indent_type: indent_type,
          ).format(content)
        when :yaml
          Canon.format(content, :yaml)
        when :toml
          Canon::Toml.canonical_form(content)
        else
          raise Canon::Error, "Unsupported format: #{format}"
        end
      end

      # True for the structured tree formats compared as Ruby objects.
      #
      # @param format [Symbol] the document format
      # @return [Boolean]
      def tree_format?(format)
        %i[json yaml].include?(format)
      end

      # JSON text for a document: JSON content as-is (validated with the
      # JSON parser so malformed input errors instead of comparing as
      # text, which the comparator's parse fallback would allow), YAML
      # content parsed and rendered as JSON.
      #
      # @param content [String] the document text
      # @param format [Symbol] the document format (:json or :yaml)
      # @return [String] JSON text
      def json_text(content, format)
        return validate_json(content) if format == :json

        Canon::JsonParsing.generate(parse(content, :yaml))
      end

      # Validate JSON syntax; return the text unchanged.
      #
      # @param content [String] the JSON text
      # @return [String] the text
      # @raise [Yeptris::JSON::ParseError] on malformed JSON
      def validate_json(content)
        Canon::JsonParsing.parse(content)
        content
      end

      # Validate YAML syntax; return the text unchanged.
      #
      # @param content [String] the YAML text
      # @return [String] the text
      # @raise [Psych::SyntaxError] on malformed YAML
      def validate_yaml(content)
        Canon::YamlParsing.safe_load(content)
        content
      end

      # Enforce the configured file-size limit for a format before the
      # file is read.
      #
      # @param path [String] the file path
      # @param format [Symbol] the document format
      # @raise [Canon::SizeLimitExceededError] when the file is too large
      def check_size!(path, format)
        size = File.size(path)
        limit = max_file_size(format)
        return unless limit&.positive?
        return if size <= limit

        raise Canon::SizeLimitExceededError.new(:file_size, size, limit)
      end

      # The configured maximum file size for a format.
      #
      # @param format [Symbol] the document format
      # @return [Integer, nil] the byte limit
      def max_file_size(format)
        config = Canon::Config.instance
        case format
        when :xml
          config.xml.diff.max_file_size
        when :html, :html4, :html5
          config.html.diff.max_file_size
        when :json
          config.json.diff.max_file_size
        when :yaml
          config.yaml.diff.max_file_size
        end
      end
    end
  end
end
