# frozen_string_literal: true

module Canon
  module AgentPayload
    # A2A v1.0 §8.4 Agent Card signing (moxml/canon#524).
    #
    # An Agent Card is signed with JSON Web Signature over the RFC 8785
    # JCS canonical form of the card with its `signatures` member
    # removed. The wire object is `AgentCardSignature`
    # (`protected`, `signature`, optional unprotected `header`), a
    # detached JWS: the payload is the canonical card itself.
    #
    # Callers whose Agent Card comes from Protocol Buffer JSON
    # serialization must apply the §8.4.1 field-presence/default-value
    # removal (omit unset optional fields, unset default-valued optional
    # fields and empty optional repeated fields) before calling these
    # helpers; the helpers remove only `signatures` and canonicalize.
    module AgentCard
      module_function

      # The canonical Agent Card payload: JCS of the card with its
      # `signatures` member removed.
      #
      # @param card [Hash, String] Agent Card Hash or JSON text
      # @return [String] RFC 8785 canonical JSON
      def canonical_payload(card)
        hash = normalize_card(card)
        body = hash.except("signatures")
        ::Canon::AgentPayload.jcs_preimage(body)
      end

      # Creates an A2A `AgentCardSignature` for a card.
      #
      # @param card [Hash, String] the Agent Card
      # @param protected_header [Hash] JWS protected header; MUST carry
      #   `alg` and `kid` (`typ` should be "JOSE")
      # @param private_key [OpenSSL::PKey::PKey, String] signing key
      # @param unprotected_header [Hash, nil] optional JWS unprotected
      #   header object
      # @param alg [String, nil] expected JWS algorithm
      # @return [Hash] `{"protected" =>, "signature" =>[, "header" =>]}`
      def sign(card, protected_header, private_key:, unprotected_header: nil,
               alg: nil)
        header = validate_protected_header(protected_header)
        signed = Jws.sign(header, canonical_payload(card),
                          private_key: private_key, alg: alg)
        unless unprotected_header.nil?
          unless unprotected_header.is_a?(Hash)
            raise Error.new("JWS unprotected header must be a Hash",
                            reason: :invalid_jws_header)
          end

          signed["header"] = unprotected_header
        end
        signed
      end

      # Verifies an A2A `AgentCardSignature` against an Agent Card.
      #
      # @param card [Hash, String] the Agent Card
      # @param agent_card_signature [Hash] the AgentCardSignature object
      # @param public_key [OpenSSL::PKey::PKey, String, nil] verification
      #   key
      # @param key_resolver [Proc, nil] callable receiving the decoded
      #   protected header Hash and returning a verification key
      # @return [Boolean] true when the signature verifies
      def verify(card, agent_card_signature, public_key: nil,
                 key_resolver: nil)
        unless agent_card_signature.is_a?(Hash)
          raise Error.new("AgentCardSignature must be a Hash",
                          reason: :invalid_input)
        end

        protected_header = agent_card_signature["protected"]
        signature = agent_card_signature["signature"]
        unless protected_header.is_a?(String) && signature.is_a?(String)
          raise Error.new(
            "AgentCardSignature requires String protected and signature",
            reason: :invalid_input,
          )
        end

        header = Jws.decode_protected_header(protected_header)
        validate_decoded_header(header)
        Jws.verify(protected_header, canonical_payload(card), signature,
                   public_key: public_key, key_resolver: key_resolver)
      end

      def normalize_card(card)
        hash =
          case card
          when Hash then card
          when String
            begin
              ::Canon::JsonParsing.parse(card, strict_duplicate_keys: true)
            rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError => e
              raise Error.new("malformed Agent Card JSON: #{e.message}",
                              reason: :invalid_input), cause: e
            end
          else
            raise Error.new(
              "Agent Card must be a Hash or JSON text; got #{card.class}",
              reason: :invalid_input,
            )
          end
        unless hash.is_a?(Hash)
          raise Error.new("Agent Card must be a JSON object",
                          reason: :invalid_input)
        end

        hash
      end

      def validate_protected_header(header)
        unless header.is_a?(Hash)
          raise Error.new("JWS protected header must be a Hash",
                          reason: :invalid_jws_header)
        end

        normalized = Jws.encode_protected_header(header)
        decoded = Jws.decode_protected_header(normalized)
        validate_decoded_header(decoded)
        header
      end

      def validate_decoded_header(header)
        alg = header["alg"]
        unless alg.is_a?(String) && !alg.empty?
          raise Error.new("JWS protected header requires alg",
                          reason: :invalid_jws_header)
        end
        unless Jws::ALGORITHMS.key?(alg)
          raise Error.new("unsupported JWS algorithm: #{alg.inspect}",
                          reason: :unsupported_jws_algorithm)
        end
        kid = header["kid"]
        unless kid.is_a?(String) && !kid.empty?
          raise Error.new("A2A AgentCardSignature requires kid in the " \
                          "protected header",
                          reason: :invalid_jws_header)
        end
      end

      private_class_method :normalize_card, :validate_protected_header,
                           :validate_decoded_header
    end
  end
end
