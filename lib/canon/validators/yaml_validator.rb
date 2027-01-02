# frozen_string_literal: true

require "psych"
require "date"
require "time"

module Canon
  module Validators
    # Validator for YAML input
    #
    # Validates YAML input through the moxml YAML face (the
    # Psych-compatible schema).
    # Raises detailed ValidationError with position information
    # when malformed YAML is detected.
    class YamlValidator < BaseValidator
      # Validate YAML input
      #
      # @param input [String] The YAML string to validate
      # @raise [Canon::ValidationError] If YAML is malformed
      # @return [void]
      def self.validate!(input)
        return if input.nil?
        return if input.is_a?(Hash) || input.is_a?(Array) # Already parsed
        return if input.strip.empty?

        Canon::YamlParsing.safe_load(input, aliases: true)
      rescue Psych::SyntaxError => e
        raise validation_error(e, input: input)
      end

      # Build the ValidationError for an engine syntax error. Shared by
      # {validate!} and the multi-document stream lane
      # ({Canon::Multidoc::Yaml}), whose stream parser raises the same
      # engine error.
      #
      # @param error [Psych::SyntaxError] The engine syntax error
      # @param input [String, nil] The validated input, for context
      # @return [Canon::ValidationError]
      def self.validation_error(error, input: nil)
        location = extract_location(error)

        Canon::ValidationError.new(
          clean_error_message(error.message),
          format: :yaml,
          line: location[:line],
          column: location[:column],
          details: input ? extract_context(input, error) : nil,
        )
      end

      # Clean error message by removing file path details
      #
      # @param message [String] The raw error message
      # @return [String] Cleaned error message
      def self.clean_error_message(message)
        # Remove the file path, keep the main message, and drop the
        # engine-appended " at line N column M" tail: the position is
        # carried by the error's line/column fields (moxml YAML face
        # errors normalized through Psych::SyntaxError carry a second
        # zero position suffix on top of their own).
        message.gsub(/\(<unknown>\):\s*/, "").split("\n").first.strip
          .sub(/(?:\s+at line \d+[, ]+column \d+)+\z/, "")
      end

      # Extract context around the error
      #
      # @param input [String] The input YAML string
      # @param error [Psych::SyntaxError] The syntax error
      # @return [String, nil] Context snippet around the error
      def self.extract_context(input, error)
        return nil unless error.line

        lines = input.split("\n")
        line_idx = error.line - 1
        return nil if line_idx.negative? || line_idx >= lines.size

        # Get the problematic line
        problem_line = lines[line_idx]

        # Add column indicator if available
        if error.column
          indicator = "#{' ' * (error.column - 1)}^"
          "Line content: #{problem_line}\n#{indicator}"
        else
          "Line content: #{problem_line}"
        end
      end

      private_class_method :clean_error_message, :extract_context
    end
  end
end
