# frozen_string_literal: true

module Canon
  module Cborld
    module Codecs
      # The Context Codec: compresses context URL strings through the
      # registry's `context` dictionary.
      module Context
        module_function

        # Encode Context algorithm.
        #
        # @param type_table [Hash{String => Hash}] the registry type
        #   tables
        # @param value [Object] a context value
        # @return [Integer, Symbol] the dictionary integer, or
        #   {Cborld::NO_VALUE} when +value+ is not a compressed context
        def encode(type_table, value)
          return Cborld::NO_VALUE unless value.is_a?(String)

          table = type_table["context"]
          return Cborld::NO_VALUE unless table.is_a?(Hash) && table.key?(value)

          table[value]
        end

        # Decode Context algorithm.
        #
        # @param reverse_context_table [Hash, nil] integer => context URL
        # @param value [Object] an encoded context value
        # @return [Object] the decoded context value
        # @raise [Canon::CborLdInvalidContextError] the integer has no
        #   entry in the context dictionary
        def decode(reverse_context_table, value)
          return value unless value.is_a?(Integer) || value.is_a?(Float)

          key =
            if value.is_a?(Float) && ValueCodec.integer_value?(value)
              value.to_i
            else
              value
            end
          if reverse_context_table.is_a?(Hash) &&
              reverse_context_table.key?(key)
            return reverse_context_table[key]
          end

          raise CborLdInvalidContextError.new(
            "undefined compressed context #{value.inspect}",
            code: "ERR_UNDEFINED_COMPRESSED_CONTEXT",
          )
        end
      end
    end
  end
end
