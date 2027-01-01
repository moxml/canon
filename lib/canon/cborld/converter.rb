# frozen_string_literal: true

module Canon
  module Cborld
    # The generic conversion algorithms: Convert Document, General
    # Conversion and Convert Value. Strategy-specific behavior is
    # supplied by {Compressor} (JSON-LD => CBOR-LD) or {Decompressor}
    # (CBOR-LD => JSON-LD), selected by `state.strategy`.
    class Converter
      # @param state [State] the initialized conversion state
      def initialize(state)
        @state = state
        @strategy =
          if state.strategy == :compression
            Compressor.new(state)
          else
            Decompressor.new(state)
          end
      end

      # Convert Document Algorithm: converts a map, or an array of maps,
      # to the output document(s) using the initial active context.
      #
      # @param input_documents [Hash, Array<Hash>]
      # @return [Hash, Array<Hash>]
      def convert_document(input_documents)
        is_array = input_documents.is_a?(Array)
        inputs = is_array ? input_documents : [input_documents]
        outputs = inputs.map do |input|
          unless input.is_a?(Hash)
            raise CborLdMalformedPayloadError.new(
              "CBOR-LD document entries must be maps, got #{input.class}",
              code: "ERR_INVALID_PAYLOAD_STRUCTURE",
            )
          end
          general_conversion(input, {}, @state.initial_active_context, 0)[:output]
        end
        is_array ? outputs : outputs.first
      end

      private

      # General Conversion Algorithm.
      def general_conversion(input, output, active_context, depth)
        check_depth(depth)

        context_result =
          @strategy.convert_contexts(active_context, input, output)
        active_context = context_result[:active_context]
        output = context_result[:output]

        object_types = @strategy.object_types(active_context, input)
        active_context =
          active_context.apply_type_scoped_contexts(@state, object_types)

        term_entries = @strategy.input_entries(active_context, input)
        term_entries.each do |term_info, value|
          term = term_info[:term]
          value_active_context =
            active_context.apply_property_scoped_contexts(@state, term)
          plural = term_info[:plural]
          term_type = term_info[:def]["@type"]
          values = plural ? value : [value]

          outputs = values.map do |unconverted_value|
            convert_value(unconverted_value, value_active_context, term_info,
                          term_type, depth + 1)
          end

          output_values = plural ? outputs : outputs.first
          key =
            if @state.strategy == :compression
              term_info[:term_id]
            else
              term_info[:term]
            end
          output[key] = output_values
        end

        { state: @state, output: output }
      end

      # Convert Value Algorithm.
      def convert_value(value, active_context, term_info, term_type, depth)
        return nil if value.nil?

        output = @strategy.convert_value(term_info, term_type, value)
        return output unless output == NO_CONVERSION

        if value.is_a?(Array)
          check_depth(depth)
          return value.map do |element|
            convert_value(element, active_context, term_info, term_type,
                          depth + 1)
          end
        end

        converted = {}
        general_conversion(value, converted, active_context, depth)[:output]
      end

      def check_depth(depth)
        return if depth < Cborld::MAX_DEPTH

        raise Canon::SizeLimitExceededError.new(
          :cborld_depth, depth + 1, Cborld::MAX_DEPTH
        )
      end
    end
  end
end
