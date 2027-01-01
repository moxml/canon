# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- RFC 9162 names the consistency
# proof fields tree_size_1 and tree_size_2

module Canon
  module Cose
    # SCITT (RFC 9942 / RFC 9943) helpers: Signed Statements, Transparent
    # Statements, RFC 9162 inclusion and consistency receipts, and their
    # signing preimages (`Sig_structure` bytes).
    #
    # A SCITT Signed Statement is a `COSE_Sign1_Tagged` whose protected
    # header includes the CWT Claims parameter (label 15) with the Issuer
    # (claim 1) and Subject (claim 2) claims, and identifies the signing
    # key with `kid` (label 4) or an X.509 reference (`x5t` label 34 or
    # `x5chain` label 33). A Transparent Statement carries one or more
    # Receipts in the unprotected `receipts` header (label 394).
    #
    # A receipt is itself a `COSE_Sign1_Tagged` whose protected header
    # carries the `alg` (1), `vds` (395) and CWT Claims (15) parameters,
    # and whose unprotected header carries the `vdp` map (396) with the
    # inclusion (`-1`) or consistency (`-2`) proofs. This module builds
    # and verifies the COSE envelope; Merkle proof math and X.509 trust
    # validation remain the caller's responsibility.
    module Scitt
      # Maximum issuer claim length in characters (RFC 9943 Section 6).
      MAX_ISSUER_LENGTH = 8192

      module_function

      # Builds and signs a SCITT Signed Statement (`COSE_Sign1_Tagged`).
      #
      # @param payload [String] statement payload bytes
      # @param issuer [String] CWT `iss` claim
      # @param subject [String] CWT `sub` claim
      # @param protected_header [Hash] protected header (must include
      #   `alg` label 1 and a key identifier: `kid` label 4, `x5t` label
      #   34 or `x5chain` label 33; must not include label 15)
      # @param private_key [Object] signing key for the backend
      # @param unprotected_header [Hash] unprotected header
      # @param cwt_claims [Hash] additional CWT claims
      # @param detached [Boolean] true for a detached payload
      # @param external_aad [String] external authenticated data
      # @param backend [Object] cryptographic backend
      # @return [String] `COSE_Sign1_Tagged` CBOR bytes
      def signed_statement(payload:, issuer:, subject:, protected_header:,
                           private_key:, unprotected_header: {},
                           cwt_claims: {}, detached: false,
                           external_aad: Cose::EMPTY_BYTES,
                           backend: Backend)
        header = signed_statement_protected_header(
          protected_header, issuer, subject, cwt_claims
        )
        Sign1.create(
          payload: payload,
          protected_header: header,
          unprotected_header: unprotected_header,
          private_key: private_key,
          detached: detached,
          external_aad: external_aad,
          backend: backend,
          tagged: true,
        )
      end

      # The deterministic `Sig_structure` preimage bytes of a SCITT
      # Signed Statement.
      def signed_statement_sig_structure(payload:, issuer:, subject:,
                                         protected_header:,
                                         cwt_claims: {},
                                         external_aad: Cose::EMPTY_BYTES)
        header = signed_statement_protected_header(
          protected_header, issuer, subject, cwt_claims
        )
        Sign1.sig_structure(
          protected_header: header,
          payload: payload,
          external_aad: external_aad,
        )
      end

      # Verifies a SCITT Signed Statement: the required protected
      # headers (CWT Claims with iss/sub, key identifier) and the COSE
      # signature.
      #
      # @return [Canon::Cose::Sign1::VerificationResult]
      def verify_signed_statement(message, public_key: nil,
                                  key_resolver: nil, payload: nil,
                                  external_aad: Cose::EMPTY_BYTES,
                                  backend: Backend)
        decoded = decode_or_invalid_result(message)
        return decoded if decoded.is_a?(Sign1::VerificationResult)

        reason = signed_statement_header_reason(decoded.protected_header)
        if reason
          return Sign1::VerificationResult.new(valid: false, reason: reason,
                                               message: decoded)
        end

        Sign1.verify(
          decoded,
          public_key: public_key,
          key_resolver: key_resolver,
          payload: payload,
          external_aad: external_aad,
          backend: backend,
        )
      end

      # Attaches one or more Receipts to a Signed Statement, producing a
      # Transparent Statement (a `COSE_Sign1_Tagged` whose unprotected
      # header contains `receipts` label 394). The protected header and
      # signature are preserved; the unprotected header is not signed.
      #
      # @param statement [String, Sign1::Message] Signed Statement
      # @param receipts [String, Array<String>] tagged Receipt CBOR
      # @return [String] Transparent Statement CBOR bytes
      def attach_receipts(statement, receipts)
        decoded = statement.is_a?(Sign1::Message) ? statement : Sign1.decode(statement)
        list = (receipts.is_a?(Array) ? receipts : [receipts]).map do |entry|
          bytes = Cose.bytes(entry, "receipt")
          validate_receipt_bytes!(bytes)
          bytes
        end
        existing = receipts_from_message(decoded)
        unprotected = decoded.unprotected_header.merge(
          Cose::HEADER_RECEIPTS => existing + list,
        )
        Cose.check_disjoint_headers!(decoded.protected_header, unprotected)
        Sign1::Message.new(
          protected_bytes: decoded.protected_bytes,
          protected_header: decoded.protected_header,
          unprotected_header: unprotected,
          payload: decoded.payload,
          signature: decoded.signature,
          tagged: true,
        ).to_cbor(tagged: true)
      end

      # Extracts the Receipt CBOR byte strings from a Transparent
      # Statement's unprotected `receipts` header (label 394).
      #
      # @return [Array<String>] tagged Receipt CBOR bytes
      def receipts(message)
        decoded = message.is_a?(Sign1::Message) ? message : Sign1.decode(message)
        receipts_from_message(decoded)
      end

      # Deterministic CBOR of an RFC 9162 inclusion proof content
      # structure: `[tree_size, leaf_index, [hash, ...]]`.
      def inclusion_proof_content(tree_size:, leaf_index:, inclusion_path:)
        validate_tree_size!(tree_size)
        validate_leaf_index!(leaf_index, tree_size)
        path = validate_hash_path(inclusion_path, "inclusion_path")
        Cose.encode_cbor([tree_size, leaf_index, path])
      end

      # Deterministic CBOR of an RFC 9162 consistency proof content
      # structure: `[tree_size_1, tree_size_2, [hash, ...]]`.
      def consistency_proof_content(tree_size_1:, tree_size_2:,
                                    consistency_path:)
        validate_tree_size!(tree_size_1)
        validate_tree_size!(tree_size_2)
        if tree_size_1 > tree_size_2
          raise Error.new("tree_size_1 must not exceed tree_size_2",
                          reason: :invalid_proof)
        end

        path = validate_hash_path(consistency_path, "consistency_path")
        Cose.encode_cbor([tree_size_1, tree_size_2, path])
      end

      # Builds the protected header map for an RFC 9162 inclusion
      # receipt.
      def inclusion_receipt_headers(protected_header:, issuer:, subject:,
                                    tree_size:, leaf_index:, inclusion_path:,
                                    cwt_claims: {})
        header = receipt_protected_header(
          protected_header, issuer, subject, cwt_claims
        )
        proof = inclusion_proof_content(
          tree_size: tree_size,
          leaf_index: leaf_index,
          inclusion_path: inclusion_path,
        )
        [header, { Cose::HEADER_VDP => { Cose::PROOF_INCLUSION => [proof] } }]
      end

      # Builds the protected header map for an RFC 9162 consistency
      # receipt.
      def consistency_receipt_headers(protected_header:, issuer:, subject:,
                                      tree_size_1:, tree_size_2:,
                                      consistency_path:, cwt_claims: {})
        header = receipt_protected_header(
          protected_header, issuer, subject, cwt_claims
        )
        proof = consistency_proof_content(
          tree_size_1: tree_size_1,
          tree_size_2: tree_size_2,
          consistency_path: consistency_path,
        )
        [header, { Cose::HEADER_VDP => { Cose::PROOF_CONSISTENCY => [proof] } }]
      end

      # The deterministic `Sig_structure` preimage bytes of an RFC 9162
      # inclusion receipt.
      def inclusion_receipt_sig_structure(root:, issuer:, subject:,
                                          protected_header:, tree_size:,
                                          leaf_index:, inclusion_path:,
                                          cwt_claims: {},
                                          external_aad: Cose::EMPTY_BYTES)
        header, = inclusion_receipt_headers(
          protected_header: protected_header,
          issuer: issuer,
          subject: subject,
          tree_size: tree_size,
          leaf_index: leaf_index,
          inclusion_path: inclusion_path,
          cwt_claims: cwt_claims,
        )
        Sign1.sig_structure(
          protected_header: header,
          payload: root,
          external_aad: external_aad,
        )
      end

      # The deterministic `Sig_structure` preimage bytes of an RFC 9162
      # consistency receipt.
      def consistency_receipt_sig_structure(newer_root:, issuer:, subject:,
                                            protected_header:, tree_size_1:,
                                            tree_size_2:, consistency_path:,
                                            cwt_claims: {},
                                            external_aad: Cose::EMPTY_BYTES)
        header, = consistency_receipt_headers(
          protected_header: protected_header,
          issuer: issuer,
          subject: subject,
          tree_size_1: tree_size_1,
          tree_size_2: tree_size_2,
          consistency_path: consistency_path,
          cwt_claims: cwt_claims,
        )
        Sign1.sig_structure(
          protected_header: header,
          payload: newer_root,
          external_aad: external_aad,
        )
      end

      # Builds and signs an RFC 9162 inclusion receipt.
      #
      # @param root [String] Merkle Tree Hash (signed payload)
      # @param detached [Boolean] true (default) for a nil payload field
      # @return [String] `COSE_Sign1_Tagged` CBOR bytes
      # rubocop:disable Metrics/ParameterLists -- mirrors the RFC 9942 receipt fields
      def inclusion_receipt(root:, issuer:, subject:, protected_header:,
                            private_key:, tree_size:, leaf_index:,
                            inclusion_path:, cwt_claims: {},
                            unprotected_header: {}, detached: true,
                            external_aad: Cose::EMPTY_BYTES,
                            backend: Backend)
        header, proof_header = inclusion_receipt_headers(
          protected_header: protected_header,
          issuer: issuer,
          subject: subject,
          tree_size: tree_size,
          leaf_index: leaf_index,
          inclusion_path: inclusion_path,
          cwt_claims: cwt_claims,
        )
        Sign1.create(
          payload: root,
          protected_header: header,
          unprotected_header: merge_vdp(unprotected_header, proof_header),
          private_key: private_key,
          detached: detached,
          external_aad: external_aad,
          backend: backend,
          tagged: true,
        )
      end

      # Builds and signs an RFC 9162 consistency receipt.
      #
      # @param newer_root [String] newer Merkle Tree Hash (signed payload)
      # @param detached [Boolean] true (default) for a nil payload field
      # @return [String] `COSE_Sign1_Tagged` CBOR bytes
      def consistency_receipt(newer_root:, issuer:, subject:,
                              protected_header:, private_key:,
                              tree_size_1:, tree_size_2:,
                              consistency_path:, cwt_claims: {},
                              unprotected_header: {}, detached: true,
                              external_aad: Cose::EMPTY_BYTES,
                              backend: Backend)
        header, proof_header = consistency_receipt_headers(
          protected_header: protected_header,
          issuer: issuer,
          subject: subject,
          tree_size_1: tree_size_1,
          tree_size_2: tree_size_2,
          consistency_path: consistency_path,
          cwt_claims: cwt_claims,
        )
        Sign1.create(
          payload: newer_root,
          protected_header: header,
          unprotected_header: merge_vdp(unprotected_header, proof_header),
          private_key: private_key,
          detached: detached,
          external_aad: external_aad,
          backend: backend,
          tagged: true,
        )
      end
      # rubocop:enable Metrics/ParameterLists

      # Verifies a SCITT or COSE receipt envelope: protected headers
      # (`alg`, `vds` = 1, CWT Claims, key identifier), the `vdp` proof
      # structure, and the COSE signature. The Merkle proof itself is
      # only structurally validated.
      #
      # @param root [String, nil] Merkle Tree Hash for a detached receipt
      # @return [Canon::Cose::Sign1::VerificationResult]
      def verify_receipt(receipt, public_key: nil, key_resolver: nil,
                         root: nil, external_aad: Cose::EMPTY_BYTES,
                         backend: Backend)
        decoded = decode_or_invalid_result(receipt)
        return decoded if decoded.is_a?(Sign1::VerificationResult)

        reason = receipt_header_reason(decoded)
        if reason
          return Sign1::VerificationResult.new(valid: false, reason: reason,
                                               message: decoded)
        end

        Sign1.verify(
          decoded,
          public_key: public_key,
          key_resolver: key_resolver,
          payload: root,
          external_aad: external_aad,
          backend: backend,
        )
      end

      def signed_statement_protected_header(protected_header, issuer, subject,
                                            cwt_claims)
        header = hash_header(protected_header)
        if header.key?(Cose::HEADER_CWT_CLAIMS)
          raise Error.new(
            "protected_header must not include CWT Claims (label 15); " \
            "use issuer:/subject:/cwt_claims:",
            reason: :duplicate_header_label,
          )
        end

        header = header.merge(
          Cose::HEADER_CWT_CLAIMS => cwt_claims_map(issuer, subject, cwt_claims),
        )
        reason = signed_statement_header_reason(header)
        if reason
          raise Error.new("invalid SCITT protected header: #{reason}",
                          reason: reason)
        end

        header
      end

      def receipt_protected_header(protected_header, issuer, subject, cwt_claims)
        header = signed_statement_protected_header(
          protected_header, issuer, subject, cwt_claims
        )
        if header.key?(Cose::HEADER_VDS)
          raise Error.new(
            "protected_header must not include vds (label 395)",
            reason: :duplicate_header_label,
          )
        end

        header.merge(Cose::HEADER_VDS => Cose::VDS_RFC9162_SHA256)
      end

      def cwt_claims_map(issuer, subject, extra)
        unless extra.is_a?(Hash)
          raise Error.new("cwt_claims must be a Hash", reason: :invalid_input)
        end

        validate_cwt_text!(issuer, "issuer", max: MAX_ISSUER_LENGTH)
        validate_cwt_text!(subject, "subject")
        claims = extra.dup
        if claims.key?(Cose::CWT_ISS) && claims[Cose::CWT_ISS] != issuer
          raise Error.new("cwt_claims issuer does not match issuer:",
                          reason: :invalid_cwt_claims)
        end
        if claims.key?(Cose::CWT_SUB) && claims[Cose::CWT_SUB] != subject
          raise Error.new("cwt_claims subject does not match subject:",
                          reason: :invalid_cwt_claims)
        end

        claims = claims.except(Cose::CWT_ISS, Cose::CWT_SUB)
        { Cose::CWT_ISS => issuer, Cose::CWT_SUB => subject }.merge(claims)
      end

      def validate_cwt_text!(value, label, max: nil)
        unless value.is_a?(String) && value.encoding != Encoding::ASCII_8BIT &&
            value.valid_encoding? && !value.empty?
          raise Error.new("#{label} must be a non-empty UTF-8 String",
                          reason: :invalid_cwt_claims)
        end
        return unless max && value.length > max

        raise Error.new("#{label} exceeds #{max} characters",
                        reason: :invalid_issuer_length)
      end

      def signed_statement_header_reason(header)
        claims = header[Cose::HEADER_CWT_CLAIMS]
        return :missing_cwt_claims unless claims.is_a?(Hash)

        issuer = claims[Cose::CWT_ISS]
        return :invalid_cwt_claims unless valid_cwt_text?(issuer)
        return :invalid_issuer_length if issuer.length > MAX_ISSUER_LENGTH

        subject = claims[Cose::CWT_SUB]
        return :invalid_cwt_claims unless valid_cwt_text?(subject)

        identity_key_reason(header)
      end

      def valid_cwt_text?(value)
        value.is_a?(String) && value.encoding != Encoding::ASCII_8BIT &&
          value.valid_encoding? && !value.empty?
      end

      def identity_key_reason(header)
        if header.key?(Cose::HEADER_KID)
          kid = header[Cose::HEADER_KID]
          return :invalid_key_identifier unless kid.is_a?(String) &&
            kid.encoding == Encoding::ASCII_8BIT

          return nil
        end
        return nil if header.key?(Cose::HEADER_X5T) ||
          header.key?(Cose::HEADER_X5CHAIN)

        :missing_key_identifier
      end

      def receipt_header_reason(message)
        reason = signed_statement_header_reason(message.protected_header)
        return reason if reason

        vds = message.protected_header[Cose::HEADER_VDS]
        return :missing_vds if vds.nil?
        return :unsupported_vds unless vds == Cose::VDS_RFC9162_SHA256

        validate_receipt_vdp!(message.unprotected_header[Cose::HEADER_VDP])
      end

      def validate_receipt_vdp!(vdp)
        return :missing_vdp unless vdp.is_a?(Hash)

        inclusion = vdp[Cose::PROOF_INCLUSION]
        consistency = vdp[Cose::PROOF_CONSISTENCY]
        return :invalid_vdp if inclusion.nil? && consistency.nil?
        return :invalid_vdp unless inclusion.nil? || consistency.nil?

        if inclusion
          validate_proof_entries!(inclusion, :inclusion)
        else
          validate_proof_entries!(consistency, :consistency)
        end
      end

      def validate_proof_entries!(entries, kind)
        return :invalid_vdp unless entries.is_a?(Array) && !entries.empty?

        entries.each do |entry|
          return :invalid_proof unless entry.is_a?(String)

          reason = proof_entry_reason(entry, kind)
          return reason if reason
        end
        nil
      end

      def proof_entry_reason(bytes, kind)
        parsed = Cbor.parse(bytes)
        return :invalid_proof unless parsed.is_a?(::Canon::Cbor::ArrayValue) &&
          parsed.items.length == 3

        first, second, path = parsed.items
        return :invalid_proof unless integer_item?(first) &&
          integer_item?(second)
        return :invalid_proof unless byte_string_array?(path)

        size_a = integer_item_value(first)
        size_b = integer_item_value(second)
        if kind == :inclusion
          return :invalid_proof unless size_a >= 1 && size_b < size_a
        else
          return :invalid_proof unless size_a.between?(1, size_b)
        end
        nil
      rescue ::Canon::CborError
        :invalid_proof
      end

      def integer_item?(item)
        item.is_a?(::Canon::Cbor::UnsignedValue) ||
          item.is_a?(::Canon::Cbor::NegativeValue)
      end

      def integer_item_value(item)
        item.is_a?(::Canon::Cbor::NegativeValue) ? -1 - item.argument : item.argument
      end

      def byte_string_array?(value)
        value.is_a?(::Canon::Cbor::ArrayValue) &&
          value.items.all?(::Canon::Cbor::BytesValue)
      end

      def validate_tree_size!(value)
        unless value.is_a?(Integer) && value.positive?
          raise Error.new("tree_size must be a positive Integer",
                          reason: :invalid_proof)
        end
      end

      def validate_leaf_index!(value, tree_size)
        unless value.is_a?(Integer) && value >= 0 && value < tree_size
          raise Error.new("leaf_index must be an Integer in 0...tree_size",
                          reason: :invalid_proof)
        end
      end

      def validate_hash_path(path, label)
        unless path.is_a?(Array)
          raise Error.new("#{label} must be an Array of 32-byte hashes",
                          reason: :invalid_proof)
        end

        path.map do |hash|
          unless hash.is_a?(String) && hash.bytesize == 32
            raise Error.new("#{label} entries must be 32-byte Strings",
                            reason: :invalid_proof)
          end

          hash.b
        end
      end

      def validate_receipt_bytes!(bytes)
        decoded = Sign1.decode(bytes)
        unless decoded.tagged?
          raise Error.new("a Receipt must be a COSE_Sign1_Tagged",
                          reason: :invalid_receipt)
        end
      rescue Error => e
        raise Error.new("invalid Receipt: #{e.message}",
                        reason: :invalid_receipt), cause: e
      end

      def receipts_from_message(message)
        value = message.unprotected_header[Cose::HEADER_RECEIPTS]
        return [] if value.nil?
        unless value.is_a?(Array) && value.all?(String)
          raise Error.new("unprotected receipts header must be an Array of " \
                          "byte strings", reason: :invalid_receipts)
        end

        value.map(&:b)
      end

      def merge_vdp(unprotected_header, proof_header)
        header = hash_header(unprotected_header)
        if header.key?(Cose::HEADER_VDP)
          raise Error.new("unprotected_header must not include vdp (label 396)",
                          reason: :duplicate_header_label)
        end

        header.merge(proof_header)
      end

      def hash_header(value)
        return {} if value.nil?
        unless value.is_a?(Hash)
          raise Error.new("header must be a Hash; got #{value.class}",
                          reason: :invalid_header)
        end

        value
      end

      def decode_or_invalid_result(message)
        return message if message.is_a?(Sign1::Message)

        Sign1.decode(message)
      rescue Error => e
        Sign1::VerificationResult.new(valid: false, reason: e.reason)
      end

      private_class_method :signed_statement_protected_header,
                           :receipt_protected_header, :cwt_claims_map,
                           :validate_cwt_text!, :signed_statement_header_reason,
                           :valid_cwt_text?, :identity_key_reason,
                           :receipt_header_reason, :validate_receipt_vdp!,
                           :validate_proof_entries!, :proof_entry_reason,
                           :integer_item?, :integer_item_value,
                           :byte_string_array?, :validate_tree_size!,
                           :validate_leaf_index!, :validate_hash_path,
                           :validate_receipt_bytes!, :receipts_from_message,
                           :merge_vdp, :hash_header, :decode_or_invalid_result
    end
  end
end

# rubocop:enable Naming/VariableNumber
