# frozen_string_literal: true

module Canon
  module Toml
    # A TOML date, time or date-time value (TOML 1.1 Section "Date and
    # time (as defined in RFC 3339)").
    #
    # The four TOML shapes are distinct kinds:
    #
    # * `:offset` — offset date-time (`1979-05-27T07:32:00Z`,
    #   `1979-05-27T07:32:00.5+05:30`), carrying `offset_seconds`.
    # * `:local` — local date-time (`1979-05-27T07:32:00`), no offset.
    # * `:date` — local date (`1979-05-27`).
    # * `:time` — local time (`07:32:00`, `07:32:00.5`).
    #
    # `to_s` is the canonical TOML spelling: uppercase `T` separator,
    # always-present seconds, the fractional second trimmed of trailing
    # zeros (omitted when zero), and `Z` for a zero offset (otherwise
    # `+HH:MM` / `-HH:MM`). Equality is structural over the kind and
    # fields, so `+00:00` and `Z` compare equal.
    class Datetime
      # @return [Symbol] :offset, :local, :date or :time
      attr_reader :kind

      # @return [Integer] year (`:offset`, `:local`, `:date`)
      attr_reader :year

      # @return [Integer] month 1..12 (`:offset`, `:local`, `:date`)
      attr_reader :month

      # @return [Integer] day 1..31 (`:offset`, `:local`, `:date`)
      attr_reader :day

      # @return [Integer] hour 0..23 (`:offset`, `:local`, `:time`)
      attr_reader :hour

      # @return [Integer] minute 0..59 (`:offset`, `:local`, `:time`)
      attr_reader :minute

      # @return [Integer] second 0..60 (`:offset`, `:local`, `:time`)
      attr_reader :second

      # @return [Integer] fractional second in nanoseconds 0..999_999_999
      attr_reader :nanosecond

      # @return [Integer] UTC offset in seconds (`:offset` only; 0 otherwise)
      attr_reader :offset_seconds

      # @param kind [Symbol] :offset, :local, :date or :time
      # @param year [Integer] year
      # @param month [Integer] month 1..12
      # @param day [Integer] day 1..31
      # @param hour [Integer] hour 0..23
      # @param minute [Integer] minute 0..59
      # @param second [Integer] second 0..60
      # @param nanosecond [Integer] fractional second in nanoseconds
      # @param offset_seconds [Integer] UTC offset in seconds
      def initialize(kind:, year: 0, month: 0, day: 0, hour: 0, minute: 0,
                     second: 0, nanosecond: 0, offset_seconds: 0)
        @kind = kind
        @year = year
        @month = month
        @day = day
        @hour = hour
        @minute = minute
        @second = second
        @nanosecond = nanosecond
        @offset_seconds = kind == :offset ? offset_seconds : 0
        freeze
      end

      # @param other [Object] another value
      # @return [Boolean] structural equality (kind and fields)
      def ==(other)
        other.is_a?(Datetime) &&
          other.kind == @kind &&
          other.year == @year &&
          other.month == @month &&
          other.day == @day &&
          other.hour == @hour &&
          other.minute == @minute &&
          other.second == @second &&
          other.nanosecond == @nanosecond &&
          other.offset_seconds == @offset_seconds
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, @kind, @year, @month, @day, @hour, @minute, @second,
         @nanosecond, @offset_seconds].hash
      end

      # The canonical TOML spelling of this date-time value.
      #
      # @return [String]
      def to_s
        prefix = +""
        case @kind
        when :date
          return format("%<year>04d-%<month>02d-%<day>02d",
                        year: @year, month: @month, day: @day)
        when :time
          prefix = format("%<hour>02d:%<minute>02d:%<second>02d",
                          hour: @hour, minute: @minute, second: @second)
        when :local, :offset
          prefix = format("%<year>04d-%<month>02d-%<day>02d" \
                          "T%<hour>02d:%<minute>02d:%<second>02d",
                          year: @year, month: @month, day: @day,
                          hour: @hour, minute: @minute, second: @second)
        else
          raise TomlError, "unknown TOML datetime kind: #{@kind.inspect}"
        end
        out = prefix + fraction
        out << offset_text if @kind == :offset
        out
      end

      # @return [String] canonical TOML inspection
      def inspect
        "#<Canon::Toml::Datetime #{self}>"
      end

      private

      # Fractional-second suffix with trailing zeros stripped, empty
      # when the nanosecond field is zero.
      def fraction
        return "" if @nanosecond.zero?

        ".#{format('%09d', @nanosecond).sub(/0+\z/, '')}"
      end

      # `Z` for a zero offset, otherwise `+HH:MM` / `-HH:MM`.
      def offset_text
        return "Z" if @offset_seconds.zero?

        sign = @offset_seconds.negative? ? "-" : "+"
        magnitude = @offset_seconds.abs
        format("%<sign>s%<hours>02d:%<minutes>02d",
               sign: sign, hours: magnitude / 3600,
               minutes: (magnitude % 3600) / 60)
      end
    end
  end
end
