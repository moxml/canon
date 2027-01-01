# frozen_string_literal: true

require "openssl"

module Canon
  module Multidoc
    # JSON Lines (NDJSON) canonicalization (moxml/canon#447): one RFC
    # 8259 JSON record per line, canonicalized with RFC 8785 JCS
    # ({Canon::Json::JCS}).
    #
    # * Lines are separated by `\n`; a `\r\n` line ending is accepted and
    #   normalized to `\n`. A trailing `\n` terminates the last record
    #   (it does not open an empty record). Blank or whitespace-only
    #   lines are refused with {Canon::JsonlParseError} carrying the
    #   1-based line number; invalid UTF-8 is refused the same way.
    # * The canonical form is one canonical JSON value per line, each
    #   terminated with `\n` (`""` for zero records).
    # * The canonical digest is the lowercase hex digest of the canonical
    #   records joined by `\n` WITHOUT the final line terminator. This
    #   makes a one-record stream's digest equal the SHA-256 of the
    #   record's single-document JCS form
    #   (`Canon::Json::JCS.canonicalize`), and makes the digest
    #   independent of a trailing newline. Zero records hash the empty
    #   input.
    # * {digests} returns the per-record hex digests (of each canonical
    #   JSON record, no newline) in canonical order.
    # * Order-sensitive by default: record order is significant for the
    #   canonical form, digest and equivalence. `sorted: true` selects
    #   the sorted-set dataset mode: canonical records are sorted bytewise
    #   before emission, hashing and comparison, so two streams with the
    #   same records in a different order are equivalent (a sorted
    #   multiset — duplicate records are preserved).
    # * {canonicalize_io} and {digest_io} read one record at a time:
    #   order-sensitive mode is bounded by the longest record (capped at
    #   {Canon::Multidoc::MAX_RECORD_BYTES}); sorted mode buffers all
    #   canonical records to sort them.
    #
    # Hazard limits: more than {Canon::Multidoc::MAX_RECORDS} records
    # raises {Canon::SizeLimitExceededError} (`limit_type: :jsonl_lines`);
    # override per call with `max_records:`.
    #
    # The canon-rs native engine ({Canon::Native.jsonl_canonical_form},
    # {Canon::Native.jsonl_canonical_digest}, {Canon::Native.jsonl_digests},
    # {Canon::Native.jsonl_equivalent}) serves the whole-stream surface
    # as the fast path when the magnus extension is loaded, the inputs
    # are Strings and `max_records:` is the default; the per-record JCS
    # lane (used by the streaming IO methods and by non-default limits)
    # keeps its own JCS native routing. `native: false` forces the
    # pure-Ruby lane, `native: true` forces the native lane, and
    # `native: :auto` (the default) uses native when available. Any
    # native failure falls back to the pure-Ruby lane for `:auto`, so
    # refusals keep this library's exception classes and messages.
    module Jsonl
      # Default chunk size for the streaming lanes (bytes per io read).
      DEFAULT_CHUNK_SIZE = 65_536

      module_function

      # Canonical JSON Lines stream: one canonical JSON record per line,
      # each terminated with `\n` (`""` for zero records).
      #
      # @param input [String] the JSON Lines text
      # @param sorted [Boolean] sorted-set dataset mode
      # @param max_records [Integer] the record-count hazard limit
      # @param native [Symbol, Boolean] :auto, true or false — passed to
      #   per-record RFC 8785 JCS canonicalization; `:auto` uses the
      #   canon-rs native JCS engine when loaded, `false` forces pure Ruby
      # @return [String] the canonical stream
      # @raise [Canon::JsonlParseError] for a malformed, blank or
      #   non-UTF-8 record
      # @raise [Canon::SizeLimitExceededError] past max_records
      def canonical_form(input, sorted: false, max_records: MAX_RECORDS,
                         native: :auto)
        ok, value = native_attempt(
          native, native_eligible?(input, sorted, max_records)
        ) do
          Canon::Native.jsonl_canonical_form(input, sorted: sorted)
        end
        return value if ok

        records = canonical_records(input, sorted: sorted,
                                           max_records: max_records,
                                           native: native)
        return "" if records.empty?

        "#{records.join("\n")}\n"
      end

      # Lowercase hex digest of the canonical JSON Lines stream: the
      # canonical records joined by `\n` without the final terminator.
      # For a one-record input this equals the SHA-256 of the
      # single-document JCS form; for zero records it is the digest of
      # the empty input.
      #
      # @param input [String] the JSON Lines text
      # @param sorted [Boolean] sorted-set dataset mode
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param max_records [Integer] the record-count hazard limit
      # @param native [Symbol, Boolean] JCS engine selector for records
      # @return [String] the hex digest of the canonical stream
      # @raise [Canon::JsonlParseError] for a malformed, blank or
      #   non-UTF-8 record
      # @raise [Canon::SizeLimitExceededError] past max_records
      def canonical_digest(input, sorted: false, algorithm: DEFAULT_ALGORITHM,
                           max_records: MAX_RECORDS, native: :auto)
        digest = OpenSSL::Digest.new(algorithm.to_s)
        if sha256_digest?(digest)
          ok, value = native_attempt(
            native, native_eligible?(input, sorted, max_records)
          ) do
            Canon::Native.jsonl_canonical_digest(input, sorted: sorted)
          end
          return value if ok
        end
        records = canonical_records(input, sorted: sorted,
                                           max_records: max_records,
                                           native: native)
        digest_records(records, algorithm)
      end

      # Per-record hex digests of the canonical JSON records (no line
      # terminator), in canonical order (sorted order in sorted-set
      # mode). Each element equals the SHA-256 of the record's JCS form.
      #
      # @param input [String] the JSON Lines text
      # @param sorted [Boolean] sorted-set dataset mode
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param max_records [Integer] the record-count hazard limit
      # @param native [Symbol, Boolean] JCS engine selector for records
      # @return [Array<String>] one hex digest per record
      # @raise [Canon::JsonlParseError] for a malformed, blank or
      #   non-UTF-8 record
      # @raise [Canon::SizeLimitExceededError] past max_records
      def digests(input, sorted: false, algorithm: DEFAULT_ALGORITHM,
                  max_records: MAX_RECORDS, native: :auto)
        digest = OpenSSL::Digest.new(algorithm.to_s)
        if sha256_digest?(digest)
          ok, value = native_attempt(
            native, native_eligible?(input, sorted, max_records)
          ) do
            Canon::Native.jsonl_digests(input, sorted: sorted)
          end
          return value if ok
        end
        canonical_records(input, sorted: sorted, max_records: max_records,
                                 native: native)
          .map { |record| digest.hexdigest(record) }
      end

      # True when two JSON Lines streams are equivalent: the same
      # canonical records (order-sensitive by default; as a sorted
      # multiset with `sorted: true`).
      #
      # @param first [String] the first JSON Lines stream
      # @param second [String] the second JSON Lines stream
      # @param sorted [Boolean] sorted-set dataset mode
      # @param max_records [Integer] the record-count hazard limit
      # @param native [Symbol, Boolean] JCS engine selector for records
      # @return [Boolean]
      # @raise [Canon::JsonlParseError] for a malformed, blank or
      #   non-UTF-8 record
      # @raise [Canon::SizeLimitExceededError] past max_records
      def equivalent?(first, second, sorted: false, max_records: MAX_RECORDS,
                      native: :auto)
        eligible = native_eligible?(first, sorted, max_records) &&
          native_eligible?(second, sorted, max_records)
        ok, value = native_attempt(native, eligible) do
          Canon::Native.jsonl_equivalent(first, second, sorted: sorted)
        end
        return value if ok

        canonical_records(first, sorted: sorted, max_records: max_records,
                                 native: native) ==
          canonical_records(second, sorted: sorted, max_records: max_records,
                                    native: native)
      end

      # Stream JSON Lines from +io+ to +out+, writing the canonical form:
      # one canonical JSON record per line, each terminated with `\n`.
      # +out+ is any object that accepts `<<` with a String (an IO
      # opened in binary mode, a StringIO, or a String). The io is read
      # from its current position to EOF; it is not rewound or closed.
      # Order-sensitive mode reads one record at a time; sorted mode
      # buffers all canonical records to sort them.
      #
      # @param io [IO, StringIO] the JSON Lines source
      # @param out [Object] the canonical-byte target (`<<`)
      # @param sorted [Boolean] sorted-set dataset mode
      # @param chunk [Integer] bytes read per io read
      # @param max_records [Integer] the record-count hazard limit
      # @param max_record_bytes [Integer] the per-record byte limit
      # @param native [Symbol, Boolean] JCS engine selector for records
      # @return [Object] +out+
      # @raise [Canon::JsonlParseError] for a malformed, blank or
      #   non-UTF-8 record
      # @raise [Canon::SizeLimitExceededError] past a hazard limit
      def canonicalize_io(io, out, sorted: false, chunk: DEFAULT_CHUNK_SIZE,
                          max_records: MAX_RECORDS,
                          max_record_bytes: MAX_RECORD_BYTES,
                          native: :auto)
        stream_records(io, sorted: sorted, chunk: chunk,
                           max_records: max_records,
                           max_record_bytes: max_record_bytes,
                           native: native) do |record|
          out << record << "\n"
        end
        out
      end

      # Stream JSON Lines from +io+ and return the canonical digest (see
      # {canonical_digest}). Order-sensitive mode is bounded by the
      # longest record; sorted mode buffers all canonical records.
      #
      # @param io [IO, StringIO] the JSON Lines source
      # @param sorted [Boolean] sorted-set dataset mode
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param chunk [Integer] bytes read per io read
      # @param max_records [Integer] the record-count hazard limit
      # @param max_record_bytes [Integer] the per-record byte limit
      # @param native [Symbol, Boolean] JCS engine selector for records
      # @return [String] the hex digest of the canonical stream
      # @raise [Canon::JsonlParseError] for a malformed, blank or
      #   non-UTF-8 record
      # @raise [Canon::SizeLimitExceededError] past a hazard limit
      def digest_io(io, sorted: false, algorithm: DEFAULT_ALGORITHM,
                    chunk: DEFAULT_CHUNK_SIZE, max_records: MAX_RECORDS,
                    max_record_bytes: MAX_RECORD_BYTES, native: :auto)
        digest = OpenSSL::Digest.new(algorithm.to_s)
        emitted = 0
        stream_records(io, sorted: sorted, chunk: chunk,
                           max_records: max_records,
                           max_record_bytes: max_record_bytes,
                           native: native) do |record|
          digest.update("\n") if emitted.positive?
          digest.update(record)
          emitted += 1
        end
        digest.hexdigest
      end

      # Canonical records of +input+, in canonical order.
      # @api private
      def canonical_records(input, sorted:, max_records:, native: :auto)
        ensure_string!(input, "JSON Lines")
        check_record_count!(input, max_records)
        records = input.lines.each_with_index.map do |raw, index|
          canonical_record(raw, index + 1, native: native)
        end
        sorted ? records.sort : records
      end
      private_class_method :canonical_records

      # True when the whole-stream native lane can serve +input+: a valid
      # UTF-8 String, a Boolean +sorted+ flag and the default record
      # limit.
      # @api private
      def native_eligible?(input, sorted, max_records)
        native_utf8?(input) &&
          [true, false].include?(sorted) &&
          max_records == MAX_RECORDS
      end
      private_class_method :native_eligible?

      # True when +value+ is a String whose bytes are valid UTF-8 (the
      # native binding reads raw UTF-8 bytes).
      # @api private
      def native_utf8?(value)
        return false unless value.is_a?(String)
        return value.valid_encoding? if value.encoding == Encoding::UTF_8

        value.dup.force_encoding(Encoding::UTF_8).valid_encoding?
      end
      private_class_method :native_utf8?

      # Runs the native block when the engine option selects it. Returns
      # `[true, result]` on success; on a native failure returns
      # `[false, nil]` for `:auto` (the caller falls back to the
      # pure-Ruby lane for exact Ruby error semantics) and re-raises for
      # explicit `native: true`.
      def native_attempt(native, eligible)
        enabled = Canon::Native.enabled?(native)
        return [false, nil] unless eligible && enabled

        begin
          [true, yield]
        rescue StandardError
          raise if native == true

          [false, nil]
        end
      end
      private_class_method :native_attempt

      def sha256_digest?(digest)
        digest.name.to_s.downcase.delete("-") == "sha256"
      end
      private_class_method :sha256_digest?

      # Canonicalize one record (raw line text, with or without its line
      # ending). A trailing `\r` (the CR of CRLF) is stripped first.
      # @api private
      def canonical_record(raw, line, native: :auto)
        text = raw.delete_suffix("\n").delete_suffix("\r")
        Canon::Json::JCS.canonicalize(to_utf8(text, line), native: native)
      rescue Canon::Json::JCS::Error, ::Yeptris::JSON::ParseError => e
        raise Canon::JsonlParseError.new(line, e.message)
      end
      private_class_method :canonical_record

      # SHA-256 (or +algorithm+) hex of the canonical records joined by
      # `\n` without the final terminator.
      # @api private
      def digest_records(records, algorithm)
        digest = OpenSSL::Digest.new(algorithm.to_s)
        records.each_with_index do |record, index|
          digest.update("\n") if index.positive?
          digest.update(record)
        end
        digest.hexdigest
      end
      private_class_method :digest_records

      # Yield the canonical records read from +io+ in canonical order.
      # @api private
      def stream_records(io, sorted:, chunk:, max_records:,
                         max_record_bytes:, native: :auto, &emit)
        pending = +"".b
        line = 0
        buffered = []
        handle = lambda do |record|
          if sorted
            buffered << record
          else
            yield record
          end
        end
        while (data = io.read(chunk))
          break if data.empty?

          rest = data.b
          while (newline = rest.index("\n"))
            segment = rest.byteslice(0, newline)
            check_record_bytes!(pending.bytesize + segment.bytesize, max_record_bytes)
            pending << segment
            rest = rest.byteslice(newline + 1, rest.bytesize - newline - 1)
            line += 1
            check_records_limit!(line, max_records)
            handle.call(canonical_record(pending, line, native: native))
            pending = +"".b
          end
          next if rest.empty?

          check_record_bytes!(pending.bytesize + rest.bytesize, max_record_bytes)
          pending << rest
        end
        unless pending.empty?
          line += 1
          check_records_limit!(line, max_records)
          handle.call(canonical_record(pending, line, native: native))
        end
        buffered.sort.each(&emit) if sorted
      end
      private_class_method :stream_records

      # @api private
      def ensure_string!(input, label)
        return if input.is_a?(String)

        raise Canon::Error, "#{label} input must be a String"
      end
      private_class_method :ensure_string!

      # @api private
      def to_utf8(raw, line)
        text = if raw.encoding == Encoding::UTF_8
                 raw
               else
                 raw.dup.force_encoding(Encoding::UTF_8)
               end
        return text if text.valid_encoding?

        raise Canon::JsonlParseError.new(
          line, "invalid UTF-8 in JSON Lines input"
        )
      end
      private_class_method :to_utf8

      # @api private
      def check_record_count!(input, max_records)
        count = record_count(input)
        return if count <= max_records

        raise Canon::SizeLimitExceededError.new(:jsonl_lines, count, max_records)
      end
      private_class_method :check_record_count!

      # @api private
      def record_count(input)
        return 0 if input.empty?

        newlines = input.valid_encoding? ? input.count("\n") : input.b.count("\n")
        input.end_with?("\n") ? newlines : newlines + 1
      end
      private_class_method :record_count

      # @api private
      def check_record_bytes!(bytes, max_record_bytes)
        return if bytes <= max_record_bytes

        raise Canon::SizeLimitExceededError.new(
          :jsonl_record_bytes, bytes, max_record_bytes
        )
      end
      private_class_method :check_record_bytes!

      # @api private
      def check_records_limit!(line, max_records)
        return if line <= max_records

        raise Canon::SizeLimitExceededError.new(:jsonl_lines, line, max_records)
      end
      private_class_method :check_records_limit!
    end
  end
end
