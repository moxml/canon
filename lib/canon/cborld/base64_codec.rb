# frozen_string_literal: true

module Canon
  module Cborld
    # Strict standard and URL-safe base64 helpers for the codecs.
    #
    # Canon does not depend on the `base64` bundled gem (Ruby 3.4+
    # dropped it from the default gems); Ruby's `pack("m0")` /
    # `unpack1("m0")` provide strict padded base64 in core.
    module Base64Codec
      BASE64URL_RE = /\A[A-Za-z0-9_-]*\z/

      module_function

      # Encodes bytes as standard base64 with padding (base64pad).
      #
      # @param bytes [String]
      # @return [String]
      def encode(bytes)
        [bytes.b].pack("m0")
      end

      # Decodes standard padded base64 strictly.
      #
      # @param text [String]
      # @return [String, nil] the decoded bytes, or nil when malformed
      def decode(text)
        return nil unless text.is_a?(String)

        text.unpack1("m0")
      rescue ArgumentError
        nil
      end

      # Encodes bytes as base64url without padding (multibase `u`).
      #
      # @param bytes [String]
      # @return [String]
      def encode_urlsafe_nopad(bytes)
        encode(bytes).tr("+/", "-_").delete("=")
      end

      # Decodes base64url without padding strictly.
      #
      # @param text [String]
      # @return [String, nil] the decoded bytes, or nil when malformed
      def decode_urlsafe_nopad(text)
        return nil unless text.is_a?(String)
        return nil unless BASE64URL_RE.match?(text)

        remainder = text.length % 4
        return nil if remainder == 1

        padded = text.tr("-_", "+/") + ("=" * ((4 - remainder) % 4))
        decode(padded)
      end
    end
  end
end
