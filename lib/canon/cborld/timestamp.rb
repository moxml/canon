# frozen_string_literal: true

require "date"

module Canon
  module Cborld
    # ISO 8601 date and dateTime parsing/formatting for the XSD Date and
    # XSD DateTime codecs.
    #
    # The codecs compress a date or dateTime only when the original
    # string is exactly reproduced by the epoch-seconds representation
    # (an exact `YYYY-MM-DD` date at UTC midnight, or a UTC
    # `YYYY-MM-DDTHH:MM:SSZ` / `YYYY-MM-DDTHH:MM:SS.sssZ` dateTime).
    # Parsing is timezone-independent and rejects offset/pathological
    # inputs as non-compressible; formatting mirrors ECMAScript's
    # `Date.prototype.toISOString` (UTC, 4-digit years in 0000..9999,
    # fractional milliseconds to 3 digits).
    module Timestamp
      # Days between the Unix epoch (1970-01-01) and the Ruby Date epoch,
      # in the proleptic Gregorian calendar (ISO 8601 / ECMAScript Date
      # semantics, not Ruby's default Julian-to-Gregorian switch).
      UNIX_EPOCH = Date.new(1970, 1, 1, Date::GREGORIAN).freeze

      MS_PER_DAY = 86_400_000
      MS_PER_HOUR = 3_600_000
      MS_PER_MINUTE = 60_000
      MS_PER_SECOND = 1000

      # `YYYY-MM-DD`
      DATE_RE = /\A(\d{4})-(\d{2})-(\d{2})\z/

      # `YYYY-MM-DDTHH:MM[:SS[.fraction]]` followed by `Z` or `+HH:MM`/
      # `-HH:MM`
      DATETIME_RE =
        /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?(Z|[+-]\d{2}:\d{2})\z/

      module_function

      # Parses an ISO 8601 date (`YYYY-MM-DD`, UTC midnight) or dateTime
      # (`YYYY-MM-DDTHH:MM...` with `Z` or an explicit offset) to
      # milliseconds since the Unix epoch.
      #
      # @param value [String] the ISO 8601 string
      # @return [Integer, nil] milliseconds since 1970-01-01T00:00:00Z,
      #   or nil when the string is not a supported ISO 8601 date/dateTime
      def parse_milliseconds(value)
        return nil unless value.is_a?(String)

        if (match = DATE_RE.match(value))
          year = match[1].to_i
          month = match[2].to_i
          day = match[3].to_i
          unless Date.valid_date?(year, month, day, Date::GREGORIAN)
            return nil
          end

          return days_from_epoch(year, month, day) * MS_PER_DAY
        end

        match = DATETIME_RE.match(value)
        return nil unless match

        year = match[1].to_i
        month = match[2].to_i
        day = match[3].to_i
        hour = match[4].to_i
        minute = match[5].to_i
        second = match[6] ? match[6].to_i : 0
        fraction = match[7]
        zone = match[8]
        unless Date.valid_date?(year, month, day, Date::GREGORIAN)
          return nil
        end
        return nil if hour > 23 || minute > 59 || second > 59

        milliseconds =
          if fraction
            digits = fraction.length > 3 ? fraction[0, 3] : fraction.ljust(3, "0")
            digits.to_i
          else
            0
          end

        offset_seconds =
          if zone == "Z"
            0
          else
            sign = zone.start_with?("-") ? -1 : 1
            offset_hours = zone[1, 2].to_i
            offset_minutes = zone[4, 2].to_i
            return nil if offset_hours > 23 || offset_minutes > 59

            sign * ((offset_hours * 3600) + (offset_minutes * 60))
          end

        (days_from_epoch(year, month, day) * MS_PER_DAY) +
          (hour * MS_PER_SECOND * 3600) +
          (minute * MS_PER_SECOND * 60) +
          (second * MS_PER_SECOND) +
          milliseconds -
          (offset_seconds * 1000)
      end

      # Formats milliseconds since the Unix epoch as a UTC ISO 8601
      # dateTime with 3 fractional digits (ECMAScript `toISOString`).
      #
      # @param milliseconds [Integer] milliseconds since the Unix epoch
      # @return [String] e.g. `2027-03-01T09:00:00.000Z`
      def format_iso8601(milliseconds)
        days, remainder = milliseconds.divmod(MS_PER_DAY)
        date = UNIX_EPOCH + days
        hour, remainder = remainder.divmod(MS_PER_HOUR)
        minute, remainder = remainder.divmod(MS_PER_MINUTE)
        second, millis = remainder.divmod(MS_PER_SECOND)
        year = format_year(date.year)
        format(
          "%<year>s-%<month>02d-%<day>02dT%<hour>02d:%<minute>02d:" \
          "%<second>02d.%<millis>03dZ",
          year: year, month: date.month, day: date.day,
          hour: hour, minute: minute, second: second, millis: millis
        )
      end

      # Formats milliseconds since the Unix epoch as the UTC
      # `YYYY-MM-DD` date (the substring before `T` in the ISO string).
      #
      # @param milliseconds [Integer]
      # @return [String]
      def format_date(milliseconds)
        days = milliseconds.div(MS_PER_DAY)
        date = UNIX_EPOCH + days
        "#{format_year(date.year)}-#{format('%02d', date.month)}-" \
          "#{format('%02d', date.day)}"
      end

      # Formats a year as ECMAScript `toISOString` does: four zero-padded
      # digits in 0000..9999, otherwise a signed six-digit expanded year.
      #
      # @param year [Integer]
      # @return [String]
      def format_year(year)
        if year.between?(0, 9999)
          format("%04d", year)
        elsif year.negative?
          "-#{format('%06d', -year)}"
        else
          "+#{format('%06d', year)}"
        end
      end

      # Days from 1970-01-01 to the given proleptic Gregorian date.
      #
      # @api private
      def days_from_epoch(year, month, day)
        (Date.new(year, month, day, Date::GREGORIAN) - UNIX_EPOCH).to_i
      end
    end
  end
end
