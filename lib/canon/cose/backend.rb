# frozen_string_literal: true

module Canon
  module Cose
    # Default COSE cryptographic backend.
    #
    # A backend is any object providing two methods:
    #
    # * `sign(algorithm_id, data, private_key)` returning the raw
    #   signature bytes for the COSE algorithm identifier (for example
    #   -7 for ES256, -8 for EdDSA).
    # * `verify(algorithm_id, data, signature, public_key)` returning a
    #   truthy value when the signature verifies.
    #
    # The default implementation delegates to
    # {Canon::AgentPayload::Jws} (OpenSSL) and supports ES256/384/512,
    # EdDSA, RS256/384/512 and PS256/384/512. Pass a custom object as
    # `backend:` to {Sign1.create}, {Sign1.verify}, {C2pa.sign_claim} or
    # {C2pa.verify_claim} to plug in an HSM, remote signer or software
    # implementation.
    module Backend
      module_function

      # Signs +data+ with +private_key+ using COSE algorithm +algorithm_id+.
      #
      # @param algorithm_id [Integer] COSE algorithm identifier
      # @param data [String] bytes to sign (`Sig_structure`)
      # @param private_key [Object] key understood by the backend
      # @return [String] raw signature bytes
      # @raise [Canon::Cose::Error]
      def sign(algorithm_id, data, private_key)
        info = Cose.algorithm_info(algorithm_id)
        ::Canon::AgentPayload::Jws.sign_bytes(info[:jws], data, private_key)
      rescue ::Canon::AgentPayload::Error => e
        raise Error.new("COSE signing failed: #{e.message}",
                        reason: e.reason), cause: e
      end

      # Verifies +signature+ over +data+ under COSE algorithm
      # +algorithm_id+.
      #
      # @param algorithm_id [Integer] COSE algorithm identifier
      # @param data [String] signed bytes (`Sig_structure`)
      # @param signature [String] raw signature bytes
      # @param public_key [Object] key understood by the backend
      # @return [Boolean]
      # @raise [Canon::Cose::Error] for an invalid key or unsupported
      #   algorithm
      def verify(algorithm_id, data, signature, public_key)
        info = Cose.algorithm_info(algorithm_id)
        ::Canon::AgentPayload::Jws.verify_bytes(
          info[:jws], data, signature, public_key
        )
      rescue ::Canon::AgentPayload::Error => e
        raise Error.new("COSE verification failed: #{e.message}",
                        reason: e.reason), cause: e
      end
    end
  end
end
