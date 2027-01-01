# frozen_string_literal: true

module Canon
  module Cborld
    module Codecs
      # The XSD DateTime Codec
      # (`http://www.w3.org/2001/XMLSchema#dateTime`): encodes
      # second-precision UTC dateTimes as seconds since the Unix epoch
      # and millisecond-precision ones as `[seconds, milliseconds]`,
      # only when the original string round-trips exactly.
      module XsdDateTime
        module_function

        # Encode XSD DateTime algorithm.
        #
        # @param state [State]
        # @param term_info [Hash]
        # @param value [Object]
        # @return [Integer, Array, Symbol] seconds, `[seconds,
        #   milliseconds]`, or {Cborld::NO_VALUE}
        def encode(_state, _term_info, value)
          return Cborld::NO_VALUE unless value.is_a?(String)
          return Cborld::NO_VALUE unless value.include?("T")

          parsed = Timestamp.parse_milliseconds(value)
          return Cborld::NO_VALUE if parsed.nil?

          seconds = parsed.div(1000)
          dot = value.index(".")
          if dot.nil?
            expected = Timestamp.format_iso8601(seconds * 1000)
              .sub(".000Z", "Z")
            return Cborld::NO_VALUE unless value == expected

            return seconds
          end

          milliseconds = value[(dot + 1)..].to_i
          expected = Timestamp.format_iso8601((seconds * 1000) + milliseconds)
          return Cborld::NO_VALUE unless value == expected

          [seconds, milliseconds]
        end

        # Create XSD DateTime Decoder + Decode XSD DateTime algorithms.
        #
        # @param state [State]
        # @param term_info [Hash]
        # @param value [Object]
        # @return [String, Symbol] the ISO dateTime, or
        #   {Cborld::NO_VALUE}
        def decode(_state, _term_info, value)
          if ValueCodec.integer_value?(value)
            return Timestamp.format_iso8601(value.to_i * 1000).sub(".000Z", "Z")
          end

          if value.is_a?(Array) && value.length == 2 &&
              ValueCodec.integer_value?(value[0]) &&
              ValueCodec.integer_value?(value[1])
            instant = (value[0].to_i * 1000) + value[1].to_i
            return Timestamp.format_iso8601(instant)
          end

          Cborld::NO_VALUE
        end
      end
    end
  end
end
