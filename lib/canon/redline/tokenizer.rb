# frozen_string_literal: true

module Canon
  module Redline
    # Splits text into lossless diff tokens.
    #
    # The token stream classifies text into three kinds:
    #
    # * word runs - sequences of `[[:word:]]` characters (letters, marks,
    #   digits, connector punctuation): "Hello", "café", "naïve";
    # * whitespace runs - sequences of `[[:space:]]`: " ", "\n  ";
    # * punctuation/symbol characters - one character each: ",", "!", "-".
    #
    # Scripts written without word separators (Han, Hiragana, Katakana,
    # Thai, Lao, Khmer, Myanmar, Tibetan) are split one character per token
    # so a change inside a run marks only the changed character.
    #
    # Concatenating every token reproduces the input exactly.
    #
    # @example
    #   Canon::Redline::Tokenizer.tokenize("Hello, world!")
    #   # => ["Hello", ",", " ", "world", "!"]
    module Tokenizer
      # Alternation order matters: whitespace and word runs are matched
      # before the single-character fallback.
      TOKEN_PATTERN = /[[:space:]]+|[[:word:]]+|./m

      # Scripts without word separators: one character per token.
      UNSEGMENTED_SCRIPT =
        /[\p{Han}\p{Hiragana}\p{Katakana}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}\p{Tibetan}]/

      module_function

      # Tokenize text for word-level diffing.
      #
      # @param text [String, nil] text to tokenize
      # @return [Array<String>] tokens whose concatenation equals +text.to_s+
      def tokenize(text)
        source = text.to_s
        return [] if source.empty?

        tokens = []
        source.scan(TOKEN_PATTERN) do |token|
          if token.match?(UNSEGMENTED_SCRIPT)
            append_unsegmented(tokens, token)
          else
            tokens << token
          end
        end
        tokens
      end

      # Classify a token.
      #
      # @param token [String] a token returned by {tokenize}
      # @return [Symbol] :word, :space, or :punct
      def kind(token)
        return :space if token.match?(/\A[[:space:]]+\z/)
        return :word if token.match?(/\A[[:word:]]+\z/)

        :punct
      end

      # Split a word run containing unsegmented-script characters into
      # single-character tokens for those scripts while keeping other
      # characters in runs.
      #
      # @param tokens [Array<String>] accumulator
      # @param run [String] a word-run token
      # @return [Array<String>] the accumulator
      def append_unsegmented(tokens, run)
        buffer = +""
        run.each_char do |char|
          if char.match?(UNSEGMENTED_SCRIPT)
            tokens << buffer unless buffer.empty?
            buffer = +""
            tokens << char
          else
            buffer << char
          end
        end
        tokens << buffer unless buffer.empty?
        tokens
      end
    end
  end
end
