# frozen_string_literal: true

module Canon
  module Redline
    # Line-level diff with word-level marks on changed line pairs.
    #
    # Two documents are split into lines, aligned with a deterministic LCS
    # ({SequenceDiff}), and each changed hunk is paired row-by-row so a
    # one-line replacement becomes a +:change+ row carrying the word-level
    # marks between the old and the new line. Surplus old lines are
    # +:delete+ rows, surplus new lines are +:insert+ rows.
    #
    # The row list is the single source for both the unified redline view
    # and the side-by-side table: each row is one aligned table row, which
    # keeps table rows aligned across the two columns.
    #
    # @example
    #   diff = Canon::Redline::LineDiff.diff("a\nb\nc\n", "a\nB\nc\n")
    #   diff.rows.map(&:status) # => [:equal, :change, :equal]
    class LineDiff
      # DP cell budget for line alignment; larger documents fall back to
      # a coarse delete-all/insert-all script.
      MAX_DP_CELLS = 4_000_000

      # One aligned row of the line diff.
      #
      # +old_number+ and +new_number+ are 1-based line numbers, or nil when
      # the row has no line on that side. +marks+ is a {MarkSet} for
      # +:change+ rows and nil otherwise.
      class Row
        STATUSES = %i[equal delete insert change].freeze

        attr_reader :status, :old_number, :new_number, :old_text, :new_text,
                    :marks

        # @param status [Symbol] :equal, :delete, :insert, or :change
        # @param old_number [Integer, nil] 1-based before-side line number
        # @param new_number [Integer, nil] 1-based after-side line number
        # @param old_text [String, nil] before-side line text
        # @param new_text [String, nil] after-side line text
        # @param marks [MarkSet, nil] word-level marks for a :change row
        def initialize(status:, old_number: nil, new_number: nil,
                       old_text: nil, new_text: nil, marks: nil)
          unless STATUSES.include?(status)
            raise ArgumentError, "Unknown row status: #{status.inspect}"
          end

          @status = status
          @old_number = old_number
          @new_number = new_number
          @old_text = old_text
          @new_text = new_text
          @marks = marks
          freeze
        end

        # @return [Boolean] true when both sides are unchanged
        def equal?
          @status == :equal
        end

        # @return [Boolean] true when the line exists only before
        def delete?
          @status == :delete
        end

        # @return [Boolean] true when the line exists only after
        def insert?
          @status == :insert
        end

        # @return [Boolean] true when the row pairs a changed line
        def change?
          @status == :change
        end

        # @return [Boolean] true when the row carries a change
        def changed?
          !equal?
        end

        # @return [Boolean] true when there is no before-side line
        def empty_old?
          @old_text.nil?
        end

        # @return [Boolean] true when there is no after-side line
        def empty_new?
          @new_text.nil?
        end

        # @return [Hash] plain hash representation
        def to_h
          {
            status: @status,
            old_number: @old_number,
            new_number: @new_number,
            old_text: @old_text,
            new_text: @new_text,
            marks: @marks&.to_h,
          }
        end

        # @param other [Object] object to compare
        # @return [Boolean] true when every field is equal
        def ==(other)
          other.is_a?(Row) &&
            status == other.status &&
            old_number == other.old_number &&
            new_number == other.new_number &&
            old_text == other.old_text &&
            new_text == other.new_text &&
            marks == other.marks
        end
      end

      class << self
        # Compute the aligned line-diff rows for two documents.
        #
        # @param before [String, nil] the before document text
        # @param after [String, nil] the after document text
        # @return [Array<Row>] aligned rows in document order
        def rows(before, after)
          old_lines = split_lines(before)
          new_lines = split_lines(after)
          ops = SequenceDiff.edit_ops(old_lines, new_lines,
                                      max_cells: MAX_DP_CELLS)
          build_rows(ops)
        end

        # Split document text into display lines, normalizing CRLF/CR line
        # endings and dropping the trailing newline's empty line.
        #
        # @param text [String, nil] document text
        # @return [Array<String>] lines without line terminators
        def split_lines(text)
          normalized = text.to_s.gsub("\r\n", "\n").tr("\r", "\n")
          lines = normalized.split("\n", -1)
          lines.pop if lines.length > 1 && lines.last == ""
          lines
        end

        # Turn a line edit script into aligned rows.
        #
        # @param ops [Array<Array>] edit operations from SequenceDiff
        # @return [Array<Row>] aligned rows
        def build_rows(ops)
          rows = []
          old_number = 0
          new_number = 0
          index = 0

          while index < ops.length
            operation, line = ops[index]
            if operation == :equal
              old_number += 1
              new_number += 1
              rows << Row.new(status: :equal, old_number: old_number,
                              new_number: new_number, old_text: line,
                              new_text: line)
              index += 1
            else
              deletes, inserts, index = collect_hunk(ops, index)
              old_number, new_number = append_hunk_rows(
                rows, deletes, inserts, old_number, new_number
              )
            end
          end

          rows
        end

        private

        # Collect the consecutive delete/insert operations at +index+.
        #
        # @param ops [Array<Array>] edit operations
        # @param index [Integer] start index (a non-equal operation)
        # @return [Array] [deletes, inserts, next_index]
        def collect_hunk(ops, index)
          deletes = []
          inserts = []
          while index < ops.length && ops[index][0] != :equal
            operation, text = ops[index]
            if operation == :delete
              deletes << text
            else
              inserts << text
            end
            index += 1
          end
          [deletes, inserts, index]
        end

        # Append change-paired rows plus surplus deletes/inserts.
        #
        # @param rows [Array<Row>] accumulator
        # @param deletes [Array<String>] deleted lines
        # @param inserts [Array<String>] inserted lines
        # @param old_number [Integer] last old line number
        # @param new_number [Integer] last new line number
        # @return [Array<Integer>] updated [old_number, new_number]
        def append_hunk_rows(rows, deletes, inserts, old_number, new_number)
          pairs = [deletes.length, inserts.length].min
          pairs.times do |position|
            old_number += 1
            new_number += 1
            old_text = deletes[position]
            new_text = inserts[position]
            rows << Row.new(
              status: :change,
              old_number: old_number,
              new_number: new_number,
              old_text: old_text,
              new_text: new_text,
              marks: MarkSet.from(old_text, new_text),
            )
          end

          deletes.drop(pairs).each do |text|
            old_number += 1
            rows << Row.new(status: :delete, old_number: old_number,
                            new_number: nil, old_text: text, new_text: nil)
          end
          inserts.drop(pairs).each do |text|
            new_number += 1
            rows << Row.new(status: :insert, old_number: nil,
                            new_number: new_number, old_text: nil,
                            new_text: text)
          end

          [old_number, new_number]
        end
      end
    end
  end
end
