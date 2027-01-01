# frozen_string_literal: true

require "zlib"

module Canon
  module Pdf
    # A PDF stream object: its dictionary and (eventually resolved) raw
    # data bytes, with FlateDecode decoding bounded by an output limit.
    class PdfStream
      FLATE_FILTERS = %w[FlateDecode Fl].freeze

      attr_reader :dict, :data_start, :length_ref
      attr_accessor :data

      def initialize(dict:, data:, data_start: nil, length_ref: nil)
        @dict = dict
        @data = data
        @data_start = data_start
        @length_ref = length_ref
      end

      # Decode the stream data (FlateDecode supported) with a hard
      # output byte limit.
      #
      # @param max_bytes [Integer] decoded size limit
      # @return [String] decoded binary bytes
      def decode(max_bytes)
        data = @data
        raise MalformedPdfError, "Unresolved PDF stream" if data.nil?

        result = data
        filters.each do |filter|
          unless FLATE_FILTERS.include?(filter)
            raise UnsupportedPdfError, "Unsupported PDF filter: #{filter}"
          end

          check_decode_params!
          result = result.empty? ? "".b : bounded_inflate(result, max_bytes)
        end
        if result.bytesize > max_bytes
          raise PdfSizeLimitError,
                "Decoded PDF stream exceeds #{max_bytes} bytes"
        end

        result
      end

      private

      def filters
        value = @dict["Filter"]
        return [] if value.nil?

        names = value.is_a?(Array) ? value : [value]
        names.map do |entry|
          unless entry.is_a?(Name)
            raise MalformedPdfError, "Malformed PDF stream filter"
          end

          entry.value
        end
      end

      def check_decode_params!
        params = @dict["DecodeParms"]
        return if params.nil?
        return if params.is_a?(Array) && params.all? { |p| check_params(p) }

        check_params(params)
      end

      def check_params(params)
        return true if params.nil?
        unless params.is_a?(Hash)
          raise MalformedPdfError, "Unsupported PDF DecodeParms"
        end

        predictor = params["Predictor"]
        return true if predictor.nil? || predictor == 1

        raise UnsupportedPdfError,
              "Unsupported PDF DecodeParms predictor: #{predictor}"
      end

      # Inflates zlib data in small chunks so a compression bomb is
      # rejected as soon as the output limit is exceeded.
      def bounded_inflate(data, limit)
        inflater = Zlib::Inflate.new(Zlib::MAX_WBITS)
        out = +"".b
        offset = 0
        while offset < data.bytesize
          chunk = data.byteslice(offset, 64)
          offset += chunk.bytesize
          out << inflater.inflate(chunk)
          if out.bytesize > limit
            raise PdfSizeLimitError,
                  "Decoded PDF stream exceeds #{limit} bytes"
          end
        end
        out << inflater.finish
        if out.bytesize > limit
          raise PdfSizeLimitError,
                "Decoded PDF stream exceeds #{limit} bytes"
        end

        out
      rescue Zlib::Error => e
        raise MalformedPdfError, "Invalid FlateDecode stream: #{e.message}"
      ensure
        inflater&.close unless inflater.nil? || inflater.closed?
      end
    end
  end
end
