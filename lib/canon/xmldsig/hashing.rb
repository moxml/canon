# frozen_string_literal: true

module Canon
  module Xmldsig
    # Digest-algorithm resolution and output encoding shared by the
    # Reference digest, the SignedInfo digest and the RFC 7638 JWK
    # thumbprint.
    module Hashing
      module_function

      # Resolve an algorithm name (:sha256, "SHA-256", :sha384, :sha512,
      # :sha1) or an XMLDSig DigestMethod URI to the OpenSSL digest name.
      def algorithm_name(algorithm)
        text = algorithm.to_s
        return DIGEST_ALGORITHMS[text] if DIGEST_ALGORITHMS.key?(text)

        name = text.downcase.delete("-_")
        return name if DIGEST_METHOD_URIS.key?(name)

        raise Canon::Error, "Unsupported digest algorithm: #{algorithm.inspect}"
      end

      # The raw digest bytes of +octets+ under the resolved algorithm.
      def raw(octets, algorithm)
        ::OpenSSL::Digest.digest(algorithm_name(algorithm), octets)
      end

      # Encode raw digest bytes as :hex (default), :base64 (the XMLDSig
      # DigestValue form) or :binary.
      def encode(bytes, encoding = :hex)
        case encoding.to_s
        when "hex" then bytes.unpack1("H*")
        when "base64" then [bytes].pack("m0")
        when "binary", "raw" then bytes
        else
          raise Canon::Error, "Unsupported digest encoding: #{encoding.inspect}"
        end
      end
    end
  end
end
