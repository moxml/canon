# frozen_string_literal: true

module Canon
  module Validators
    # Validator for JSON input
    #
    # Validates JSON input using the moxml JSON face.
    # Raises detailed ValidationError with position information
    # when malformed JSON is detected.
    class JsonValidator < BaseValidator
      # Validate JSON input
      #
      # @param input [String] The JSON string to validate
      # @raise [Canon::ValidationError] If JSON is malformed
      # @return [void]
      def self.validate!(input)
        return if input.nil?
        return if input.is_a?(Hash) || input.is_a?(Array) # Already parsed
        # The malformed-bytes corpus (JSONTestSuite n_*) carries
        # invalid UTF-8: strip/compare would raise
        # Encoding::CompatibilityError instead of a validation error
        unless input.valid_encoding?
          raise Canon::ValidationError.new(
            "invalid byte sequence in #{input.encoding}",
            format: :json,
          )
        end
        return if input.strip.empty?

        Canon::JsonParsing.parse(input)
      rescue Moxml::FormatParseError => e
        # The moxml face carries the 1-based line and column when the
        # engine reports a position; fall back to parsing the message.
        position = extract_position(e, input)

        raise Canon::ValidationError.new(
          clean_error_message(e.message),
          format: :json,
          line: position[:line],
          column: position[:column],
          details: extract_context(input, position),
        )
      end

      # Extract line and column from the moxml parse error.
      #
      # The engine reports a byte offset ("... at byte N") or line and
      # column; the moxml error also exposes structured line/column
      # attributes, which win when present.
      #
      # @param error [Moxml::FormatParseError] The parse error
      # @param input [String, nil] The input JSON string
      # @return [Hash] Hash with :line and :column keys
      def self.extract_position(error, input = nil)
        line = error.line
        column = error.column
        return { line: line, column: column } if line.is_a?(Integer) && column.is_a?(Integer)

        message = error.message.to_s
        line = nil
        column = nil

        if (match = /at byte (\d+)/i.match(message))
          offset = match[1].to_i
          if input.is_a?(String) && input.valid_encoding?
            prefix = input.byteslice(0, offset).to_s
            line = prefix.count("\n") + 1
            column = prefix.rpartition("\n").last.to_s.length + 1
          end
        elsif message =~ /at line (\d+), column (\d+)/i
          line = ::Regexp.last_match(1).to_i
          column = ::Regexp.last_match(2).to_i
        elsif /at character offset (\d+)/i.match?(message)
          # For character offset, we can't easily determine line/column
          # without parsing the input
        end

        { line: line, column: column }
      end

      # Clean error message by removing technical details
      #
      # @param message [String] The raw message
      # @return [String] Cleaned message
      def self.clean_error_message(message)
        # The moxml face appends position and hint lines after the
        # engine diagnostic; keep the diagnostic line only.
        first = message.to_s.lines.first.to_s
        first.split(" at ").first.strip
      end

      # Extract context around the error position
      #
      # @param input [String] The input JSON string
      # @param position [Hash] Position hash with :line key
      # @return [String, nil] Context snippet around the error
      def self.extract_context(input, position)
        return nil unless position[:line]

        lines = input.split("\n")
        line_idx = position[:line] - 1
        return nil if line_idx.negative? || line_idx >= lines.size

        # Get the problematic line and surrounding lines
        start_idx = [0, line_idx - 1].max
        end_idx = [lines.size - 1, line_idx + 1].min

        context_lines = lines[start_idx..end_idx]
        "Near: #{context_lines.join(' ')}"
      end

      private_class_method :extract_position, :clean_error_message,
                           :extract_context
    end
  end
end
