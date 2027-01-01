# frozen_string_literal: true

module Canon
  module Cborld
    # The "compression" strategy algorithms: Convert Contexts for
    # Compression, Get Object Types for Compression, Get Input Entries for
    # Compression and Convert Value for Compression.
    class Compressor
      # @param state [State]
      def initialize(state)
        @state = state
      end

      # Convert Contexts for Compression Algorithm.
      def convert_contexts(active_context, input, output)
        active_context = active_context.apply_embedded_contexts(@state, input)
        unless input.key?("@context")
          return { active_context: active_context, output: output }
        end

        context = input["@context"]
        is_array = context.is_a?(Array)
        contexts = is_array ? context : [context]
        encoded_contexts = contexts.map do |context_value|
          encoded = Codecs::Context.encode(@state.type_table, context_value)
          encoded == NO_VALUE ? context_value : encoded
        end

        id =
          if !@state.semantic_compression
            "@context"
          elsif is_array
            Cborld::KEYWORDS_TABLE["@context"] + 1
          else
            Cborld::KEYWORDS_TABLE["@context"]
          end
        output[id] = is_array ? encoded_contexts : encoded_contexts.first

        { active_context: active_context, output: output }
      end

      # Get Object Types for Compression Algorithm.
      def object_types(active_context, input)
        types = []
        active_context.type_terms.each do |term|
          next unless input.key?(term)

          value = input[term]
          if value.is_a?(Array)
            value.each { |type| types << type }
          else
            types << value
          end
        end
        types
      end

      # Get Input Entries for Compression Algorithm.
      def input_entries(active_context, input)
        entries = []
        input.keys.sort.each do |key|
          next if key == "@context"

          value = input[key]
          plural = value.is_a?(Array)
          term_id =
            if !@state.semantic_compression ||
                !@state.context_loader.term_to_id.key?(key)
              key
            elsif plural
              @state.context_loader.term_to_id[key] + 1
            else
              @state.context_loader.term_to_id[key]
            end
          definition = active_context.term_map[key] || {}
          term_info = {
            term: key,
            def: definition,
            term_id: term_id,
            plural: plural,
          }
          entries << [term_info, value]
        end
        entries
      end

      # Convert Value for Compression Algorithm.
      def convert_value(term_info, term_type, value)
        return NO_CONVERSION if value.is_a?(Hash) || value.is_a?(Array)

        ValueCodec.encode_value(@state, term_info, term_type, value)
      end
    end
  end
end
