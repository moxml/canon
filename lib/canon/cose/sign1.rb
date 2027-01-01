# frozen_string_literal: true

module Canon
  module Cose
    # COSE_Sign1 (RFC 9052 Section 4.2) creation, decoding and
    # verification over deterministic CBOR.
    #
    # == `Sig_structure` (RFC 9052 Section 4.4)
    #
    #     ["Signature1", body_protected, external_aad, payload]
    #
    # encoded with RFC 8949 Section 4.2.1 deterministic encoding.
    # `body_protected` is the exact protected-header byte string carried
    # in the message (or the zero-length byte string when none is
    # present); `payload` is always the full payload, even in detached
    # content mode.
    module Sign1
      # A decoded or freshly built COSE_Sign1 message.
      class Message
        attr_reader :protected_bytes, :protected_header, :unprotected_header,
                    :payload, :signature

        def initialize(protected_bytes:, protected_header:, unprotected_header:,
                       payload:, signature:, tagged: true)
          @protected_bytes = protected_bytes.b.freeze
          @protected_header = deep_freeze(protected_header)
          @unprotected_header = deep_freeze(unprotected_header)
          @payload = payload.nil? ? nil : payload.b.freeze
          @signature = signature.b.freeze
          @tagged = tagged ? true : false
          freeze
        end

        # True when the message is wrapped in CBOR tag 18
        # (`COSE_Sign1_Tagged`).
        def tagged?
          @tagged
        end

        # True when the payload is detached (`payload` field nil).
        def detached?
          @payload.nil?
        end

        # The COSE algorithm identifier from the protected header.
        def alg
          @protected_header[Cose::HEADER_ALG]
        end

        # Encodes the message with deterministic CBOR. The protected
        # header bytes are emitted verbatim.
        #
        # @param tagged [Boolean, nil] nil keeps the message's own tag
        #   state; true/false forces `COSE_Sign1_Tagged` / untagged
        def to_cbor(tagged: nil)
          wrap = if tagged.nil?
                   @tagged
                 else
                   (tagged ? true : false)
                 end
          array = ::Canon::Cbor::Value.array([
                                               ::Canon::Cbor::Value.bytes(@protected_bytes),
                                               Cose.header_map(@unprotected_header,
                                                               label: "unprotected header"),
                                               @payload.nil? ? ::Canon::Cbor::Value.null : ::Canon::Cbor::Value.bytes(@payload),
                                               ::Canon::Cbor::Value.bytes(@signature),
                                             ])
          value = wrap ? ::Canon::Cbor::Value.tag(Cose::TAG_COSE_SIGN1, array) : array
          ::Canon::Cbor.encode_deterministic(value)
        end

        # The deterministic `Sig_structure` bytes for this message.
        #
        # @param payload [String, nil] detached payload when the message
        #   carries none
        # @param external_aad [String] externally supplied authenticated
        #   data (empty by default)
        def sig_structure(payload: nil, external_aad: Cose::EMPTY_BYTES)
          Sign1.sig_structure(
            protected_header_bytes: @protected_bytes,
            payload: resolve_payload(payload),
            external_aad: external_aad,
          )
        end

        # Resolves the payload for signing/verification: the carried
        # payload, or the supplied detached payload. Raises when a
        # supplied payload conflicts with a carried payload or when a
        # detached payload is missing.
        def resolve_payload(payload)
          if @payload.nil?
            if payload.nil?
              raise Error.new("detached payload is required",
                              reason: :missing_payload)
            end

            return Cose.bytes(payload, "payload")
          end

          unless payload.nil?
            supplied = Cose.bytes(payload, "payload")
            if supplied != @payload
              raise Error.new("supplied payload does not match the carried payload",
                              reason: :payload_mismatch)
            end
          end
          @payload
        end

        def ==(other)
          other.is_a?(Message) &&
            tagged? == other.tagged? &&
            protected_bytes == other.protected_bytes &&
            unprotected_header == other.unprotected_header &&
            payload == other.payload &&
            signature == other.signature
        end
        alias eql? ==

        def hash
          [self.class, tagged?, protected_bytes, unprotected_header, payload,
           signature].hash
        end

        private

        def deep_freeze(value)
          case value
          when Hash
            value.each_with_object({}) do |(key, child), out|
              out[deep_freeze(key)] = deep_freeze(child)
            end.freeze
          when Array
            value.map { |child| deep_freeze(child) }.freeze
          when String
            value.dup.freeze
          else
            value
          end
        end
      end

      # Result of {Sign1.verify} and {Sign1#verify}-based helpers.
      class VerificationResult
        attr_reader :reason, :message

        def initialize(valid:, reason: nil, message: nil)
          @valid = valid ? true : false
          @reason = reason
          @message = message
          freeze
        end

        def valid?
          @valid
        end

        def invalid?
          !@valid
        end

        def protected_header
          @message&.protected_header
        end

        def unprotected_header
          @message&.unprotected_header
        end

        def payload
          @message&.payload
        end

        def signature
          @message&.signature
        end

        def protected_bytes
          @message&.protected_bytes
        end

        def ==(other)
          other.is_a?(VerificationResult) &&
            valid? == other.valid? &&
            reason == other.reason &&
            message == other.message
        end
      end

      module_function

      # Builds and signs a COSE_Sign1 message.
      #
      # @param payload [String] payload bytes (always signed, even when
      #   detached)
      # @param protected_header [Hash] protected header map (integer or
      #   text labels; must contain label 1 `alg`)
      # @param private_key [Object] signing key for the backend
      # @param unprotected_header [Hash] unprotected header map
      # @param external_aad [String] externally supplied authenticated
      #   data
      # @param detached [Boolean] true to emit a nil payload field
      # @param backend [Object] cryptographic backend (see {Backend})
      # @param alg [Integer, nil] expected COSE algorithm identifier
      # @param tagged [Boolean] true to wrap in tag 18
      # @return [Message]
      def build(payload:, protected_header:, private_key:,
                unprotected_header: {}, external_aad: Cose::EMPTY_BYTES,
                detached: false, backend: Backend, alg: nil, tagged: true)
        payload_bytes = Cose.bytes(payload, "payload")
        aad = Cose.bytes(external_aad, "external_aad")
        protected_hash = normalize_header(protected_header, "protected header")
        unprotected_hash = normalize_header(unprotected_header,
                                            "unprotected header")
        Cose.check_disjoint_headers!(protected_hash, unprotected_hash)
        algorithm = signing_algorithm(protected_hash, alg)
        protected_bytes = encode_protected_header(protected_hash)
        structure = sig_structure(
          protected_header_bytes: protected_bytes,
          payload: payload_bytes,
          external_aad: aad,
        )
        signature = backend.sign(algorithm, structure, private_key)
        Message.new(
          protected_bytes: protected_bytes,
          protected_header: protected_hash,
          unprotected_header: unprotected_hash,
          payload: detached ? nil : payload_bytes,
          signature: Cose.bytes(signature, "signature"),
          tagged: tagged,
        )
      end

      # Builds, signs and encodes a COSE_Sign1 message.
      #
      # @return [String] the deterministic CBOR bytes (tagged by default)
      def create(payload:, protected_header:, private_key:,
                 unprotected_header: {}, external_aad: Cose::EMPTY_BYTES,
                 detached: false, backend: Backend, alg: nil, tagged: true)
        build(
          payload: payload,
          protected_header: protected_header,
          private_key: private_key,
          unprotected_header: unprotected_header,
          external_aad: external_aad,
          detached: detached,
          backend: backend,
          alg: alg,
          tagged: tagged,
        ).to_cbor(tagged: tagged)
      end

      # Builds the RFC 9052 Section 4.4 `Sig_structure` bytes with
      # deterministic CBOR encoding.
      #
      # @param payload [String] payload bytes (required)
      # @param protected_header_bytes [String, nil] serialized protected
      #   header bytes carried in the message
      # @param protected_header [Hash, nil] protected header Hash to
      #   serialize when +protected_header_bytes+ is absent
      # @param external_aad [String] external authenticated data
      # @param context [String] `"Signature1"`
      # @return [String] deterministic CBOR bytes (`ToBeSigned`)
      def sig_structure(payload:, protected_header_bytes: nil,
                        protected_header: nil,
                        external_aad: Cose::EMPTY_BYTES,
                        context: Cose::CONTEXT_SIGNATURE1)
        protected_bytes =
          if protected_header_bytes
            Cose.bytes(protected_header_bytes, "protected_header_bytes")
          elsif protected_header
            encode_protected_header(protected_header)
          else
            raise Error.new(
              "protected_header_bytes or protected_header is required",
              reason: :invalid_input,
            )
          end
        payload_bytes = Cose.bytes(payload, "payload")
        aad = Cose.bytes(external_aad, "external_aad")
        unless context.is_a?(String)
          raise Error.new("Sig_structure context must be a String",
                          reason: :invalid_input)
        end

        Cose.encode_cbor([
                           context,
                           ::Canon::Cbor::Value.bytes(protected_bytes),
                           ::Canon::Cbor::Value.bytes(aad),
                           ::Canon::Cbor::Value.bytes(payload_bytes),
                         ])
      rescue ::Canon::CborError => e
        raise Error.new("cannot build Sig_structure: #{e.message}",
                        reason: :invalid_cbor), cause: e
      end

      # Serializes a protected header Hash in deterministic CBOR; an
      # empty header serializes to the zero-length byte string.
      def encode_protected_header(protected_header)
        header = normalize_header(protected_header, "protected header")
        return Cose::EMPTY_BYTES if header.empty?

        Cose.encode_cbor(Cose.header_map(header, label: "protected header"))
      rescue Error
        raise
      rescue ::Canon::CborError => e
        raise Error.new("cannot encode protected header: #{e.message}",
                        reason: :invalid_cbor), cause: e
      end

      # Decodes a serialized protected header byte string into a Ruby
      # Hash. A zero-length byte string decodes to the empty map.
      def decode_protected_header(protected_bytes)
        bytes = Cose.bytes(protected_bytes, "protected header")
        return {} if bytes.empty?

        parsed = Cose.parse_cbor(bytes, label: "protected header")
        Cose.decode_header_map(parsed, label: "protected header")
      end

      # Decodes a COSE_Sign1 or COSE_Sign1_Tagged byte string.
      #
      # @param bytes [String] deterministic CBOR bytes (non-deterministic
      #   encodings are accepted if well-formed)
      # @return [Message]
      # @raise [Canon::Cose::Error] for malformed structures, duplicate
      #   labels or an unexpected tag
      def decode(bytes)
        root = Cose.parse_cbor(bytes, label: "COSE_Sign1")
        tagged =
          if root.is_a?(::Canon::Cbor::TagValue)
            unless root.tag == Cose::TAG_COSE_SIGN1
              raise Error.new("unexpected COSE tag #{root.tag}, expected 18",
                              reason: :invalid_tag)
            end

            true
          else
            false
          end
        content = root.is_a?(::Canon::Cbor::TagValue) ? root.content : root
        unless content.is_a?(::Canon::Cbor::ArrayValue) &&
            content.items.length == 4
          raise Error.new("COSE_Sign1 must be a four-element CBOR array",
                          reason: :malformed_structure)
        end

        protected_item, unprotected_item, payload_item, signature_item =
          content.items
        protected_bytes = bytes_item!(protected_item, "protected header")
        unless unprotected_item.is_a?(::Canon::Cbor::MapValue)
          raise Error.new("unprotected header must be a CBOR map",
                          reason: :malformed_structure)
        end

        protected_header = decode_protected_header(protected_bytes)
        unprotected_header = Cose.decode_header_map(unprotected_item,
                                                    label: "unprotected header")
        Cose.check_disjoint_headers!(protected_header, unprotected_header)
        payload =
          if payload_item.is_a?(::Canon::Cbor::BytesValue)
            payload_item.bytes
          elsif payload_item.is_a?(::Canon::Cbor::NullValue)
            nil
          else
            raise Error.new("COSE_Sign1 payload must be a byte string or nil",
                            reason: :malformed_structure)
          end
        signature = bytes_item!(signature_item, "signature")

        Message.new(
          protected_bytes: protected_bytes,
          protected_header: protected_header,
          unprotected_header: unprotected_header,
          payload: payload,
          signature: signature,
          tagged: tagged,
        )
      end

      # Verifies a COSE_Sign1 message.
      #
      # @param message [String, Message] bytes or decoded message
      # @param public_key [Object, nil] verification key
      # @param key_resolver [Proc, nil] callable receiving the
      #   {Message} and returning a verification key
      # @param payload [String, nil] detached payload when the message
      #   carries none
      # @param external_aad [String] external authenticated data
      # @param backend [Object] cryptographic backend
      # @param alg [Integer, nil] expected COSE algorithm identifier
      # @return [VerificationResult]
      def verify(message, public_key: nil, key_resolver: nil, payload: nil,
                 external_aad: Cose::EMPTY_BYTES, backend: Backend,
                 alg: nil)
        decoded = message.is_a?(Message) ? message : decode(message)
        algorithm = verify_algorithm(decoded, alg)
        return invalid_result(algorithm, decoded) unless algorithm.is_a?(Integer)

        aad = Cose.bytes(external_aad, "external_aad")
        payload_bytes, failure = verification_payload(decoded, payload)
        return invalid_result(failure, decoded) if failure

        structure = sig_structure(
          protected_header_bytes: decoded.protected_bytes,
          payload: payload_bytes,
          external_aad: aad,
        )
        key = public_key
        key = key_resolver.call(decoded) if key.nil? && key_resolver
        return invalid_result(:missing_key, decoded) if key.nil?

        verified = backend.verify(algorithm, structure, decoded.signature, key)
        if verified
          VerificationResult.new(valid: true, message: decoded)
        else
          invalid_result(:invalid_signature, decoded)
        end
      rescue Error => e
        invalid_result(e.reason, decoded)
      end

      def normalize_header(header, label)
        Cose.decode_header_map(Cose.header_map(header, label: label),
                               label: label)
      end

      def signing_algorithm(protected_header, expected)
        alg = verify_algorithm_hash(protected_header, expected)
        return alg if alg.is_a?(Integer)

        raise Error.new("protected header alg is required and must be a " \
                        "supported COSE algorithm identifier",
                        reason: alg)
      end

      def verify_algorithm(message, expected)
        verify_algorithm_hash(message.protected_header, expected)
      end

      def verify_algorithm_hash(header, expected)
        alg = header[Cose::HEADER_ALG]
        return :missing_algorithm if alg.nil?
        return :invalid_algorithm unless alg.is_a?(Integer)
        return :unsupported_algorithm unless Cose::ALGORITHMS.key?(alg)
        if !expected.nil? && expected != alg
          return :alg_mismatch
        end

        alg
      end

      def verification_payload(message, supplied)
        if message.payload.nil?
          return [nil, :missing_payload] if supplied.nil?

          [Cose.bytes(supplied, "payload"), nil]
        else
          unless supplied.nil?
            bytes = Cose.bytes(supplied, "payload")
            return [nil, :payload_mismatch] unless bytes == message.payload
          end
          [message.payload, nil]
        end
      end

      def invalid_result(reason, message)
        VerificationResult.new(valid: false, reason: reason, message: message)
      end

      def bytes_item!(item, label)
        return item.bytes if item.is_a?(::Canon::Cbor::BytesValue)

        raise Error.new("#{label} must be a CBOR byte string",
                        reason: :malformed_structure)
      end

      private_class_method :normalize_header, :signing_algorithm,
                           :verify_algorithm, :verify_algorithm_hash,
                           :verification_payload, :invalid_result, :bytes_item!
    end
  end
end
