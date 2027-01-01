# frozen_string_literal: true

module Canon
  module Cborld
    # The CBOR-LD internal representation and its CBOR wire form.
    #
    # The specification extends the JSON-LD internal representation
    # (arrays, maps, strings, numbers, booleans, null) with byte
    # sequences. Ruby has no distinct byte-sequence type, so decoded
    # CBOR byte strings and codec-produced bytes use {ByteString}; text
    # strings are UTF-8 Ruby Strings, numbers are Integer/Float, maps are
    # Ruby Hashes (whose keys may be Integers before decompression) and
    # arrays are Ruby Arrays.
    #
    # Serialization follows the specification's CBOR rules: null and
    # booleans in major type 7, safe integers (no fractional part,
    # |n| <= 2^53-1) as shortest-form CBOR integers, other numbers as
    # CBOR floating-point values, strings as UTF-8 text strings, byte
    # sequences as byte strings, arrays and maps recursively. Output is
    # encoded through {Canon::Cbor::Encoder.encode_deterministic}
    # (RFC 8949 Section 4.2.1 deterministic CBOR).
    # Marker for a CBOR byte sequence in the CBOR-LD internal
    # representation (and codec outputs such as decoded multibase,
    # UUID and dictionary values).
    class ByteString
      # @return [String] the bytes (ASCII-8BIT)
      attr_reader :bytes

      # @param bytes [String] the raw bytes
      def initialize(bytes)
        unless bytes.is_a?(String)
          raise ArgumentError,
                "byte sequence must be a String, got #{bytes.class}"
        end

        @bytes = bytes.b.freeze
        freeze
      end

      # @return [Integer] the number of bytes
      def bytesize
        @bytes.bytesize
      end

      # @return [String] lowercase hexadecimal
      def to_hex
        @bytes.unpack1("H*")
      end

      # @param other [Object]
      # @return [Boolean]
      def ==(other)
        other.is_a?(ByteString) && @bytes == other.bytes
      end
      alias eql? ==

      def hash
        [self.class, @bytes].hash
      end

      def inspect
        "#<Canon::Cborld::ByteString #{to_hex}>"
      end
    end

    module DataModel
      module_function

      # Parses a CBOR-LD payload into its registry entry ID and document.
      #
      # A CBOR-LD payload is CBOR tag 51997 (`0xCB1D`) whose content is a
      # two-element array `[registry_entry_id, document]`, with the first
      # element a major-type-0 integer.
      #
      # @param payload [String] the CBOR-LD bytes
      # @return [Hash] `{ registry_entry_id:, document: }` in the
      #   internal representation
      # @raise [Canon::CborLdTagError] top-level tag is missing or not
      #   51997
      # @raise [Canon::CborLdMalformedPayloadError] malformed CBOR or
      #   invalid tag content / nested representation
      # @raise [Canon::SizeLimitExceededError] CBOR hazard limit exceeded
      def parse_payload(payload)
        unless payload.is_a?(String)
          raise CborLdMalformedPayloadError.new(
            "CBOR-LD payload must be a String of bytes, got #{payload.class}",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        end

        value =
          begin
            Canon::Cbor.parse(payload)
          rescue Canon::CborParseError, Canon::CborDuplicateKeyError => e
            raise CborLdMalformedPayloadError.new(
              "malformed CBOR-LD payload: #{e.message}",
              code: "ERR_INVALID_PAYLOAD_STRUCTURE",
            )
          end

        unless value.is_a?(Canon::Cbor::TagValue)
          raise CborLdTagError.new(
            "CBOR-LD payload is not tagged with CBOR tag 51997 (0xCB1D)",
            code: "ERR_NON_CBOR_LD_TAG",
          )
        end
        unless value.tag == Cborld::TAG
          raise CborLdTagError.new(
            "CBOR-LD payload uses CBOR tag #{value.tag}; CBOR-LD 1.0 " \
            "requires tag 51997 (0xCB1D)",
            code: "ERR_NON_CBOR_LD_TAG",
          )
        end

        content = value.content
        unless content.is_a?(Canon::Cbor::ArrayValue) &&
            content.items.length == 2 &&
            content.items.first.is_a?(Canon::Cbor::UnsignedValue)
          raise CborLdMalformedPayloadError.new(
            "CBOR-LD tag content must be a two-element array whose first " \
            "element is an unsigned integer registry entry ID",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        end

        {
          registry_entry_id: content.items.first.argument,
          document: from_cbor_value(content.items.last),
        }
      end

      # Serializes a document as a deterministic CBOR-LD payload: CBOR
      # tag 51997 whose content is `[registry_entry_id, document]`.
      #
      # @param registry_entry_id [Integer] a non-negative integer
      # @param document [Object] the internal representation
      # @return [String] the CBOR-LD bytes (ASCII-8BIT)
      # @raise [Canon::CborLdMalformedPayloadError] unencodable document
      # @raise [Canon::SizeLimitExceededError] CBOR depth/node limit
      def encode_payload(registry_entry_id, document)
        wire = Canon::Cbor::Value.tag(
          Cborld::TAG,
          Canon::Cbor::Value.array([
                                     Canon::Cbor::Value.unsigned(registry_entry_id),
                                     to_cbor_value(document),
                                   ]),
        )
        Canon::Cbor::Encoder.encode_deterministic(wire)
      rescue Canon::Cbor::CborError, ArgumentError => e
        raise CborLdMalformedPayloadError.new(
          "cannot encode CBOR-LD payload: #{e.message}",
          code: "ERR_INVALID_PAYLOAD_STRUCTURE",
        )
      end

      # Normalizes a JSON-LD document supplied to {Cborld.encode}.
      #
      # JSON text is parsed with strict duplicate-key checking; Ruby
      # Hash/Array documents are deep-copied and validated against the
      # JSON data model (Symbol keys are converted to strings).
      #
      # @param input [String, Hash, Array] the document
      # @return [Hash, Array] the normalized document
      # @raise [Canon::CborLdInvalidDocumentError] malformed document
      def normalize_document(input)
        document =
          if input.is_a?(String)
            begin
              Canon::JsonParsing.parse(input, strict_duplicate_keys: true)
            rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError => e
              raise CborLdInvalidDocumentError.new(
                "invalid JSON-LD document: #{e.message}",
                code: "ERR_INVALID_DOCUMENT",
              )
            end
          else
            input
          end

        unless document.is_a?(Hash) || document.is_a?(Array)
          raise CborLdInvalidDocumentError.new(
            "JSON-LD document must be a map or an array, got #{document.class}",
            code: "ERR_INVALID_DOCUMENT",
          )
        end

        normalize_json_value(document, "$")
      end

      # Converts a JSON-LD input value to a clean internal copy.
      #
      # @api private
      def normalize_json_value(value, path)
        case value
        when Hash
          result = {}
          value.each do |key, item|
            normalized_key =
              case key
              when String then normalize_text(key, path)
              when Symbol then normalize_text(key.to_s, path)
              else
                raise CborLdInvalidDocumentError.new(
                  "JSON object key at #{path} must be a string, got " \
                  "#{key.class}",
                  code: "ERR_INVALID_DOCUMENT",
                )
              end
            if result.key?(normalized_key)
              raise CborLdInvalidDocumentError.new(
                "duplicate JSON object key #{normalized_key.inspect} at #{path}",
                code: "ERR_INVALID_DOCUMENT",
              )
            end
            result[normalized_key] =
              normalize_json_value(item, "#{path}.#{normalized_key}")
          end
          result
        when Array
          value.each_with_index.map do |item, index|
            normalize_json_value(item, "#{path}[#{index}]")
          end
        when String
          normalize_text(value, path)
        when Integer, true, false, nil
          value
        when Float
          unless value.finite?
            raise CborLdInvalidDocumentError.new(
              "non-finite number at #{path} is not representable in JSON-LD",
              code: "ERR_INVALID_DOCUMENT",
            )
          end
          value
        else
          raise CborLdInvalidDocumentError.new(
            "value at #{path} has unsupported JSON type #{value.class}",
            code: "ERR_UNSUPPORTED_JSON_TYPE",
          )
        end
      end

      # Validates a decoded document against the JSON-LD data model: map
      # keys must be strings and no CBOR-LD byte sequence may remain.
      #
      # @param value [Object] the decoded internal representation
      # @return [Object] the same value
      # @raise [Canon::CborLdMalformedPayloadError] the decoded document
      #   cannot be represented as JSON-LD
      def validate_document!(value)
        validate_json_value!(value)
        value
      end

      # @api private
      def validate_json_value!(value)
        case value
        when Hash
          value.each do |key, item|
            unless key.is_a?(String)
              raise CborLdMalformedPayloadError.new(
                "decoded CBOR-LD document contains a non-string map key " \
                "(#{key.class})",
                code: "ERR_INVALID_PAYLOAD_STRUCTURE",
              )
            end
            validate_json_value!(item)
          end
        when Array
          value.each { |item| validate_json_value!(item) }
        when String
          unless value.valid_encoding?
            raise CborLdMalformedPayloadError.new(
              "decoded CBOR-LD document contains an invalid UTF-8 string",
              code: "ERR_INVALID_PAYLOAD_STRUCTURE",
            )
          end
        when Integer, true, false, nil
          nil
        when Float
          unless value.finite?
            raise CborLdMalformedPayloadError.new(
              "decoded CBOR-LD document contains a non-finite number",
              code: "ERR_INVALID_PAYLOAD_STRUCTURE",
            )
          end
        when ByteString
          raise CborLdMalformedPayloadError.new(
            "decoded CBOR-LD document contains a byte sequence, which has " \
            "no JSON-LD representation",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        else
          raise CborLdMalformedPayloadError.new(
            "decoded CBOR-LD document contains unsupported value " \
            "#{value.class}",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        end
      end

      # Converts an internal representation value to a
      # {Canon::Cbor::Value} tree following the specification's CBOR
      # serialization rules.
      #
      # @param value [Object] the internal representation
      # @return [Canon::Cbor::Value]
      # @raise [Canon::CborLdMalformedPayloadError] unrepresentable value
      def to_cbor_value(value)
        case value
        when nil
          Canon::Cbor::Value.null
        when true, false
          Canon::Cbor::Value.boolean(value)
        when ByteString
          Canon::Cbor::Value.bytes(value.bytes)
        when String
          Canon::Cbor::Value.text(normalize_text(value, "$"))
        when Integer, Float
          number_to_cbor_value(value)
        when Array
          Canon::Cbor::Value.array(value.map { |item| to_cbor_value(item) })
        when Hash
          entries = value.map do |key, item|
            [to_cbor_value(key), to_cbor_value(item)]
          end
          Canon::Cbor::Value.map(entries)
        else
          raise CborLdMalformedPayloadError.new(
            "value of type #{value.class} cannot be serialized as CBOR-LD",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        end
      end

      # Converts a number to CBOR: safe integers (no fractional part and
      # |n| <= 2^53-1) become shortest-form CBOR integers; all other
      # finite numbers become CBOR floating-point values.
      #
      # @api private
      def number_to_cbor_value(number)
        if number.is_a?(Integer) && number.abs <= Cborld::MAX_SAFE_INTEGER
          return signed_cbor_integer(number)
        end
        if number.is_a?(Float) && number.finite? &&
            number == number.truncate && number.abs <= Cborld::MAX_SAFE_INTEGER
          return signed_cbor_integer(number.to_i)
        end

        float =
          if number.is_a?(Integer)
            converted = number.to_f
            unless converted.finite?
              raise CborLdMalformedPayloadError.new(
                "number #{number} is outside the floating-point range",
                code: "ERR_INVALID_PAYLOAD_STRUCTURE",
              )
            end
            converted
          else
            number
          end
        unless float.is_a?(Float) && float.finite?
          raise CborLdMalformedPayloadError.new(
            "non-finite number cannot be serialized as CBOR-LD",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        end
        Canon::Cbor::Value.float(float)
      end

      # @api private
      def signed_cbor_integer(number)
        if number >= 0
          Canon::Cbor::Value.unsigned(number)
        else
          Canon::Cbor::Value.negative(-number - 1)
        end
      end

      # Converts a {Canon::Cbor::Value} tree parsed from a CBOR-LD payload
      # to the internal representation.
      #
      # CBOR tags (other than the top-level CBOR-LD tag, stripped by
      # {parse_payload}), undefined values, simple values, non-finite
      # floats and reserved items are refused.
      #
      # @param value [Canon::Cbor::Value]
      # @return [Object] the internal representation
      # @raise [Canon::CborLdMalformedPayloadError] value not
      #   representable in the internal representation
      def from_cbor_value(value)
        case value
        when Canon::Cbor::UnsignedValue
          value.argument
        when Canon::Cbor::NegativeValue
          -1 - value.argument
        when Canon::Cbor::BytesValue
          ByteString.new(value.bytes)
        when Canon::Cbor::TextValue
          value.text
        when Canon::Cbor::ArrayValue
          value.items.map { |item| from_cbor_value(item) }
        when Canon::Cbor::MapValue
          result = {}
          value.entries.each do |key, item|
            result[from_cbor_value(key)] = from_cbor_value(item)
          end
          result
        when Canon::Cbor::BoolValue
          value.value
        when Canon::Cbor::NullValue
          nil
        when Canon::Cbor::FloatValue
          unless value.value.finite?
            raise CborLdMalformedPayloadError.new(
              "CBOR-LD payload contains a non-finite floating-point number",
              code: "ERR_INVALID_PAYLOAD_STRUCTURE",
            )
          end
          value.value
        when Canon::Cbor::TagValue
          raise CborLdMalformedPayloadError.new(
            "nested CBOR tag #{value.tag} is not allowed in a CBOR-LD payload",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        when Canon::Cbor::UndefinedValue
          raise CborLdMalformedPayloadError.new(
            "CBOR undefined is not representable in CBOR-LD",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        when Canon::Cbor::SimpleValue
          raise CborLdMalformedPayloadError.new(
            "CBOR simple value #{value.value} is not representable in CBOR-LD",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        else
          raise CborLdMalformedPayloadError.new(
            "CBOR-LD payload contains unsupported CBOR item #{value.class}",
            code: "ERR_INVALID_PAYLOAD_STRUCTURE",
          )
        end
      end

      # Returns +text+ as a valid UTF-8 Ruby String.
      #
      # @api private
      def normalize_text(text, path)
        case text.encoding
        when Encoding::UTF_8
          unless text.valid_encoding?
            raise CborLdInvalidDocumentError.new(
              "invalid UTF-8 string at #{path}",
              code: "ERR_INVALID_DOCUMENT",
            )
          end
          text
        when Encoding::BINARY, Encoding::US_ASCII
          utf8 = text.dup.force_encoding(Encoding::UTF_8)
          unless utf8.valid_encoding?
            raise CborLdInvalidDocumentError.new(
              "invalid UTF-8 string at #{path}",
              code: "ERR_INVALID_DOCUMENT",
            )
          end
          utf8
        else
          begin
            text.encode(Encoding::UTF_8)
          rescue Encoding::InvalidByteSequenceError,
                 Encoding::UndefinedConversionError
            raise CborLdInvalidDocumentError.new(
              "string at #{path} cannot be converted to UTF-8",
              code: "ERR_INVALID_DOCUMENT",
            )
          end
        end
      end
    end
  end
end
