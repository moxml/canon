# frozen_string_literal: true

module Canon
  module Cbor
    # RFC 8949 Section 4.2.1 deterministic CBOR encoding.
    module Encoder
      class << self
        # Encodes +value+ in the RFC 8949 Section 4.2.1 core deterministic
        # encoding: shortest argument encoding, definite lengths only,
        # map keys sorted bytewise-lexicographically on their
        # deterministic encodings, and the shortest floating-point form
        # that preserves the value (NaN is the half-precision quiet NaN
        # `0xf9 7e00`).
        #
        # @param value [Value] the data model to encode
        # @return [String] the canonical bytes (ASCII-8BIT)
        # @raise [CborDuplicateKeyError] for a map with duplicate keys
        # @raise [CborEncodeError] for a reserved simple value (24..=31)
        # @raise [Canon::SizeLimitExceededError] for nesting past MAX_DEPTH
        def encode_deterministic(value)
          out = +"".b
          encode_into(value, out, 0)
          out
        end

        # Preferred floating-point serialization: the shortest of half,
        # single and double precision that preserves the value
        # bit-for-bit (so -0.0 stays negative); every NaN becomes the
        # canonical half-precision quiet NaN `0xf9 7e00`; infinities
        # become half-precision infinities.
        #
        # @param value [Float]
        # @return [String] the encoded bytes (ASCII-8BIT)
        def encode_float(value)
          return [0xf9, 0x7e, 0x00].pack("C3") if value.nan?

          half = f64_to_f16_bits(value)
          return [0xf9, half].pack("Cn") if same_double_bits?(f16_to_f64(half), value)

          single = [value].pack("g")
          if same_double_bits?(single.unpack1("g"), value)
            return [0xfa, single.unpack1("N")].pack("CN")
          end

          [0xfb, value].pack("CG")
        end

        # Widens IEEE 754 binary16 bits to an f64 exactly.
        #
        # @param bits [Integer] the 16-bit half-precision pattern
        # @return [Float]
        def f16_to_f64(bits)
          sign = (bits >> 15) << 63
          exponent = (bits >> 10) & 0x1f
          fraction = bits & 0x03ff
          widened = if exponent.zero?
                      if fraction.zero?
                        sign
                      else
                        # Subnormal half: normalize the fraction.
                        mantissa = fraction
                        exp = -14
                        while mantissa.nobits?(0x0400)
                          mantissa <<= 1
                          exp -= 1
                        end
                        mantissa &= 0x03ff
                        sign | ((exp + 1023) << 52) | (mantissa << 42)
                      end
                    elsif exponent == 0x1f
                      sign | (0x7ff << 52) | (fraction << 42)
                    else
                      sign | ((exponent + (1023 - 15)) << 52) | (fraction << 42)
                    end
          [widened].pack("Q>").unpack1("G")
        end

        private

        def encode_into(value, out, depth)
          case value
          when UnsignedValue
            encode_head(out, 0, value.argument)
          when NegativeValue
            encode_head(out, 1, value.argument)
          when BytesValue
            encode_head(out, 2, value.bytes.bytesize)
            out << value.bytes
          when TextValue
            encode_head(out, 3, value.text.bytesize)
            out << value.text.b
          when ArrayValue
            encode_array(value, out, depth)
          when MapValue
            encode_map(value, out, depth)
          when TagValue
            check_depth(depth)
            encode_head(out, 6, value.tag)
            encode_into(value.content, out, depth + 1)
          when BoolValue
            out << (value.value ? 0xf5 : 0xf4)
          when NullValue
            out << 0xf6
          when UndefinedValue
            out << 0xf7
          when SimpleValue
            encode_simple(value, out)
          when FloatValue
            out << encode_float(value.value)
          else
            raise CborEncodeError, "unsupported CBOR value #{value.class}"
          end
          out
        end

        def encode_array(value, out, depth)
          check_depth(depth)
          encode_head(out, 4, value.items.length)
          value.items.each { |item| encode_into(item, out, depth + 1) }
        end

        def encode_map(value, out, depth)
          check_depth(depth)
          pairs = value.entries.map do |key, item|
            key_bytes = +"".b
            encode_into(key, key_bytes, depth + 1)
            [key_bytes, key, item]
          end
          pairs.sort_by! { |key_bytes, _, _| key_bytes }
          pairs.each_cons(2) do |left, right|
            raise CborDuplicateKeyError, right[1].to_s if left[0] == right[0]
          end
          encode_head(out, 5, pairs.length)
          pairs.each do |key_bytes, _, item|
            out << key_bytes
            encode_into(item, out, depth + 1)
          end
        end

        def encode_simple(value, out)
          simple = value.value
          case simple
          when 0..19
            out << (0xe0 | simple)
          when 32..255
            out << 0xf8 << simple
          else
            raise CborEncodeError, "simple value #{simple} is reserved (24..=31)"
          end
        end

        def check_depth(depth)
          return if depth < MAX_DEPTH

          raise Canon::SizeLimitExceededError.new(:cbor_depth, depth + 1, MAX_DEPTH)
        end

        # Preferred serialization of an unsigned argument (RFC 8949
        # Section 4.2.1): 0..=23 in the initial byte, then uint8 / uint16
        # / uint32 / uint64 only when the value does not fit the shorter
        # form.
        def encode_head(out, major, argument)
          prefix = major << 5
          if argument < 24
            out << (prefix | argument)
          elsif argument <= 0xff
            out << (prefix | 24) << argument
          elsif argument <= 0xffff
            out << (prefix | 25) << [argument].pack("n")
          elsif argument <= 0xffff_ffff
            out << (prefix | 26) << [argument].pack("N")
          else
            out << (prefix | 27) << [argument].pack("Q>")
          end
        end

        def same_double_bits?(first, second)
          [first].pack("G") == [second].pack("G")
        end

        # Converts an f64 to IEEE 754 binary16 bits with round-to-nearest-even.
        # Exactness is decided by the caller through the round-trip
        # comparison against {f16_to_f64}.
        def f64_to_f16_bits(value)
          bits = [value].pack("G").unpack1("Q>")
          sign = ((bits >> 63) & 1) << 15
          exponent = (bits >> 52) & 0x7ff
          mantissa = bits & 0x000f_ffff_ffff_ffff

          if exponent == 0x7ff
            # Infinity or NaN.
            return sign | 0x7c00 if mantissa.zero?

            return sign | 0x7e00 | ((mantissa >> 42) & 0x03ff)
          end

          half_exponent = exponent - 1023 + 15
          # Overflow to infinity.
          return sign | 0x7c00 if half_exponent >= 0x1f

          if half_exponent <= 0
            # Underflow to zero (the sign is kept).
            return sign if half_exponent < -10

            # Subnormal half: shift the implicit-bit significand into place.
            full = mantissa | (1 << 52)
            shift = 42 + (1 - half_exponent)
            half = full >> shift
            remainder = full & ((1 << shift) - 1)
            round_bit = 1 << (shift - 1)
            half += 1 if remainder > round_bit || (remainder == round_bit && half.allbits?(1))
            return sign | half
          end

          half = (half_exponent << 10) | (mantissa >> 42)
          remainder = mantissa & ((1 << 42) - 1)
          round_bit = 1 << 41
          half += 1 if remainder > round_bit || (remainder == round_bit && half.allbits?(1))
          sign | half
        end
      end
    end
  end
end
