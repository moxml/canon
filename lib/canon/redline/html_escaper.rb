# frozen_string_literal: true

module Canon
  module Redline
    # HTML escaping for untrusted document content.
    #
    # Every document-derived string that reaches the report (element text,
    # attribute values, paths, reasons, titles) passes through {escape}
    # (or its alias {escape_attribute}). The five HTML metacharacters are
    # always escaped, so document content can never open a tag, close an
    # attribute, or start a script. Invalid UTF-8 bytes and disallowed
    # control characters are replaced with U+FFFD so the report is always
    # valid UTF-8 HTML.
    module HtmlEscaper
      ESCAPE_MAP = {
        "&" => "&amp;",
        "<" => "&lt;",
        ">" => "&gt;",
        '"' => "&quot;",
        "'" => "&#39;",
      }.freeze

      ESCAPE_PATTERN = /[&<>"']/

      # Control characters that are not legal in HTML text: C0 controls
      # except tab (U+0009), line feed (U+000A), carriage return (U+000D),
      # plus DEL (U+007F).
      INVALID_CONTROL_PATTERN =
        /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/

      REPLACEMENT = "\uFFFD"

      module_function

      # Escape a value for HTML text or attribute content.
      #
      # @param value [Object] value to escape (converted with +to_s+)
      # @return [String] escaped, valid UTF-8 text
      def escape(value)
        text = normalize_encoding(value.to_s)
        text = text.gsub(INVALID_CONTROL_PATTERN, REPLACEMENT)
        text.gsub(ESCAPE_PATTERN) { |char| ESCAPE_MAP[char] }
      end

      # Escape a value for use inside a double-quoted HTML attribute.
      # Identical to {escape} because all five metacharacters (including
      # both quote characters) are always escaped.
      #
      # @param value [Object] value to escape
      # @return [String] escaped text safe in an attribute value
      def escape_attribute(value)
        escape(value)
      end

      # Coerce text to valid UTF-8, replacing invalid bytes.
      #
      # @param text [String] source string
      # @return [String] valid UTF-8 string
      def normalize_encoding(text)
        utf8 = if text.encoding == Encoding::UTF_8
                 text
               elsif [Encoding::ASCII_8BIT,
                      Encoding::US_ASCII].include?(text.encoding)
                 text.dup.force_encoding(Encoding::UTF_8)
               else
                 text.encode(Encoding::UTF_8,
                             invalid: :replace, undef: :replace,
                             replace: REPLACEMENT)
               end
        utf8.valid_encoding? ? utf8 : utf8.scrub(REPLACEMENT)
      end
    end
  end
end
