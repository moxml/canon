# frozen_string_literal: true

module Canon
  module Toml
    # The canonical TOML emitter: writes a parsed TOML value tree (Hash
    # tables, Arrays, and the TOML scalars) in canon's canonical TOML
    # form. The rules are shared verbatim with canon-rs
    # (`src/toml/emitter.rs`) and specified in
    # `docs/_references/toml-canonical-form.adoc`.
    #
    # * Every table's keys sort in Unicode code point order.
    # * A table-valued member is a `[dotted.path]` section (an empty
    #   table included); a non-empty array whose every element is a
    #   table is an `[[array-of-tables]]` section; every other member is
    #   a `key = value` line. Tables inside arrays and inline tables are
    #   written inline (`{k = v}`), keys sorted.
    # * Sections are separated by one blank line; the document ends with
    #   exactly one newline; an empty document is empty.
    # * Keys are bare when they match `[A-Za-z0-9_-]+`, otherwise basic
    #   strings.
    # * Strings are basic strings with canonical escapes (`\b \t \n \f
    #   \r \" \\`, other C0 controls and U+007F as uppercase `\uXXXX`).
    # * Integers are decimal; floats are ECMAScript `Number::toString`
    #   (the RFC 8785 form) with `.0` appended when the result has no
    #   fraction or exponent; `nan`, `inf`, `-inf` for non-finite values;
    #   `-0.0` normalizes to `0.0`.
    # * Date-times use the `Canon::Toml::Datetime#to_s` spelling.
    module Emitter
      module_function

      # Canonical TOML text of a parsed document tree.
      #
      # @param tree [Hash] the root table
      # @return [String] canonical TOML (empty string for the empty table)
      # @raise [Canon::TomlError] when the root is not a table
      def emit(tree)
        unless tree.is_a?(Hash)
          raise TomlError, "a TOML document root must be a table, got #{tree.class}"
        end

        out = +""
        emit_table_body(tree, [], out)
        out
      end

      # Canonical spelling of a single TOML value (the `key = value`
      # right-hand side; tables and arrays are written inline with
      # sorted keys).
      #
      # @param value [Object] a TOML value
      # @return [String]
      def value_text(value)
        out = +""
        emit_value(value, out)
        out
      end

      # Emits a table's own key/value lines (sorted), then its sections
      # (sorted).
      def emit_table_body(entries, path, out)
        values = []
        sections = []
        entries.each do |key, value|
          if value.is_a?(Hash) || array_of_tables?(value)
            sections << [key, value]
          else
            values << [key, value]
          end
        end
        values.sort_by! { |key, _| key }
        values.each do |key, value|
          out << encode_key(key) << " = "
          emit_value(value, out)
          out << "\n"
        end
        sections.sort_by! { |key, _| key }
        sections.each do |key, value|
          child_path = path + [key]
          if value.is_a?(Hash)
            emit_header(child_path, false, out)
            emit_table_body(value, child_path, out)
          else
            value.each do |element|
              emit_header(child_path, true, out)
              emit_table_body(element, child_path, out)
            end
          end
        end
      end

      # A non-empty array whose elements are all tables.
      def array_of_tables?(value)
        value.is_a?(Array) && !value.empty? && value.all?(Hash)
      end

      # `[path]` or `[[path]]`, preceded by a blank line unless the
      # output is still empty.
      def emit_header(path, array, out)
        out << "\n" unless out.empty?
        out << (array ? "[[" : "[")
        out << path.map { |key| encode_key(key) }.join(".")
        out << (array ? "]]" : "]")
        out << "\n"
      end

      def emit_value(value, out)
        case value
        when Hash
          out << "{"
          value.keys.sort.each_with_index do |key, index|
            out << ", " if index.positive?
            out << encode_key(key) << " = "
            emit_value(value[key], out)
          end
          out << "}"
        when Array
          out << "["
          value.each_with_index do |item, index|
            out << ", " if index.positive?
            emit_value(item, out)
          end
          out << "]"
        when String
          emit_string(value, out)
        when Integer
          unless value.between?(-9_223_372_036_854_775_808, 9_223_372_036_854_775_807)
            raise TomlError, "TOML integers are 64-bit; #{value} is out of range"
          end

          out << value.to_s
        when Float
          out << canonical_float(value)
        when Datetime
          out << value.to_s
        when true
          out << "true"
        when false
          out << "false"
        when nil
          raise TomlError, "TOML has no null value"
        else
          raise TomlError, "unsupported TOML value: #{value.inspect}"
        end
      end

      # Bare key when it matches `[A-Za-z0-9_-]+`, otherwise a basic
      # string.
      def encode_key(key)
        unless key.is_a?(String)
          raise TomlError, "TOML table keys must be strings, got #{key.class}"
        end
        return key.dup if key.match?(/\A[A-Za-z0-9_-]+\z/)

        out = +""
        emit_string(key, out)
        out
      end

      # Basic-string spelling with canon's canonical escapes.
      def emit_string(text, out)
        out << '"'
        text.each_char do |char|
          case char
          when '"' then out << '\\"'
          when "\\" then out << "\\\\"
          when "\b" then out << "\\b"
          when "\t" then out << "\\t"
          when "\n" then out << "\\n"
          when "\f" then out << "\\f"
          when "\r" then out << "\\r"
          else
            code = char.ord
            out << (code < 0x20 || code == 0x7f ? format("\\u%04X", code) : char)
          end
        end
        out << '"'
      end

      # Canonical float spelling: `nan`, `inf`, `-inf`; finite values
      # use ECMAScript `Number::toString` (the RFC 8785 JCS rule, so the
      # Ruby and Rust runtimes share one float law) with `.0` appended
      # when the spelling has neither a fraction nor an exponent.
      def canonical_float(value)
        return "nan" if value.nan?

        if value.infinite?
          return value.negative? ? "-inf" : "inf"
        end

        text = Canon::Json::JCS.es6_number(value)
        return text if text.include?(".") || text.include?("e") || text.include?("E")

        "#{text}.0"
      end
    end
  end
end
