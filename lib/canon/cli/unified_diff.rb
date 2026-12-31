# frozen_string_literal: true

require "diff/lcs"
require "diff/lcs/hunk"

module Canon
  class Cli
    # Standard unified diff text (`---`/`+++` headers, `@@` hunks) between
    # two document renderings, for `canon diff --output-format unified`
    # (moxml/canon#453). Rides the diff-lcs hunk builder already used by
    # the by-line formatter.
    class UnifiedDiff
      DEFAULT_CONTEXT = 3

      # Render a unified diff for two texts.
      #
      # @param old_text [String] the first (old) rendering
      # @param new_text [String] the second (new) rendering
      # @param old_label [String] the `---` header label
      # @param new_label [String] the `+++` header label
      # @param context [Integer] context lines per hunk
      # @return [String] the unified diff, empty when the texts are
      #   identical line by line
      def self.render(old_text, new_text, old_label:, new_label:,
                      context: DEFAULT_CONTEXT)
        new(old_text, new_text, old_label: old_label, new_label: new_label,
                                context: context).render
      end

      def initialize(old_text, new_text, old_label:, new_label:,
                     context: DEFAULT_CONTEXT)
        @old_lines = old_text.to_s.lines
        @new_lines = new_text.to_s.lines
        @old_label = old_label
        @new_label = new_label
        @context = [Integer(context), 0].max
      end

      # @return [String] the unified diff text (empty when identical)
      def render
        pieces = ::Diff::LCS.diff(@old_lines, @new_lines)
        return "" if pieces.empty?

        hunks = build_hunks(pieces)
        return "" if hunks.empty?

        "--- #{@old_label}\n+++ #{@new_label}\n#{hunks}"
      end

      private

      # Merge overlapping hunks and render each as unified text.
      #
      # The final hunk is rendered with the `last` flag so a missing
      # trailing newline is marked with `\ No newline at end of file`
      # (diff-lcs only inspects the tails of the last hunk).
      def build_hunks(pieces)
        output = +""
        file_length_difference = 0
        previous = nil
        pieces.each do |piece|
          hunk = ::Diff::LCS::Hunk.new(
            @old_lines, @new_lines, piece, @context, file_length_difference
          )
          file_length_difference = hunk.file_length_difference
          if previous && merge_hunk?(hunk, previous)
            # previous folded into hunk
          elsif previous
            output << render_hunk(previous)
          end
          previous = hunk
        end
        output << render_hunk(previous, last: true) if previous
        output
      end

      def merge_hunk?(hunk, previous)
        @context.positive? && hunk.merge(previous)
      end

      def render_hunk(hunk, last: false)
        text = hunk.diff(:unified, last)
        text.end_with?("\n") ? text : "#{text}\n"
      end
    end
  end
end
