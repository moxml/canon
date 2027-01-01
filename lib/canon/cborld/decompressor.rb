# frozen_string_literal: true

module Canon
  module Cborld
    # The "decompression" strategy algorithms: Convert Contexts for
    # Decompression, Get Object Types for Decompression, Get Input Entries
    # for Decompression and Convert Value for Decompression.
    class Decompressor
      # @param state [State]
      def initialize(state)
        @state = state
      end

      # Convert Contexts for Decompression Algorithm.
      def convert_contexts(active_context, input, output)
        reverse_context_table = @state.reverse_type_table["context"] || {}

        if !@state.semantic_compression && input.key?("@context")
          encoded = input["@context"]
          output["@context"] =
            if encoded.is_a?(Array)
              encoded.map do |value|
                Codecs::Context.decode(reverse_context_table, value)
              end
            else
              Codecs::Context.decode(reverse_context_table, encoded)
            end
        end

        if @state.semantic_compression
          context_term_id = Cborld::KEYWORDS_TABLE["@context"]
          plural_id = context_term_id + 1
          has_singular = input.key?(context_term_id)
          has_plural = input.key?(plural_id)
          if has_singular && has_plural
            raise CborLdInvalidContextError.new(
              "both singular and plural @context term identifiers are " \
              "present in the CBOR-LD input",
              code: "ERR_INVALID_ENCODED_CONTEXT",
            )
          end

          if has_singular
            output["@context"] =
              Codecs::Context.decode(reverse_context_table,
                                     input[context_term_id])
          elsif has_plural
            encoded_contexts = input[plural_id]
            unless encoded_contexts.is_a?(Array)
              raise CborLdInvalidContextError.new(
                "encoded plural @context value must be an array",
                code: "ERR_INVALID_ENCODED_CONTEXT",
              )
            end
            output["@context"] = encoded_contexts.map do |value|
              Codecs::Context.decode(reverse_context_table, value)
            end
          end
        end

        active_context = active_context.apply_embedded_contexts(@state, output)
        { active_context: active_context, output: output }
      end

      # Get Object Types for Decompression Algorithm.
      def object_types(active_context, input)
        types = []
        active_context.type_terms.each do |term|
          term_id =
            if !@state.semantic_compression ||
                !@state.context_loader.term_to_id.key?(term)
              term
            else
              @state.context_loader.term_to_id[term]
            end

          if input.key?(term_id)
            value = input[term_id]
            plural = false
          elsif term_id.is_a?(Integer) && input.key?(term_id + 1)
            value = input[term_id + 1]
            plural = true
          else
            next
          end

          definition = active_context.term_map[term] || {}
          term_info = {
            term: term,
            def: definition,
            term_id: term_id,
            plural: plural,
          }
          values = value.is_a?(Array) ? value : [value]
          values.each do |item|
            decoded = ValueCodec.create_value_decoder(
              @state, term_info, item, "@vocab"
            )
            types << (decoded == NO_DECODER ? item : decoded)
          end
        end
        types
      end

      # Get Input Entries for Decompression Algorithm.
      def input_entries(active_context, input)
        entries = []
        input.each do |key, value|
          if !@state.semantic_compression
            next if key == "@context"

            unless key.is_a?(String)
              raise CborLdUnknownTermError.new(
                "uncompressed CBOR-LD term key must be a string, got " \
                "#{key.inspect}",
                code: "ERR_UNKNOWN_CBORLD_TERM_ID",
              )
            end
            term = key
            plural = value.is_a?(Array)
          elsif key == Cborld::KEYWORDS_TABLE["@context"] ||
              key == Cborld::KEYWORDS_TABLE["@context"] + 1
            next
          elsif key.is_a?(String)
            term = key
            plural = false
          else
            unless ValueCodec.integer_value?(key)
              raise CborLdUnknownTermError.new(
                "CBOR-LD term identifier must be an integer or string, got " \
                "#{key.inspect}",
                code: "ERR_UNKNOWN_CBORLD_TERM_ID",
              )
            end
            id = key.to_i
            plural = id.odd?
            base = plural ? id - 1 : id
            term = @state.context_loader.id_to_term[base]
            if term.nil?
              raise CborLdUnknownTermError.new(
                "unknown CBOR-LD term identifier #{key.inspect}",
                code: "ERR_UNKNOWN_CBORLD_TERM_ID",
              )
            end
          end

          definition = active_context.term_map[term] || {}
          term_info = {
            term: term,
            def: definition,
            term_id: key,
            plural: plural,
          }
          entries << [term_info, value]
        end
        entries.sort_by { |term_info, _value| term_info[:term] }
      end

      # Convert Value for Decompression Algorithm.
      def convert_value(term_info, term_type, value)
        return NO_CONVERSION if value.is_a?(Hash)

        decoded = ValueCodec.create_value_decoder(
          @state, term_info, value, term_type
        )
        return NO_CONVERSION if decoded == NO_DECODER

        decoded
      end
    end
  end
end
