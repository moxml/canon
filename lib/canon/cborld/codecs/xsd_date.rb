# frozen_string_literal: true

module Canon
  module Cborld
    module Codecs
      # The XSD Date Codec (`http://www.w3.org/2001/XMLSchema#date`):
      # encodes a date at UTC midnight as seconds since the Unix epoch
      # when the original string round-trips exactly.
      module XsdDate
        module_function

        # Encode XSD Date algorithm.
        #
        # @param state [State]
        # @param term_info [Hash]
        # @param value [Object]
        # @return [Integer, Symbol] seconds since the Unix epoch, or
        #   {Cborld::NO_VALUE} when the value is not losslessly
        #   compressible
        def encode(_state, _term_info, value)
          return Cborld::NO_VALUE unless value.is_a?(String)
          return Cborld::NO_VALUE if value.include?("T")

          parsed = Timestamp.parse_milliseconds(value)
          return Cborld::NO_VALUE if parsed.nil?

          seconds = parsed.div(1000)
          expected = Timestamp.format_date(seconds * 1000)
          return Cborld::NO_VALUE unless value == expected

          seconds
        end

        # Create XSD Date Decoder + Decode XSD Date algorithms.
        #
        # @param state [State]
        # @param term_info [Hash]
        # @param value [Object]
        # @return [String, Symbol] the ISO date, or {Cborld::NO_VALUE}
        def decode(_state, _term_info, value)
          return Cborld::NO_VALUE unless ValueCodec.integer_value?(value)

          Timestamp.format_date(value.to_i * 1000)
        end
      end
    end
  end
end
