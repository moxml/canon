# frozen_string_literal: true

module Canon
  module Cborld
    module Codecs
      # The URL Codec: compresses URL values by prefix (HTTP/HTTPS,
      # UUID URN, data URL, base58btc DID URL) and encodes known terms as
      # their term identifier when semantic compression is enabled.
      module Url
        UUID_RE =
          /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
        DATA_URL_PREFIX = "data:"
        DATA_URL_BASE64_MARKER = ";base64,"
        SCHEME_RE = /\A[A-Za-z][A-Za-z0-9+.-]*:/
        WHITESPACE_RE = /[[:space:][:cntrl:]]/

        module_function

        # Encode URL algorithm (including the prefix-specific sub-codecs).
        #
        # @param state [State]
        # @param term_info [Hash]
        # @param value [Object]
        # @return [Integer, Array, Symbol] the term identifier, encoded
        #   array, or {Cborld::NO_VALUE}
        # @raise [Canon::CborLdUnknownValueError] non-string URL value or
        #   invalid UUID URN
        def encode(state, _term_info, value)
          unless value.is_a?(String)
            raise CborLdUnknownValueError.new(
              "invalid value type #{value.class} for URL; expected String",
              code: "ERR_UNSUPPORTED_JSON_TYPE",
            )
          end

          if state.semantic_compression
            term_id = state.context_loader.term_to_id[value]
            return term_id if term_id.is_a?(Integer)
          end

          return Cborld::NO_VALUE unless valid_url?(value)

          prefix = matching_prefix(value)
          return Cborld::NO_VALUE if prefix.nil?

          case prefix
          when "http://", "https://"
            [Cborld::URL_PREFIX_TABLE[prefix], value[prefix.length..]]
          when "urn:uuid:"
            encode_uuid_urn(value)
          when "data:"
            encode_data_url(value)
          when "did:v1:nym:", "did:key:"
            encode_base58_did_url(value, prefix)
          else
            Cborld::NO_VALUE
          end
        end

        # Create URL Decoder + Decode URL algorithms.
        #
        # @param state [State]
        # @param term_info [Hash]
        # @param value [Object]
        # @return [String, Symbol] the decoded URL, or
        #   {Cborld::NO_VALUE} when the value is already a string
        # @raise [Canon::CborLdUnknownValueError] unrecognized array
        # @raise [Canon::CborLdUnknownTermError] unknown term identifier
        def decode(state, _term_info, value)
          return Cborld::NO_VALUE if value.is_a?(String)

          if value.is_a?(Array)
            prefix_id = value[0]
            prefix =
              if prefix_id.is_a?(Integer)
                Cborld::URL_PREFIX_REVERSE[prefix_id]
              end
            decoded =
              case prefix
              when "http://", "https://"
                decode_http(value, prefix)
              when "urn:uuid:"
                decode_uuid_urn(value)
              when "data:"
                decode_data_url(value)
              when "did:v1:nym:", "did:key:"
                decode_base58_did_url(value, prefix)
              end
            if decoded.nil?
              raise CborLdUnknownValueError.new(
                "unknown compressed URL #{value.inspect}",
                code: "ERR_UNKNOWN_COMPRESSED_VALUE",
              )
            end
            return decoded
          end

          if ValueCodec.integer_value?(value)
            unless state.semantic_compression
              raise CborLdUnknownValueError.new(
                "compressed URL term identifier #{value} is not allowed " \
                "without semantic compression",
                code: "ERR_UNKNOWN_COMPRESSED_VALUE",
              )
            end
            id = value.to_i
            term = state.context_loader.id_to_term[id]
            if term.nil?
              raise CborLdUnknownTermError.new(
                "unknown CBOR-LD term identifier #{value}",
                code: "ERR_UNKNOWN_CBORLD_TERM_ID",
              )
            end
            return term
          end

          Cborld::NO_VALUE
        end

        # Whether +value+ parses as an absolute URL for the URL Codec.
        #
        # @api private
        def valid_url?(value)
          return false unless value.match?(SCHEME_RE)
          return false if value.match?(WHITESPACE_RE)

          if value.start_with?("http://", "https://")
            rest = value.split("://", 2)[1]
            return false if rest.nil? || rest.empty?

            authority = rest.split(%r{[/?#]}, 2).first
            return false if authority.nil? || authority.empty?
          end
          true
        end

        # The URL Prefix Table entry matching +value+: the value starts
        # with the prefix and the remainder contains no colon.
        #
        # @api private
        def matching_prefix(value)
          Cborld::URL_PREFIX_TABLE.each_key do |prefix|
            next unless value.start_with?(prefix)

            remainder = value[prefix.length..]
            return prefix unless remainder.include?(":")
          end
          nil
        end

        # @api private
        def encode_uuid_urn(value)
          rest = value.delete_prefix("urn:uuid:")
          if rest == rest.downcase
            bytes = parse_uuid(rest)
            unless bytes
              raise CborLdUnknownValueError.new(
                "invalid UUID #{rest.inspect} in #{value.inspect}",
                code: "ERR_INVALID_UUID",
              )
            end
            [3, ByteString.new(bytes)]
          else
            [3, rest]
          end
        end

        # @api private
        def parse_uuid(text)
          return nil unless UUID_RE.match?(text)

          [text.delete("-")].pack("H*")
        end

        # @api private
        def decode_uuid_urn(value)
          return nil unless value.length == 2

          tail = value[1]
          if tail.is_a?(String)
            "urn:uuid:#{tail}"
          elsif tail.is_a?(ByteString) && tail.bytesize == 16
            hex = tail.bytes.unpack1("H*")
            "urn:uuid:#{hex[0, 8]}-#{hex[8, 4]}-#{hex[12, 4]}-" \
              "#{hex[16, 4]}-#{hex[20, 12]}"
          end
        end

        # @api private
        def encode_data_url(value)
          mediatype, data = split_base64_data_url(value)
          if data
            bytes = Base64Codec.decode(data)
            if bytes && Base64Codec.encode(bytes) == data
              return [4, mediatype, ByteString.new(bytes)]
            end
          end
          [4, value.delete_prefix("data:")]
        end

        # Splits a `data:<mediatype>;base64,<data>` URL on the last
        # `;base64,` marker without a backtracking regular expression
        # (the marker scan is linear in the input length).
        #
        # @api private
        def split_base64_data_url(value)
          return nil unless value.start_with?(DATA_URL_PREFIX)

          marker = value.rindex(DATA_URL_BASE64_MARKER)
          return nil if marker.nil? || marker < DATA_URL_PREFIX.length

          [value[DATA_URL_PREFIX.length...marker],
           value[(marker + DATA_URL_BASE64_MARKER.length)..]]
        end

        # @api private
        def decode_data_url(value)
          if value.length == 3
            mediatype = value[1]
            data = value[2]
            return nil unless mediatype.is_a?(String) && data.is_a?(ByteString)

            "data:#{mediatype};base64,#{Base64Codec.encode(data.bytes)}"
          elsif value.length == 2
            rest = value[1]
            return nil unless rest.is_a?(String)

            "data:#{rest}"
          end
        end

        # @api private
        def encode_base58_did_url(value, prefix)
          prefix_id = Cborld::URL_PREFIX_TABLE[prefix]
          suffix = value[prefix.length..]
          hash_index = suffix.index("#")
          if hash_index
            authority = suffix[0...hash_index]
            fragment = suffix[(hash_index + 1)..]
          else
            authority = suffix
            fragment = nil
          end

          encoded = [prefix_id, multibase_base58_token(authority)]
          unless fragment.nil?
            encoded << multibase_base58_token(fragment)
          end
          encoded
        end

        # Multibase Base58 to CBOR Token algorithm.
        #
        # @api private
        def multibase_base58_token(text)
          if text.start_with?("z")
            decoded = Base58.decode(text[1..])
            return ByteString.new(decoded) if decoded
          end
          text
        end

        # @api private
        def decode_base58_did_url(value, prefix)
          return nil unless [2, 3].include?(value.length)

          authority = did_url_component(value[1])
          return nil if authority.nil?

          url = prefix + authority
          if value.length == 3
            fragment = did_url_component(value[2])
            return nil if fragment.nil?

            url += "##{fragment}"
          end
          url
        end

        # @api private
        def did_url_component(component)
          if component.is_a?(ByteString)
            "z#{Base58.encode(component.bytes)}"
          elsif component.is_a?(String)
            component
          end
        end

        # @api private
        def decode_http(value, prefix)
          return nil unless value.length == 2 && value[1].is_a?(String)

          "#{prefix}#{value[1]}"
        end
      end
    end
  end
end
