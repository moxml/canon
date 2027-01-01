# frozen_string_literal: true

module Canon
  module Package
    module Xlsx
      # Resolved cell style from `xl/styles.xml` (`cellXfs`): number
      # format, font, fill, border and alignment attributes. The style
      # index is resolved by the parser; equality and `to_h` compare the
      # resolved attributes, so reordered identical styles do not differ.
      class Style
        # @return [Integer] the `numFmtId` attribute
        attr_reader :num_fmt_id

        # @return [Integer] the `fontId` attribute
        attr_reader :font_id

        # @return [Integer] the `fillId` attribute
        attr_reader :fill_id

        # @return [Integer] the `borderId` attribute
        attr_reader :border_id

        # @return [String, nil] the horizontal alignment
        attr_reader :horizontal

        # @return [String, nil] the vertical alignment
        attr_reader :vertical

        # @return [Boolean] the `wrapText` alignment flag
        attr_reader :wrap_text
        alias wrap_text? wrap_text

        def initialize(num_fmt_id: 0, font_id: 0, fill_id: 0, border_id: 0,
                       horizontal: nil, vertical: nil, wrap_text: false)
          @num_fmt_id = Integer(num_fmt_id)
          @font_id = Integer(font_id)
          @fill_id = Integer(fill_id)
          @border_id = Integer(border_id)
          @horizontal = horizontal.nil? ? nil : horizontal.to_s.freeze
          @vertical = vertical.nil? ? nil : vertical.to_s.freeze
          @wrap_text = wrap_text ? true : false
          freeze
        end

        # @return [Hash] plain value representation
        def to_h
          {
            num_fmt_id: @num_fmt_id,
            font_id: @font_id,
            fill_id: @fill_id,
            border_id: @border_id,
            horizontal: @horizontal,
            vertical: @vertical,
            wrap_text: @wrap_text,
          }
        end

        # @param other [Object] another value
        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(Style) && other.to_h == to_h
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, to_h].hash
        end

        # The default style (no explicit cell `s` attribute).
        DEFAULT = new.freeze
      end
    end
  end
end
