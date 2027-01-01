# frozen_string_literal: true

require "openssl"

module Canon
  module Commands
    # Command for offline verification and preimage inspection of signing
    # envelopes (moxml/canon#527): JCS canonical forms, detached or compact
    # JWS, A2A Agent Card signatures, W3C Data Integrity proofs, COSE_Sign1,
    # SCITT Signed Statements and receipts, and C2PA claim signatures.
    #
    # Exit status (see {Canon::Cli::ExitCodes}): 0 when the envelope
    # verifies, 1 when it is invalid (tampered signature or payload), 2 when
    # the input is malformed, unsupported, or the command cannot run.
    class VerifyCommand
      include Canon::Cli::Failure

      TYPES = %w[
        auto jcs jws data-integrity agent-card cose scitt-statement
        scitt-receipt c2pa
      ].freeze

      # Verification-result reasons that represent an unsupported or
      # malformed input (exit status 2) rather than a negative verification
      # (exit status 1).
      ERROR_REASONS = %w[
        malformed_cbor malformed_structure malformed_json invalid_tag
        invalid_header invalid_header_label duplicate_header_label
        missing_key missing_payload missing_algorithm invalid_algorithm
        unsupported_algorithm unsupported_vds unsupported_jws_algorithm
        unsupported_key invalid_key crypto_error invalid_input
      ].freeze

      def initialize(options = {})
        @options = options
      end

      def run(file)
        validate_options!
        error!("Specify FILE") if file.nil?

        bytes = read_file(file, "File")
        type = resolve_type(bytes, file)
        report = dispatch(type, bytes)
        emit(report)
        exit exit_status(report)
      rescue Errno::ENOENT => e
        error!(e.message)
      rescue Canon::Error, ::Yeptris::Error, OpenSSL::PKey::PKeyError,
             OpenSSL::ASN1::ASN1Error => e
        error!(e.message)
      rescue StandardError => e
        error!("verify failed: #{e.message}")
      end

      private

      def validate_options!
        if @options[:key] && @options[:key_hex]
          error!("Use either --key FILE or --key-hex HEX, not both")
        end
        type = (@options[:type] || "auto").to_s
        return if TYPES.include?(type)

        error!("Invalid type '#{type}'. Use one of: #{TYPES.join(', ')}")
      end

      def resolve_type(bytes, file)
        type = (@options[:type] || "auto").to_s
        return type unless type == "auto"

        detect_type(bytes, file)
      end

      def detect_type(bytes, file)
        text = utf8_soft(bytes)
        if text&.lstrip&.start_with?("{")
          detected = detect_json_type(text)
          return detected if detected
        end
        return "jws" if text && compact_jws?(text)
        return "cose" if file.end_with?(".cose")

        detect_cbor_type(bytes)
      end

      def detect_json_type(text)
        parsed = Canon::JsonParsing.parse(text, strict_duplicate_keys: true)
        return nil unless parsed.is_a?(Hash)

        return "data-integrity" if parsed.key?("proof")
        return "agent-card" if parsed["signatures"].is_a?(Array)
        if parsed.key?("protected") && parsed.key?("signature")
          return "jws"
        end
        return "jcs" if @options[:type].to_s == "auto"

        nil
      rescue ::Yeptris::Error, Canon::Error
        nil
      end

      def detect_cbor_type(bytes)
        message = Canon::Cose::Sign1.decode(bytes)
        protected = message.protected_header
        unprotected = message.unprotected_header
        return "scitt-receipt" if protected.key?(395) || unprotected.key?(396)
        return "scitt-statement" if protected.key?(15)
        if message.detached? && @options[:payload] &&
            Canon::Cose::C2pa::ALLOWED_ALGORITHMS.include?(message.alg) &&
            claim_like_payload?(@options[:payload])
          return "c2pa"
        end

        "cose"
      rescue Canon::Error
        error!("Could not detect input type; pass --type TYPE")
      end

      def compact_jws?(text)
        stripped = text.strip
        return false unless stripped.match?(/\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*\.[A-Za-z0-9_-]+\z/)

        true
      end

      def claim_like_payload?(path)
        raw = File.binread(path)
        return true if path.end_with?(".json") &&
          Canon::JsonParsing.parse(utf8_text(raw, "Claim payload"),
                                   strict_duplicate_keys: true).is_a?(Hash)

        Canon::Cbor.parse(raw).is_a?(Canon::Cbor::MapValue)
      rescue Errno::ENOENT, ::Yeptris::Error, Canon::Error, ArgumentError
        false
      end

      def dispatch(type, bytes)
        case type
        when "jcs" then verify_jcs(bytes)
        when "jws" then verify_jws(bytes)
        when "agent-card" then verify_agent_card(bytes)
        when "data-integrity" then verify_data_integrity(bytes)
        when "cose" then verify_cose(bytes)
        when "scitt-statement" then verify_scitt_statement(bytes)
        when "scitt-receipt" then verify_scitt_receipt(bytes)
        when "c2pa" then verify_c2pa(bytes)
        else error!("Unsupported type '#{type}'")
        end
      end

      def verify_jcs(bytes)
        text = utf8_text(bytes, "JCS input")
        canonical = Canon::AgentPayload.jcs_preimage(text)
        report = base_report(
          "jcs", true, preimage_hex: canonical.unpack1("H*")
        )
        report["digest"] = "sha256:#{OpenSSL::Digest.new('SHA256').hexdigest(canonical)}"
        report["canonical"] = canonical
        report
      end

      def verify_jws(bytes)
        envelope = parse_jws_envelope(bytes)
        payload = jws_payload(envelope)
        key = require_key!("JWS verification")
        verified = Canon::AgentPayload::Jws.verify(
          envelope[:protected], payload, envelope[:signature],
          public_key: key
        )
        preimage = Canon::AgentPayload::Jws.signing_input(
          envelope[:protected], payload
        )
        report = base_report(
          "jws", verified,
          reason: verified ? nil : :invalid_signature,
          preimage_hex: preimage.unpack1("H*")
        )
        add_jws_header_fields(report, envelope[:protected])
        report["detached"] = envelope[:detached]
        report
      end

      def verify_agent_card(bytes)
        text = utf8_text(bytes, "Agent Card input")
        card = parse_json_object(text, "Agent Card")
        signatures = card["signatures"]
        unless signatures.is_a?(Array) && !signatures.empty?
          error!("Agent Card has no signatures array")
        end
        key = require_key!("Agent Card verification")
        payload = Canon::AgentPayload::AgentCard.canonical_payload(card)
        entries = signatures.each_with_index.map do |signature, index|
          verify_agent_card_signature(card, signature, index, key, payload)
        end
        failing = entries.reject { |entry| entry["verified"] }
        report = base_report(
          "agent-card", failing.empty?,
          reason: failing.first && failing.first["reason"]
        )
        report["canonical_payload"] = payload
        report["signatures"] = entries
        if entries.length == 1 && entries.first["preimage_hex"]
          report["preimage_hex"] = entries.first["preimage_hex"]
        end
        report
      end

      def verify_agent_card_signature(card, signature, index, key, payload)
        verified = Canon::AgentPayload::AgentCard.verify(
          card, signature, public_key: key
        )
        preimage = agent_card_preimage(signature, payload)
        entry = {
          "index" => index,
          "verified" => verified ? true : false,
        }
        entry["reason"] = "invalid_signature" unless verified
        entry["preimage_hex"] = preimage.unpack1("H*") if preimage
        add_agent_card_header_fields(entry, signature)
        entry
      rescue Canon::AgentPayload::Error => e
        {
          "index" => index,
          "verified" => false,
          "reason" => e.reason.to_s,
        }
      end

      def agent_card_preimage(signature, payload)
        return nil unless signature.is_a?(Hash) &&
          signature["protected"].is_a?(String)

        Canon::AgentPayload::Jws.detached_signing_input(
          signature["protected"], payload
        )
      rescue Canon::AgentPayload::Error
        nil
      end

      def add_agent_card_header_fields(entry, signature)
        return unless signature.is_a?(Hash) &&
          signature["protected"].is_a?(String)

        header = Canon::AgentPayload::Jws.decode_protected_header(
          signature["protected"],
        )
        entry["alg"] = header["alg"]
        entry["kid"] = header["kid"]
      rescue Canon::AgentPayload::Error
        nil
      end

      def verify_data_integrity(bytes)
        text = utf8_text(bytes, "Data Integrity input")
        key = public_key
        result = Canon::DataIntegrity.verify_proof(
          text, public_key: key
        )
        report = base_report(
          "data-integrity", result.verified?,
          reason: result.reason,
          preimage_hex: result.hash_data&.unpack1("H*")
        )
        report["cryptosuite"] = result.cryptosuite
        report["proof_configuration_hex"] =
          result.proof_configuration&.unpack1("H*")
        report["transformed_document_hex"] =
          result.transformed_document&.unpack1("H*")
        report
      end

      def verify_cose(bytes)
        message = Canon::Cose::Sign1.decode(bytes)
        key = require_key!("COSE verification")
        payload = payload_bytes
        result = Canon::Cose::Sign1.verify(
          message, public_key: key, payload: payload
        )
        report = base_report(
          "cose", result.valid?, reason: result.reason,
                                 preimage_hex: safe_sig_structure(message, payload)
        )
        add_message_fields(report, message)
        report
      end

      def verify_scitt_statement(bytes)
        message = Canon::Cose::Sign1.decode(bytes)
        key = require_key!("SCITT statement verification")
        payload = payload_bytes
        result = Canon::Cose::Scitt.verify_signed_statement(
          message, public_key: key, payload: payload
        )
        report = base_report(
          "scitt-statement", result.valid?, reason: result.reason,
                                            preimage_hex: safe_sig_structure(message, payload)
        )
        add_message_fields(report, message)
        add_cwt_fields(report, message)
        report
      end

      def verify_scitt_receipt(bytes)
        message = Canon::Cose::Sign1.decode(bytes)
        key = require_key!("SCITT receipt verification")
        root = payload_bytes
        result = Canon::Cose::Scitt.verify_receipt(
          message, public_key: key, root: root
        )
        report = base_report(
          "scitt-receipt", result.valid?, reason: result.reason,
                                          preimage_hex: safe_sig_structure(message, root)
        )
        add_message_fields(report, message)
        add_cwt_fields(report, message)
        report["vds"] = message.protected_header[395]
        add_vdp_fields(report, message)
        report
      end

      def verify_c2pa(bytes)
        message = Canon::Cose::Sign1.decode(bytes)
        key = require_key!("C2PA claim verification")
        claim_path = @options[:payload]
        error!("C2PA verification requires --payload CLAIM_FILE") unless claim_path

        claim = load_claim(claim_path)
        result = Canon::Cose::C2pa.verify_claim(
          claim, message, public_key: key
        )
        preimage = result.claim_bytes &&
          Canon::Cose::C2pa.sig_structure(
            result.claim_bytes,
            protected_header_bytes: message.protected_bytes,
          )
        report = base_report(
          "c2pa", result.valid?, reason: result.reason,
                                 preimage_hex: preimage&.unpack1("H*")
        )
        add_message_fields(report, message)
        report["claim"] = json_safe(result.claim) if result.claim
        report["claim_cbor_hex"] = result.claim_bytes.unpack1("H*") if result.claim_bytes
        report
      end

      def parse_jws_envelope(bytes)
        text = utf8_text(bytes, "JWS input").strip
        if text.start_with?("{")
          envelope = parse_json_object(text, "JWS envelope")
          parse_jws_json(envelope)
        else
          parse_jws_compact(text)
        end
      end

      def parse_jws_json(envelope)
        protected_header = envelope["protected"]
        signature = envelope["signature"]
        unless protected_header.is_a?(String) && signature.is_a?(String)
          error!("JWS JSON envelope requires String protected and signature")
        end
        payload = envelope.key?("payload") ? envelope["payload"] : :absent
        {
          protected: protected_header,
          signature: signature,
          payload: payload == :absent ? nil : decode_b64url(payload, "JWS payload"),
          payload_present: payload != :absent,
          detached: payload == :absent,
        }
      end

      def parse_jws_compact(text)
        parts = text.split(".", -1)
        unless parts.length == 3 && !parts[0].empty? && !parts[2].empty?
          error!("Invalid JWS input")
        end
        payload = parts[1].empty? ? nil : decode_b64url(parts[1], "JWS payload")
        {
          protected: parts[0],
          signature: parts[2],
          payload: payload,
          payload_present: !parts[1].empty?,
          detached: parts[1].empty?,
        }
      end

      def jws_payload(envelope)
        external = payload_bytes
        if envelope[:payload_present]
          if external
            error!("JWS payload supplied both in the envelope and --payload")
          end
          return envelope[:payload]
        end
        error!("Detached JWS requires --payload FILE") unless external
        external
      end

      def add_jws_header_fields(report, protected_header)
        header = Canon::AgentPayload::Jws.decode_protected_header(
          protected_header,
        )
        report["alg"] = header["alg"]
        report["kid"] = header["kid"] if header.key?("kid")
        report["protected_header"] = json_safe(header)
      rescue Canon::AgentPayload::Error
        nil
      end

      def add_message_fields(report, message)
        report["tagged"] = message.tagged?
        report["detached"] = message.detached?
        alg = message.alg
        if alg
          report["alg"] = alg
          name = begin
            Canon::Cose.algorithm_name(alg)
          rescue Canon::Error
            nil
          end
          report["alg_name"] = name if name
        end
        report["protected_header"] = json_safe(message.protected_header)
        report["unprotected_header"] = json_safe(message.unprotected_header)
      end

      def add_cwt_fields(report, message)
        claims = message.protected_header[15]
        return unless claims.is_a?(Hash)

        report["issuer"] = json_safe(claims[1]) if claims.key?(1)
        report["subject"] = json_safe(claims[2]) if claims.key?(2)
        kid = message.protected_header[4]
        report["kid_hex"] = kid.unpack1("H*") if kid.is_a?(String)
      end

      def add_vdp_fields(report, message)
        vdp = message.unprotected_header[396]
        return unless vdp.is_a?(Hash)

        report["proof_kinds"] = vdp.keys.map do |label|
          case label
          when Canon::Cose::PROOF_INCLUSION then "inclusion"
          when Canon::Cose::PROOF_CONSISTENCY then "consistency"
          else label.to_s
          end
        end
        report["proof_count"] = vdp.values.sum do |value|
          value.is_a?(Array) ? value.length : 0
        end
      end

      def safe_sig_structure(message, payload)
        message.sig_structure(payload: payload).unpack1("H*")
      rescue Canon::Error
        nil
      end

      def load_claim(path)
        raw = read_file(path, "Claim file")
        return raw unless path.end_with?(".json")

        parse_json_object(utf8_text(raw, "Claim JSON"), "Claim JSON")
      end

      def parse_json_object(text, label)
        parsed = Canon::JsonParsing.parse(text, strict_duplicate_keys: true)
        error!("#{label} must be a JSON object") unless parsed.is_a?(Hash)
        parsed
      end

      def decode_b64url(text, label)
        unless text.is_a?(String)
          error!("#{label} must be a base64url String")
        end
        Canon::DataIntegrity::Multibase.base64url_decode(text)
      rescue Canon::DataIntegrity::Error => e
        error!("Invalid #{label}: #{e.message}")
      end

      def payload_bytes
        return @payload_bytes if defined?(@payload_bytes)

        @payload_bytes =
          if @options[:payload]
            read_file(@options[:payload], "Payload file")
          end
      end

      def read_file(path, label)
        File.binread(path)
      rescue Errno::ENOENT
        error!("#{label} '#{path}' not found")
      end

      def require_key!(purpose)
        key = public_key
        error!("#{purpose} requires --key FILE or --key-hex HEX") if key.nil?
        key
      end

      def public_key
        return @public_key if defined?(@public_key)

        @public_key = load_public_key
      end

      def load_public_key
        if @options[:key_hex]
          bytes = decode_hex_key(@options[:key_hex].to_s)
          return openssl_key_or_raw(bytes)
        end
        return nil unless @options[:key]

        raw = read_file(@options[:key], "Key file")
        normalize_key_file(raw)
      end

      def decode_hex_key(hex)
        clean = hex.gsub(/\s+/, "")
        unless /\A[0-9a-fA-F]+\z/.match?(clean) && clean.length.even?
          error!("--key-hex must be even-length hexadecimal")
        end
        [clean].pack("H*")
      end

      def openssl_key_or_raw(bytes)
        OpenSSL::PKey.read(bytes)
      rescue OpenSSL::PKey::PKeyError, OpenSSL::ASN1::ASN1Error
        bytes
      end

      def normalize_key_file(raw)
        text = utf8_soft(raw)
        if text&.lstrip&.start_with?("-----BEGIN")
          return OpenSSL::PKey.read(raw)
        end

        key = try_openssl_key(raw)
        return key if key

        stripped = text&.strip
        return stripped if stripped && key_text?(stripped)

        raw
      end

      def try_openssl_key(raw)
        OpenSSL::PKey.read(raw)
      rescue OpenSSL::PKey::PKeyError, OpenSSL::ASN1::ASN1Error
        nil
      end

      def key_text?(text)
        text.match?(/\Adid:key:[A-Za-z0-9:._#-]+\z/) ||
          text.match?(/\A[zuf][A-Za-z0-9_-]+\z/)
      end

      def utf8_text(bytes, label)
        text = bytes.dup.force_encoding(Encoding::UTF_8)
        error!("#{label} is not valid UTF-8") unless text.valid_encoding?
        text
      end

      def utf8_soft(bytes)
        text = bytes.dup.force_encoding(Encoding::UTF_8)
        text.valid_encoding? ? text : nil
      end

      def base_report(type, verified, reason: nil, preimage_hex: nil)
        report = {
          "type" => type,
          "verified" => verified ? true : false,
        }
        report["reason"] = reason.to_s if reason
        report["preimage_hex"] = preimage_hex if preimage_hex
        report
      end

      def json_safe(value)
        case value
        when Canon::Cose::Tagged
          { "tag" => value.tag, "content" => json_safe(value.content) }
        when Canon::Cbor::Value
          json_safe(Canon::Cose.from_cbor_value(value))
        when Hash
          value.each_with_object({}) do |(key, child), out|
            out[json_key(key)] = json_safe(child)
          end
        when Array
          value.map { |child| json_safe(child) }
        when String
          json_string(value)
        when nil, true, false, Integer, Float
          value
        else
          value.to_s
        end
      end

      def json_string(value)
        text = value.dup.force_encoding(Encoding::UTF_8)
        if value.encoding == Encoding::ASCII_8BIT || !text.valid_encoding?
          { "bytes_hex" => value.unpack1("H*") }
        else
          text
        end
      end

      def json_key(key)
        return key if key.is_a?(String) && json_string(key).is_a?(String)
        return key.to_s if key.is_a?(Integer)
        return "tag" if key.is_a?(Symbol)

        key.inspect
      end

      def emit(report)
        if @options[:json]
          puts Canon::JsonParsing.pretty_generate(report)
        else
          emit_text(report)
        end
      end

      def emit_text(report)
        order = %w[type verified reason] +
          (report.keys - %w[type verified reason])
        order.each do |key|
          next unless report.key?(key)

          value = report[key]
          next if value.nil?

          if value.is_a?(Hash) || value.is_a?(Array)
            puts "#{key}:"
            puts indent(Canon::JsonParsing.pretty_generate(value))
          else
            puts "#{key}: #{value}"
          end
        end
      end

      def indent(text)
        text.lines.map { |line| "  #{line}" }.join
      end

      def exit_status(report)
        return Canon::Cli::ExitCodes::SUCCESS if report["verified"]

        reasons = [report["reason"]]
        Array(report["signatures"]).each do |entry|
          reasons << entry["reason"] if entry.is_a?(Hash)
        end
        reasons = reasons.compact.map(&:to_s).reject(&:empty?)
        return Canon::Cli::ExitCodes::ERROR if reasons.empty?

        if reasons.any? { |reason| ERROR_REASONS.include?(reason) }
          Canon::Cli::ExitCodes::ERROR
        else
          Canon::Cli::ExitCodes::DIFFERENCES
        end
      end
    end
  end
end
