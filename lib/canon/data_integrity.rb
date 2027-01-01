# frozen_string_literal: true

require "openssl"

module Canon
  # W3C Data Integrity proof preimages and verification (moxml/canon#523).
  #
  # Implements the proof configuration, transformation, hashing, proof
  # serialization and verification algorithms of:
  #
  # * W3C Data Integrity EdDSA Cryptosuites v1.0: `eddsa-jcs-2022` and
  #   `eddsa-rdfc-2022` (RFC 8032 Ed25519 over SHA-256, base58-btc
  #   Multibase proofValue).
  # * W3C Quantum-Resistant Cryptosuites (TR v1.0 and editor's draft):
  #   `mldsa44-jcs-2024`, `mldsa44-rdfc-2024`,
  #   `mldsa65-jcs-2024`, `mldsa65-rdfc-2024`,
  #   `mldsa87-jcs-2024`, `mldsa87-rdfc-2024`,
  #   `slhdsa128-jcs-2024`, `slhdsa128-rdfc-2024`,
  #   `slhdsa192-jcs-2024`, `slhdsa192-rdfc-2024`,
  #   `slhdsa256-jcs-2024`, `slhdsa256-rdfc-2024`
  #   (FIPS 204 ML-DSA / FIPS 205 SLH-DSA over SHA-256/SHA-384/SHA-512
  #   by claimed security category, base64-url-nopad Multibase
  #   proofValue).
  #
  # The signed bytes are always `proofConfigHash || transformedDocumentHash`
  # (SHA-256/384/512 with the suite's hash): the proof configuration
  # clones the proof options, carries the unsecured document's `@context`
  # where the suite requires it, and is canonicalized with JCS (RFC
  # 8785 via {Canon::AgentPayload}) or RDFC-1.0 (via {Canon::Jsonld} and
  # {Canon::Rdfc::Canonicalizer} with the suite's hash algorithm).
  # Remote JSON-LD contexts are never fetched: supply them in `contexts:`
  # (or an explicit `resolver:`), as everywhere else in canon.
  #
  # Cryptography goes through a pluggable backend: the default
  # {Canon::DataIntegrity::Crypto} module uses OpenSSL 3.5+ (Ed25519,
  # ML-DSA-44/65/87, SLH-DSA-SHA2-128s/192s/256s). Pass `crypto:` with
  # an object providing `sign(algorithm, data, private_key)` and
  # `verify(algorithm, data, signature, public_key)` to plug in another
  # backend (for example a HSM or a platform crypto library whose key
  # objects are not OpenSSL keys).
  module DataIntegrity
    autoload :Crypto, "canon/data_integrity/crypto"
    autoload :Multibase, "canon/data_integrity/multibase"

    # Raised for malformed inputs, unsupported suites and proof
    # construction errors.
    class Error < ::Canon::Error
      # One of :unsupported_cryptosuite, :unsupported_algorithm,
      # :invalid_input, :invalid_proof, :invalid_proof_configuration,
      # :invalid_datetime, :invalid_proof_value, :invalid_multikey,
      # :invalid_key, :missing_key, :malformed_json,
      # :canonicalization_error, :crypto_error.
      attr_reader :reason

      def initialize(message, reason: :invalid_input)
        @reason = reason
        super(message)
      end
    end

    # Suite metadata. `canonicalization` is :jcs or :rdfc; `digest` is
    # the OpenSSL SHA-2 name (used for both hashData and the RDFC hash
    # parameter); `proof_encoding` is the Multibase alphabet of the
    # proofValue; `multikey_prefix` is the hex multicodec prefix of the
    # Multikey public key in the verificationMethod did:key URL.
    SUITES = {
      "eddsa-jcs-2022" => {
        name: "eddsa-jcs-2022", canonicalization: :jcs, digest: "SHA256",
        algorithm: :ed25519, signature_size: 64, hash_size: 32,
        proof_encoding: :base58btc, multikey_prefix: "ed01",
        auto_context: false
      }.freeze,
      "eddsa-rdfc-2022" => {
        name: "eddsa-rdfc-2022", canonicalization: :rdfc, digest: "SHA256",
        algorithm: :ed25519, signature_size: 64, hash_size: 32,
        proof_encoding: :base58btc, multikey_prefix: "ed01",
        auto_context: true
      }.freeze,
      "mldsa44-jcs-2024" => {
        name: "mldsa44-jcs-2024", canonicalization: :jcs, digest: "SHA256",
        algorithm: :mldsa44, signature_size: 2420, hash_size: 32,
        proof_encoding: :base64url, multikey_prefix: "9024",
        auto_context: true
      }.freeze,
      "mldsa44-rdfc-2024" => {
        name: "mldsa44-rdfc-2024", canonicalization: :rdfc, digest: "SHA256",
        algorithm: :mldsa44, signature_size: 2420, hash_size: 32,
        proof_encoding: :base64url, multikey_prefix: "9024",
        auto_context: true
      }.freeze,
      "mldsa65-jcs-2024" => {
        name: "mldsa65-jcs-2024", canonicalization: :jcs, digest: "SHA384",
        algorithm: :mldsa65, signature_size: 3309, hash_size: 48,
        proof_encoding: :base64url, multikey_prefix: "9124",
        auto_context: true
      }.freeze,
      "mldsa65-rdfc-2024" => {
        name: "mldsa65-rdfc-2024", canonicalization: :rdfc, digest: "SHA384",
        algorithm: :mldsa65, signature_size: 3309, hash_size: 48,
        proof_encoding: :base64url, multikey_prefix: "9124",
        auto_context: true
      }.freeze,
      "mldsa87-jcs-2024" => {
        name: "mldsa87-jcs-2024", canonicalization: :jcs, digest: "SHA512",
        algorithm: :mldsa87, signature_size: 4627, hash_size: 64,
        proof_encoding: :base64url, multikey_prefix: "9224",
        auto_context: true
      }.freeze,
      "mldsa87-rdfc-2024" => {
        name: "mldsa87-rdfc-2024", canonicalization: :rdfc, digest: "SHA512",
        algorithm: :mldsa87, signature_size: 4627, hash_size: 64,
        proof_encoding: :base64url, multikey_prefix: "9224",
        auto_context: true
      }.freeze,
      "slhdsa128-jcs-2024" => {
        name: "slhdsa128-jcs-2024", canonicalization: :jcs, digest: "SHA256",
        algorithm: :slhdsa128, signature_size: 7856, hash_size: 32,
        proof_encoding: :base64url, multikey_prefix: "a024",
        auto_context: true
      }.freeze,
      "slhdsa128-rdfc-2024" => {
        name: "slhdsa128-rdfc-2024", canonicalization: :rdfc, digest: "SHA256",
        algorithm: :slhdsa128, signature_size: 7856, hash_size: 32,
        proof_encoding: :base64url, multikey_prefix: "a024",
        auto_context: true
      }.freeze,
      "slhdsa192-jcs-2024" => {
        name: "slhdsa192-jcs-2024", canonicalization: :jcs, digest: "SHA384",
        algorithm: :slhdsa192, signature_size: 16_224, hash_size: 48,
        proof_encoding: :base64url, multikey_prefix: "a424",
        auto_context: true
      }.freeze,
      "slhdsa192-rdfc-2024" => {
        name: "slhdsa192-rdfc-2024", canonicalization: :rdfc, digest: "SHA384",
        algorithm: :slhdsa192, signature_size: 16_224, hash_size: 48,
        proof_encoding: :base64url, multikey_prefix: "a424",
        auto_context: true
      }.freeze,
      "slhdsa256-jcs-2024" => {
        name: "slhdsa256-jcs-2024", canonicalization: :jcs, digest: "SHA512",
        algorithm: :slhdsa256, signature_size: 29_792, hash_size: 64,
        proof_encoding: :base64url, multikey_prefix: "a824",
        auto_context: true
      }.freeze,
      "slhdsa256-rdfc-2024" => {
        name: "slhdsa256-rdfc-2024", canonicalization: :rdfc, digest: "SHA512",
        algorithm: :slhdsa256, signature_size: 29_792, hash_size: 64,
        proof_encoding: :base64url, multikey_prefix: "a824",
        auto_context: true
      }.freeze,
    }.freeze

    # Result of {verify_proof}. `verified_document` is the unsecured
    # document (proof removed) when verification succeeded, nil otherwise.
    class VerificationResult
      attr_reader :cryptosuite, :verified_document, :proof_configuration,
                  :transformed_document, :hash_data, :proof_bytes, :reason

      def initialize(verified:, cryptosuite:, verified_document: nil,
                     proof_configuration: nil, transformed_document: nil,
                     hash_data: nil, proof_bytes: nil, reason: nil)
        @verified = verified
        @cryptosuite = cryptosuite
        @verified_document = verified_document
        @proof_configuration = proof_configuration
        @transformed_document = transformed_document
        @hash_data = hash_data
        @proof_bytes = proof_bytes
        @reason = reason
      end

      def verified?
        @verified
      end

      def ==(other)
        other.is_a?(VerificationResult) &&
          other.verified? == @verified &&
          other.cryptosuite == @cryptosuite &&
          other.verified_document == @verified_document &&
          other.reason == @reason
      end
      alias eql? ==

      def hash
        [self.class, @verified, @cryptosuite, @verified_document, @reason].hash
      end
    end

    module_function

    # The supported cryptosuite identifiers.
    #
    # @return [Array<String>]
    def supported_cryptosuites
      SUITES.keys
    end

    # True when +name+ is a supported cryptosuite identifier.
    def supported_cryptosuite?(name)
      SUITES.key?(name.to_s)
    end

    # Canonical proof configuration for +proof_options+ against
    # +document+ (the unsecured document).
    #
    # @param document [Hash, String] the unsecured JSON/JSON-LD document
    # @param proof_options [Hash] proof options without `proofValue`
    #   (String or Symbol keys)
    # @param cryptosuite [String, nil] the cryptosuite identifier; taken
    #   from `proof_options["cryptosuite"]` when nil
    # @param contexts [Hash] static offline JSON-LD context map
    # @param resolver [Proc, nil] explicit JSON-LD context resolver
    # @param base [String, nil] document base IRI
    # @return [String] canonical proof configuration (JCS text or
    #   canonical N-Quads)
    def proof_configuration(document, proof_options, cryptosuite: nil,
                            contexts: {}, resolver: nil, base: nil)
      doc = unsecured_document(document)
      options = stringify_options(proof_options)
      suite = suite_for(cryptosuite || options["cryptosuite"])
      config = build_proof_configuration(doc, options, suite)
      canonicalize(config, suite, contexts: contexts, resolver: resolver,
                                  base: base)
    end

    # Canonical transformed document (the unsecured document after JCS
    # or RDFC-1.0 per the suite).
    #
    # @param document [Hash, String] the unsecured JSON/JSON-LD document
    # @param cryptosuite [String] the cryptosuite identifier
    # @return [String] JCS text or canonical N-Quads
    def transformed_document(document, cryptosuite:, contexts: {},
                             resolver: nil, base: nil)
      doc = unsecured_document(document)
      suite = suite_for(cryptosuite)
      canonicalize(doc, suite, contexts: contexts, resolver: resolver,
                               base: base)
    end

    # The signing preimage bytes: `proofConfigHash ||
    # transformedDocumentHash`.
    #
    # @param document [Hash, String] the unsecured JSON/JSON-LD document
    # @param proof_options [Hash] proof options without `proofValue`
    # @return [String] binary hashData (64/96/128 bytes by hash)
    def hash_data(document, proof_options, cryptosuite: nil, contexts: {},
                  resolver: nil, base: nil)
      doc = unsecured_document(document)
      options = stringify_options(proof_options)
      suite = suite_for(cryptosuite || options["cryptosuite"])
      config = build_proof_configuration(doc, options, suite)
      proof_bytes = canonicalize(config, suite, contexts: contexts,
                                                resolver: resolver, base: base)
      doc_bytes = canonicalize(doc, suite, contexts: contexts,
                                           resolver: resolver, base: base)
      digest(suite, proof_bytes) + digest(suite, doc_bytes)
    end

    # The lowercase hex form of {hash_data}.
    def hash_data_hex(document, proof_options, cryptosuite: nil, contexts: {},
                      resolver: nil, base: nil)
      hash_data(document, proof_options, cryptosuite: cryptosuite,
                                         contexts: contexts,
                                         resolver: resolver, base: base)
        .unpack1("H*")
    end

    # Alias for {hash_data}: the bytes that are signed and verified.
    def preimage(document, proof_options, cryptosuite: nil, contexts: {},
                 resolver: nil, base: nil)
      hash_data(document, proof_options, cryptosuite: cryptosuite,
                                         contexts: contexts,
                                         resolver: resolver, base: base)
    end

    # Creates a Data Integrity proof for an unsecured document.
    #
    # @param document [Hash, String] the unsecured JSON/JSON-LD document
    # @param proof_options [Hash] the proof options (without
    #   proofValue): `type`, `cryptosuite`, `created` (optional),
    #   `verificationMethod`, `proofPurpose`, ...
    # @param private_key [OpenSSL::PKey::PKey, String] the signing key
    #   (key object, multibase private key, or raw seed/private bytes)
    # @param cryptosuite [String, nil] cryptosuite identifier (must
    #   match `proof_options["cryptosuite"]` when both are given)
    # @param contexts [Hash] static offline JSON-LD context map
    # @param resolver [Proc, nil] explicit JSON-LD context resolver
    # @param base [String, nil] document base IRI
    # @param crypto [Object, nil] cryptography backend (defaults to
    #   {Crypto})
    # @return [Hash] a new proof Hash including `proofValue` (the input
    #   hashes are not mutated)
    def create_proof(document, proof_options, private_key:, cryptosuite: nil,
                     contexts: {}, resolver: nil, base: nil, crypto: nil)
      backend = crypto || Crypto
      doc = unsecured_document(document)
      suite = create_suite_for(proof_options, cryptosuite)
      proof = stringify_options(proof_options).dup
      proof.delete("proofValue")
      validate_proof_type!(proof, suite)
      validate_created!(proof)
      if suite[:canonicalization] == :jcs && doc.key?("@context")
        proof["@context"] = doc["@context"]
      end

      config = build_proof_configuration(doc, proof, suite)
      proof_bytes = canonicalize(config, suite, contexts: contexts,
                                                resolver: resolver, base: base)
      doc_bytes = canonicalize(doc, suite, contexts: contexts,
                                           resolver: resolver, base: base)
      data = digest(suite, proof_bytes) + digest(suite, doc_bytes)
      signature = backend.sign(suite[:algorithm], data, private_key)
      unless signature.is_a?(String) &&
          signature.bytesize == suite[:signature_size]
        raise Error.new(
          "signature from backend has wrong size: #{signature.to_s.bytesize} " \
          "bytes (expected #{suite[:signature_size]} for #{suite[:name]})",
          reason: :crypto_error,
        )
      end

      proof["proofValue"] = Multibase.encode(signature, suite[:proof_encoding])
      proof
    end

    # Verifies the proof on a secured document.
    #
    # Accepts a JSON text or parsed Hash document. The verification key
    # is taken from +public_key+ when given, otherwise resolved by
    # +key_resolver+ or extracted from a `did:key:` verificationMethod
    # (Multikey multibase).
    #
    # @param document [Hash, String] the secured document
    # @param public_key [OpenSSL::PKey::PKey, String, nil] explicit
    #   verification key (OpenSSL key, multibase Multikey, or raw bytes)
    # @param key_resolver [Proc, nil] callable taking the
    #   verificationMethod URL and returning a key object, multibase
    #   string, or raw bytes
    # @param contexts [Hash] static offline JSON-LD context map
    # @param resolver [Proc, nil] explicit JSON-LD context resolver
    # @param base [String, nil] document base IRI
    # @param crypto [Object, nil] cryptography backend (defaults to
    #   {Crypto})
    # @return [VerificationResult] verified? plus the preimage artifacts;
    #   tampered documents/options yield verified? false
    # @raise [Error] for malformed documents, unsupported suites or
    #   missing keys
    def verify_proof(document, public_key: nil, key_resolver: nil,
                     contexts: {}, resolver: nil, base: nil, crypto: nil)
      backend = crypto || Crypto
      secured = normalize_document(document)
      proof = secured["proof"]
      unless proof.is_a?(Hash)
        raise Error.new("secured document has no proof object",
                        reason: :invalid_proof)
      end

      suite = suite_for(proof["cryptosuite"])
      options = stringify_options(proof).except("proofValue")
      validate_proof_type!(options, suite)
      validate_created!(options)
      unsecured = secured.except("proof")
      proof_bytes = decode_proof_value(proof["proofValue"], suite)

      if suite[:name] == "eddsa-jcs-2022" && options.key?("@context")
        unless context_prefix_matches?(secured, options)
          return VerificationResult.new(
            verified: false, cryptosuite: suite[:name],
            reason: :context_prefix_mismatch
          )
        end

        unsecured = unsecured.merge("@context" => options["@context"])
      end

      config = build_proof_configuration(unsecured, options, suite)
      proof_bytes_canon = canonicalize(config, suite, contexts: contexts,
                                                      resolver: resolver,
                                                      base: base)
      doc_bytes = canonicalize(unsecured, suite, contexts: contexts,
                                                 resolver: resolver, base: base)
      data = digest(suite, proof_bytes_canon) + digest(suite, doc_bytes)
      key = resolve_verification_key(suite, options["verificationMethod"],
                                     public_key, key_resolver)
      verified = if proof_bytes.bytesize == suite[:signature_size]
                   backend.verify(suite[:algorithm], data, proof_bytes, key)
                 else
                   false
                 end
      verified = verified == true
      VerificationResult.new(
        verified: verified, cryptosuite: suite[:name],
        verified_document: verified ? unsecured : nil,
        proof_configuration: proof_bytes_canon,
        transformed_document: doc_bytes, hash_data: data,
        proof_bytes: proof_bytes,
        reason: verified ? nil : :verification_failed
      )
    end

    # Decodes a `did:key:` or Multikey multibase public key into an
    # OpenSSL::PKey (choosing the algorithm from the multicodec prefix).
    #
    # @param multikey [String] multibase Multikey or did:key URL
    # @return [OpenSSL::PKey::PKey]
    def public_key_from_multikey(multikey)
      text = multikey.is_a?(String) ? multikey : nil
      unless text
        raise Error.new("multikey must be a String",
                        reason: :invalid_multikey)
      end

      text = text.delete_prefix("did:key:").split("#", 2).first if text.start_with?("did:key:")
      decoded = begin
        Multibase.decode(text)
      rescue Error => e
        raise Error.new("invalid multikey: #{e.message}",
                        reason: :invalid_multikey), cause: e
      end
      split = Crypto.multikey_public_bytes(decoded)
      unless split
        raise Error.new("unrecognised Multikey multicodec prefix or size",
                        reason: :invalid_multikey)
      end

      Crypto.load_public_key(split[0], split[1])
    end

    # True when +value+ is a valid XML Schema 1.1 dateTime lexical form.
    #
    # @param value [Object] candidate value
    # @return [Boolean]
    def valid_xsd_datetime?(value)
      return false unless value.is_a?(String)

      match = /\A(-?\d{4,})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})
               (\.\d+)?(?:Z|[+-]\d{2}:\d{2})?\z/x.match(value)
      return false unless match

      year = match[1].to_i
      month = match[2].to_i
      day = match[3].to_i
      hour = match[4].to_i
      minute = match[5].to_i
      second = match[6].to_i
      fraction = match[7]
      return false unless month.between?(1, 12)
      return false unless day.between?(1, days_in_month(year, month))
      return false unless minute.between?(0, 59) && second.between?(0, 59)

      if hour == 24
        return false unless minute.zero? && second.zero?
        return false if fraction&.match?(/[1-9]/)
      else
        return false unless hour.between?(0, 23)
      end

      tz = value[/[+-](\d{2}):(\d{2})\z/]
      if tz
        tz_hour = tz[1, 2].to_i
        tz_minute = tz[4, 2].to_i
        return false unless tz_hour.between?(0, 14) && tz_minute.between?(0, 59)
        return false if tz_hour == 14 && !tz_minute.zero?
      end
      true
    end

    # Builds the proof configuration: validates type/cryptosuite/created,
    # sets `@context` from the unsecured document where the suite
    # requires it (RDFC and the 2024 quantum suites), and drops any
    # proofValue.
    def build_proof_configuration(document, proof_options, suite)
      config = proof_options.dup
      config.delete("proofValue")
      validate_proof_type!(config, suite)
      validate_created!(config)
      if suite[:auto_context] && document.key?("@context")
        config["@context"] = document["@context"]
      end
      config
    end

    def canonicalize(document, suite, contexts:, resolver:, base:)
      case suite[:canonicalization]
      when :jcs
        Canon::AgentPayload.jcs_preimage(document)
      when :rdfc
        rdfc_canonicalize(document, suite, contexts: contexts,
                                           resolver: resolver, base: base)
      else
        raise Error.new(
          "unsupported canonicalization: #{suite[:canonicalization].inspect}",
          reason: :unsupported_cryptosuite,
        )
      end
    rescue Error
      raise
    rescue Canon::Error => e
      raise Error.new("canonicalization failed: #{e.message}",
                      reason: :canonicalization_error), cause: e
    end

    def rdfc_canonicalize(document, suite, contexts:, resolver:, base:)
      text = document.is_a?(String) ? document : Canon::JsonParsing.generate(document)
      dataset = Canon::Jsonld.expand(text, contexts: contexts,
                                           resolver: resolver, base: base)
      quads, = Canon::Rdfc::Canonicalizer.canonicalize_dataset(
        dataset, digest_algorithm: suite[:digest]
      )
      Canon::Rdfc::NQuads.serialize(Canon::Rdfc::Dataset.new(quads))
    end

    def digest(suite, bytes)
      OpenSSL::Digest.new(suite[:digest]).digest(bytes)
    end

    def suite_for(name)
      suite = SUITES[name.to_s]
      unless suite
        raise Error.new("unsupported cryptosuite: #{name.inspect}",
                        reason: :unsupported_cryptosuite)
      end

      suite
    end

    def create_suite_for(proof_options, cryptosuite)
      options = stringify_options(proof_options)
      suite_name = options["cryptosuite"] || cryptosuite
      if suite_name.nil?
        raise Error.new("cryptosuite is required",
                        reason: :invalid_proof_configuration)
      end

      if cryptosuite && options["cryptosuite"] &&
          cryptosuite.to_s != options["cryptosuite"]
        raise Error.new(
          "cryptosuite #{cryptosuite.inspect} does not match proof option " \
          "#{options['cryptosuite'].inspect}",
          reason: :invalid_proof_configuration,
        )
      end

      suite_for(suite_name)
    end

    def validate_proof_type!(config, suite)
      unless config["type"] == "DataIntegrityProof"
        raise Error.new(
          "proof type must be DataIntegrityProof; got #{config['type'].inspect}",
          reason: :invalid_proof_configuration,
        )
      end
      unless config["cryptosuite"] == suite[:name]
        raise Error.new(
          "proof cryptosuite must be #{suite[:name]}; got " \
          "#{config['cryptosuite'].inspect}",
          reason: :invalid_proof_configuration,
        )
      end
    end

    def validate_created!(config)
      return unless config.key?("created")
      return if valid_xsd_datetime?(config["created"])

      raise Error.new(
        "proof created value is not a valid XML Schema dateTime: " \
        "#{config['created'].inspect}",
        reason: :invalid_datetime,
      )
    end

    def decode_proof_value(proof_value, suite)
      unless proof_value.is_a?(String) && !proof_value.empty?
        raise Error.new("proof has no proofValue string",
                        reason: :invalid_proof_value)
      end

      expected = suite[:proof_encoding] == :base58btc ? "z" : "u"
      unless proof_value.start_with?(expected)
        raise Error.new(
          "proofValue for #{suite[:name]} must use multibase prefix " \
          "#{expected.inspect}",
          reason: :invalid_proof_value,
        )
      end

      begin
        Multibase.decode(proof_value)
      rescue Error => e
        raise Error.new("invalid proofValue: #{e.message}",
                        reason: :invalid_proof_value), cause: e
      end
    end

    def resolve_verification_key(suite, verification_method, public_key,
                                 key_resolver)
      return public_key unless public_key.nil?

      if key_resolver
        key = key_resolver.call(verification_method)
        if key.nil?
          raise Error.new("key resolver returned nil for " \
                          "#{verification_method.inspect}",
                          reason: :missing_key)
        end

        return key
      end

      unless verification_method.is_a?(String) &&
          verification_method.start_with?("did:key:")
        raise Error.new(
          "cannot resolve verificationMethod #{verification_method.inspect} " \
          "without public_key: or key_resolver:",
          reason: :missing_key,
        )
      end

      rest = verification_method.delete_prefix("did:key:")
      multibase, fragment = rest.split("#", 2)
      if fragment && !fragment.empty? && fragment != multibase
        raise Error.new(
          "did:key fragment #{fragment.inspect} does not match its multibase " \
          "identifier",
          reason: :invalid_multikey,
        )
      end

      decoded = begin
        Multibase.decode(multibase)
      rescue Error => e
        raise Error.new("invalid did:key multibase: #{e.message}",
                        reason: :invalid_multikey), cause: e
      end
      split = Crypto.multikey_public_bytes(decoded)
      unless split
        raise Error.new("unrecognised Multikey multicodec prefix or size",
                        reason: :invalid_multikey)
      end
      unless split[0] == suite[:algorithm]
        raise Error.new(
          "verification key algorithm #{split[0]} does not match " \
          "cryptosuite #{suite[:name]}",
          reason: :invalid_multikey,
        )
      end

      split[1]
    end

    def context_prefix_matches?(secured, options)
      proof_ctx = options["@context"]
      doc_ctx = secured["@context"]
      return false if doc_ctx.nil?

      proof_list = proof_ctx.is_a?(Array) ? proof_ctx : [proof_ctx]
      doc_list = doc_ctx.is_a?(Array) ? doc_ctx : [doc_ctx]
      doc_list.length >= proof_list.length &&
        doc_list[0, proof_list.length] == proof_list
    end

    def normalize_document(document)
      doc =
        case document
        when Hash then document
        when String
          begin
            Canon::JsonParsing.parse(document, strict_duplicate_keys: true)
          rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError => e
            raise Error.new("malformed JSON document: #{e.message}",
                            reason: :malformed_json), cause: e
          end
        else
          raise Error.new(
            "document must be a JSON object Hash or JSON text; got " \
            "#{document.class}",
            reason: :invalid_input,
          )
        end
      unless doc.is_a?(Hash)
        raise Error.new("document must be a JSON object",
                        reason: :invalid_input)
      end

      doc
    end

    def unsecured_document(document)
      doc = normalize_document(document)
      doc.except("proof")
    end

    # Proof options may arrive with Symbol keys; the wire form is String.
    def stringify_options(options)
      unless options.is_a?(Hash)
        raise Error.new("proof options must be a Hash; got #{options.class}",
                        reason: :invalid_input)
      end

      options.each_with_object({}) do |(key, value), out|
        name =
          case key
          when String then key
          when Symbol then key.to_s
          else
            raise Error.new(
              "proof option keys must be Strings or Symbols; got #{key.class}",
              reason: :invalid_input,
            )
          end
        out[name] = value
      end
    end

    def days_in_month(year, month)
      return 29 if month == 2 && leap_year?(year)
      return 28 if month == 2

      [4, 6, 9, 11].include?(month) ? 30 : 31
    end

    def leap_year?(year)
      (year % 4).zero? && (!(year % 100).zero? || (year % 400).zero?)
    end

    private_class_method :build_proof_configuration, :canonicalize,
                         :rdfc_canonicalize, :digest, :suite_for,
                         :create_suite_for, :validate_proof_type!,
                         :validate_created!, :decode_proof_value,
                         :resolve_verification_key, :context_prefix_matches?,
                         :normalize_document, :unsecured_document,
                         :stringify_options, :days_in_month, :leap_year?
  end
end
