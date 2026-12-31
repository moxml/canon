# frozen_string_literal: true

module Canon
  module Redline
    # Word/token-level diff between two text strings.
    #
    # Both sides are tokenized into words, whitespace runs, and punctuation
    # characters ({Tokenizer}); the token sequences are aligned with a
    # deterministic LCS ({SequenceDiff}); adjacent operations of the same
    # kind are coalesced into {Segment} runs.
    #
    # The result is a change-marked edit script suitable for inline
    # +<ins>+/+<del>+ rendering: +:equal+ segments are unchanged text,
    # +:delete+ segments exist only in the before string, and +:insert+
    # segments exist only in the after string.
    #
    # @example
    #   Canon::Redline::WordDiff.diff("Hello world", "Hello brave world")
    #   # => [#<Segment equal "Hello ">, #<Segment insert "brave ">,
    #   #     #<Segment equal "world">]
    class WordDiff
      class << self
        # Compute the word-level edit script between two strings.
        #
        # @param before [String, nil] the before text
        # @param after [String, nil] the after text
        # @return [Array<Segment>] coalesced change segments
        def diff(before, after)
          before_tokens = Tokenizer.tokenize(before)
          after_tokens = Tokenizer.tokenize(after)
          ops = SequenceDiff.edit_ops(before_tokens, after_tokens)
          coalesce(ops)
        end

        # Compute the change marks between two strings.
        #
        # @param before [String, nil] the before text
        # @param after [String, nil] the after text
        # @return [MarkSet] the change marks
        def marks(before, after)
          MarkSet.from(before, after)
        end

        # Coalesce adjacent edit operations of the same kind into segments.
        #
        # @param ops [Array<Array>] +[:equal|:delete|:insert, token]+ entries
        # @return [Array<Segment>] coalesced segments
        def coalesce(ops)
          segments = []
          ops.each do |operation, text|
            last = segments.last
            if last && last.operation == operation
              segments[-1] = Segment.new(operation: operation,
                                         text: last.text + text)
            else
              segments << Segment.new(operation: operation, text: text)
            end
          end
          segments
        end
      end
    end
  end
end
