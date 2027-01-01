# frozen_string_literal: true

module Canon
  class Policy
    # Built-in typed value comparators for the policy layer.
    module Comparator
      module_function

      # Exact equality comparator.
      def string
        lambda do |before, after, **_options|
          before == after
        end
      end

      # Exact decimal comparator with an optional non-negative
      # tolerance. Numeric strings are parsed as exact Rationals (no
      # binary floating point); values that are not decimal numbers fall
      # back to raw equality.
      def decimal
        lambda do |before, after, tolerance: nil, **_options|
          limit = Comparator.normalize_tolerance(tolerance)
          return before == after if before.nil? || after.nil?

          left = Comparator.parse_decimal(before)
          right = Comparator.parse_decimal(after)
          return before == after if left.nil? || right.nil?
          return left == right if limit.nil?

          (left - right).abs <= limit
        end
      end

      # Parses a decimal value to an exact Rational, or returns nil when
      # the value is not a decimal number.
      def parse_decimal(value)
        text = value.to_s.strip
        return nil if text.empty?

        Rational(text)
      rescue ArgumentError, TypeError, ZeroDivisionError
        nil
      end

      # Normalizes a tolerance to a non-negative exact Rational, or nil
      # when no tolerance was given.
      def normalize_tolerance(tolerance)
        return nil if tolerance.nil?

        value = tolerance.is_a?(Rational) ? tolerance : Rational(tolerance.to_s)
        if value.negative?
          raise InvalidToleranceError, "Tolerance must be non-negative"
        end

        value
      rescue ArgumentError, TypeError, ZeroDivisionError
        raise InvalidToleranceError, "Invalid tolerance: #{tolerance.inspect}"
      end

      # Renders an exact decimal Rational as a plain decimal string.
      def decimal_string(value)
        value = Rational(value)
        return value.numerator.to_s if value.denominator == 1

        scale = 0
        power = 1
        while scale <= 30
          scaled = value * power
          if scaled.denominator == 1
            return format_scaled(scaled.to_i, scale)
          end

          power *= 10
          scale += 1
        end
        value.to_s
      end

      def format_scaled(integer, scale)
        sign = integer.negative? ? "-" : ""
        digits = integer.abs.to_s
        if digits.length <= scale
          digits = ("0" * (scale - digits.length + 1)) + digits
        end
        split = digits.length - scale
        fractional = digits[split..].sub(/0+\z/, "")
        fractional = "0" if fractional.empty?
        "#{sign}#{digits[0...split]}.#{fractional}"
      end
    end
  end
end
