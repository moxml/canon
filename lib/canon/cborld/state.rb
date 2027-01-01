# frozen_string_literal: true

module Canon
  module Cborld
    # Mutable processing state for one CBOR-LD encode/decode run.
    #
    # Mirrors the `state` map threaded through the specification's
    # algorithms: the registry entry, the type tables (and reverse
    # tables), the processing model, the context loader's term-codec map,
    # the initial active context and the types encoded as bytes.
    class State
      # @return [RegistryEntry] the resolved registry entry
      attr_accessor :registry_entry

      # @return [Integer] the registry entry ID written in the tag
      attr_accessor :registry_entry_id

      # @return [Hash{String => Hash}] type table type => value => integer
      attr_accessor :type_table

      # @return [Hash{String => Hash}] type table type => integer => value
      attr_accessor :reverse_type_table

      # @return [Boolean] whether semantic compression is enabled
      attr_accessor :semantic_compression

      # @return [Hash{String => Module}] type => codec implementation
      attr_accessor :processing_mode_type_encoders

      # @return [Hash{String => Module}] type => codec implementation
      attr_accessor :processing_mode_type_decoders

      # @return [Symbol, nil] `:compression` or `:decompression`
      attr_accessor :strategy

      # @return [ContextLoader] the document's context loader
      attr_accessor :context_loader

      # @return [ActiveContext] the initial empty active context
      attr_accessor :initial_active_context

      # @return [Hash{String => Boolean}] types whose table values encode
      #   as byte sequences
      attr_accessor :types_encoded_as_bytes

      # @return [Hash{String => Integer}] fixed keyword term identifiers
      attr_accessor :keywords_map

      def initialize
        @registry_entry = nil
        @registry_entry_id = nil
        @type_table = {}
        @reverse_type_table = {}
        @semantic_compression = true
        @processing_mode_type_encoders = {}
        @processing_mode_type_decoders = {}
        @strategy = nil
        @context_loader = nil
        @initial_active_context = nil
        @types_encoded_as_bytes = Cborld::TYPES_ENCODED_AS_BYTES_SET
        @keywords_map = Cborld::KEYWORDS_TABLE
      end

      # The compression strategy predicate used by the specification's
      # Decoding Algorithm (checks the decoder map).
      def type_decoder?(type)
        processing_mode_type_decoders.key?(type)
      end

      # The compression strategy predicate used by the specification's
      # Encoding Algorithm (checks the encoder map).
      def type_encoder?(type)
        processing_mode_type_encoders.key?(type)
      end

      # The codec bound to +type+ for encoding, or nil.
      def type_encoder(type)
        processing_mode_type_encoders[type]
      end

      # The codec bound to +type+ for decoding, or nil.
      def type_decoder(type)
        processing_mode_type_decoders[type]
      end
    end
  end
end
