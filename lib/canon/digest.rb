# frozen_string_literal: true

require "openssl"

module Canon
  # W5.3 — canonical digests: the hash of a document's canonical form
  # as a first-class API for deduplication and change detection.
  #
  # The digest is taken over the format's CANONICAL form — the form
  # under which the comparison pipeline deems documents equivalent:
  # XML rides Canonical XML 1.1 (attribute order sorted,
  # namespace-normalized); JSON/YAML ride the key-sorted forms; HTML
  # rides the whitespace-law form with sorted attributes. Two
  # documents that compare equivalent under the canonical form
  # produce identical digests. The digests are stable across releases
  # for as long as the canonical form is (the digest-stability suite
  # pins the bytes per release pair).
  module Digest
    DEFAULT_ALGORITHM = "sha256"
    DEFAULT_CHUNK_SIZE = 65_536

    autoload :C14nStream, "canon/digest/c14n_stream"
    autoload :JsonStream, "canon/digest/json_stream"
    autoload :OutputSink, "canon/digest/output_sink"
    autoload :Sink, "canon/digest/sink"
    autoload :Tree, "canon/digest/tree"
    autoload :YamlStream, "canon/digest/yaml_stream"

    class << self
      # @param content [String] the document
      # @param format [Symbol] the format (see SUPPORTED_FORMATS)
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @return [String] the hex digest of the canonical form
      def digest(content, format, algorithm: DEFAULT_ALGORITHM)
        OpenSSL::Digest.new(algorithm.to_s)
          .hexdigest(canonical_form(content, format))
      end

      # The streaming digest: hashes the canonical form while reading
      # the io, never holding the document. XML rides the SAX-fed
      # streaming C14N writer (xml_profile: :c14n10_stream — the
      # inclusive C14N 1.0 rendering); JSON and YAML stream one
      # container at a time; HTML has no streaming lane and falls back
      # to reading the io whole.
      #
      # The canon-rs native streaming engine
      # ({Canon::Native::DigestStream} / {Canon::Native::CanonicalStream})
      # serves XML as the fast path when the magnus extension is loaded:
      # its chunk-fed C14N writer is byte-identical to the pure-Ruby
      # streaming writer across the xml-conformance corpus. `native:
      # false` forces the pure-Ruby writers, `native: true` forces the
      # native lane, and `native: :auto` (the default) uses native when
      # available. JSON stays on the pure-Ruby streaming writer (canon-rs
      # streaming JSON emits RFC 8785 JCS bytes, while canon's streaming
      # JSON contract is the pretty canonical form `Canon.format_json`
      # produces), and YAML stays on the pure-Ruby writer by default
      # because the canon-rs YAML emitter diverges from canon's streaming
      # YAML bytes on the yaml-test-suite corpus (its `native: true`
      # opt-in serves the canon-rs YAML stream). HTML reads the io whole
      # through the in-memory lane.
      #
      # @param io [IO, StringIO] the document source
      # @param format [Symbol] the format
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param chunk [Integer] characters read per io read (JSON)
      # @param xml_profile [Symbol] the XML canonical rendering
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [String] the hex digest of the canonical form
      def digest_io(io, format, algorithm: DEFAULT_ALGORITHM,
                    chunk: DEFAULT_CHUNK_SIZE,
                    xml_profile: :c14n10_stream, native: :auto)
        format = format.to_sym
        use_native = native_stream_eligible?(native)
        case format
        when :xml
          unless xml_profile == :c14n10_stream
            raise Canon::Error, "Unsupported xml_profile: #{xml_profile.inspect}"
          end

          if use_native
            if native_stream_selected?(format, native)
              return native_stream_digest(io, format, algorithm)
            end

            raise_native_stream_unsupported!(native, format)
          end

          stream = C14nStream.new(Sink.new(algorithm))
          Canon::Xml::Sax.parse_io(io, stream)
          stream.finish
          stream.hexdigest
        when :json
          raise_native_stream_unsupported!(native, format) if use_native
          JsonStream.digest(io, Sink.new(algorithm), chunk: chunk)
        when :yaml
          if use_native
            if native_stream_selected?(format, native)
              return native_stream_digest(io, format, algorithm)
            end

            raise_native_stream_unsupported!(native, format)
          end

          YamlStream.digest(io, Sink.new(algorithm))
        when :html, :html4, :html5
          raise_native_stream_unsupported!(native, format) if use_native
          digest(io.read, format, algorithm: algorithm)
        else
          raise Canon::Error, "Unsupported format: #{format}"
        end
      end

      # The streaming digest of a file path.
      def digest_file(path, format, algorithm: DEFAULT_ALGORITHM,
                      chunk: DEFAULT_CHUNK_SIZE,
                      xml_profile: :c14n10_stream, native: :auto)
        File.open(path, "rb") do |io|
          digest_io(io, format, algorithm: algorithm, chunk: chunk,
                                xml_profile: xml_profile, native: native)
        end
      end

      # The streaming canonical form: writes the canonical bytes of
      # the document read from +io+ to +out+, never holding the
      # document. +out+ is any object that accepts `<<` with a String
      # (an IO opened in binary mode, a StringIO, or a String).
      #
      # The writers are the digest lane's own streaming writers: the
      # bytes written are exactly the bytes {digest_io} hashes, so
      # their digest equals {digest_io}'s and the output is
      # byte-identical to {canonical_form} on the cases where the
      # streaming lane claims identity (the ledger in
      # spec/support/stream_digest_parity.rb). XML rides the SAX-fed
      # :c14n10_stream C14N writer; JSON and YAML ride their streaming
      # writers; HTML has no streaming lane and reads the io whole
      # through the in-memory canonical form. Only :c14n10_stream XML
      # is offered (as with {digest_io} — other profiles raise).
      #
      # The io is read from its current position to EOF; it is not
      # rewound or closed. On a validation error the output may have
      # received a partial canonical prefix.
      #
      # @param io [IO, StringIO] the document source
      # @param out [Object] the canonical-byte target (`<<`)
      # @param format [Symbol] the format
      # @param chunk [Integer] characters read per io read (JSON)
      # @param xml_profile [Symbol] the XML canonical rendering
      # @param native [Symbol, Boolean] :auto, true or false
      # @return [Object] +out+
      def canonicalize_io(io, out, format: :xml, chunk: DEFAULT_CHUNK_SIZE,
                          xml_profile: :c14n10_stream, native: :auto)
        format = format.to_sym
        use_native = native_stream_eligible?(native)
        sink = OutputSink.new(out)
        case format
        when :xml
          unless xml_profile == :c14n10_stream
            raise Canon::Error, "Unsupported xml_profile: #{xml_profile.inspect}"
          end

          if use_native
            if native_stream_selected?(format, native)
              native_stream_canonicalize(io, sink, format)
              return out
            end

            raise_native_stream_unsupported!(native, format)
          end

          stream = C14nStream.new(sink)
          Canon::Xml::Sax.parse_io(io, stream)
          stream.finish
        when :json
          raise_native_stream_unsupported!(native, format) if use_native
          JsonStream.write(io, sink, chunk: chunk)
        when :yaml
          if use_native
            if native_stream_selected?(format, native)
              native_stream_canonicalize(io, sink, format)
              return out
            end

            raise_native_stream_unsupported!(native, format)
          end

          YamlStream.write(io, sink)
        when :html, :html4, :html5
          raise_native_stream_unsupported!(native, format) if use_native
          sink << canonical_form(io.read, format)
        else
          raise Canon::Error, "Unsupported format: #{format}"
        end
        sink.finish
        out
      end

      # Streaming equivalence: true when the two document sources have
      # the same canonical digest under the requested format,
      # algorithm and XML profile — the constant-memory digest-equality
      # short-circuit, never holding either document. XML/JSON/YAML
      # stream (with the same streaming-profile ledger as {digest_io});
      # HTML reads each io whole through the in-memory lane.
      #
      # Both ios are read from their current positions to EOF and are
      # not rewound or closed; pass two independent io objects
      # positioned at the start of their documents. Validation errors
      # (malformed input) propagate.
      #
      # @param io1 [IO, StringIO] the first document source
      # @param io2 [IO, StringIO] the second document source
      # @param format [Symbol] the format of both documents
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param chunk [Integer] characters read per io read (JSON)
      # @param xml_profile [Symbol] the XML canonical rendering
      # @return [Boolean]
      def equivalent_io?(io1, io2, format: :xml,
                         algorithm: DEFAULT_ALGORITHM,
                         chunk: DEFAULT_CHUNK_SIZE,
                         xml_profile: :c14n10_stream, native: :auto)
        digest_io(io1, format, algorithm: algorithm, chunk: chunk,
                               xml_profile: xml_profile, native: native) ==
          digest_io(io2, format, algorithm: algorithm, chunk: chunk,
                                 xml_profile: xml_profile, native: native)
      end

      # The deterministic digest of a directory tree (moxml/canon#451).
      # Each regular file's canonical digest (format detected per file
      # from its extension, unknown extensions hashed raw) feeds a
      # sorted manifest hashed with the same algorithm — see
      # {Canon::Digest::Tree} for the full policy (symlinks, hidden
      # files, empty directories, ignore globs, path separators).
      #
      # @param path [String] the directory root
      # @param format [Symbol] :auto (per-file extension detection),
      #   a format to force for every file, or :raw
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param ignore [Array<String>] glob patterns to exclude
      # @param manifest [Boolean] return the structured manifest
      #   (`{ digest:, algorithm:, files: [{ path:, format:, digest: }] }`)
      #   instead of just the hex digest
      # @param chunk [Integer] characters read per io read (JSON/raw)
      # @param xml_profile [Symbol] the XML canonical rendering
      # @return [String, Hash] the hex tree digest, or the manifest
      def digest_tree(path, format: :auto, algorithm: DEFAULT_ALGORITHM,
                      ignore: [], manifest: false,
                      chunk: DEFAULT_CHUNK_SIZE,
                      xml_profile: :c14n10_stream)
        Tree.digest(path, format: format, algorithm: algorithm,
                          ignore: ignore, manifest: manifest,
                          chunk: chunk, xml_profile: xml_profile)
      end

      # The canonical form the digest rides: XML's is C14N (the
      # pretty-printed form preserves attribute order and is NOT
      # canonical); every other format's formatter output IS the
      # canonical form.
      def canonical_form(content, format)
        if format.to_sym == :xml
          Formatters::XmlFormatter.format(content, pretty: false)
        else
          Canon.format(content, format)
        end
      end

      private

      # Resolves the caller's `native:` option for the streaming lane.
      # `:auto` uses the native chunk-fed engine when the extension is
      # loaded; `false` forces the pure-Ruby writers; `true` requires the
      # native lane and raises NotBuiltError without the extension.
      def native_stream_eligible?(native)
        return false unless Canon::Native.enabled?(native)
        return true if Canon::Native.available?

        if native == true
          raise Canon::Native::NotBuiltError, Canon::Native::BUILD_HINT
        end

        false
      end

      # The formats the canon-rs chunk-fed streams serve:
      #
      # * XML — the canon-rs `DigestStream` / `CanonicalStream` write
      #   the inclusive C14N bytes over the leptris SAX recorder; on the
      #   xml-conformance corpus the output is byte-identical to the
      #   pure-Ruby streaming C14N writer (191/191 documents: equal
      #   digests or the same refusal), and the parity ledger in
      #   spec/support/stream_digest_parity.rb is unchanged. Served only
      #   under the default leptris XML engine configuration, where the
      #   in-memory C14N lane is the native one.
      # * YAML — the canon-rs chunked YAML recorder, served under the
      #   yeptris YAML backend. Its bytes diverge from canon's pure-Ruby
      #   streaming YAML writer on the yaml-test-suite corpus (110
      #   documents: 45 different bytes, 37/28 accept-vs-refuse), so the
      #   default `:auto` lane keeps the pure-Ruby writer over the moxml YAML
      #   face;
      #   `native: true` opts into the canon-rs YAML stream explicitly.
      # * JSON — canon-rs's streaming JSON writer emits RFC 8785 JCS
      #   bytes, while canon's streaming JSON contract is the pretty
      #   canonical form (`Canon.format_json`) pinned by the JSON
      #   parity ledger: JSON stays on the pure-Ruby writer.
      # * HTML — no streaming lane (reads the io whole).
      def native_stream_format?(format)
        case format
        when :xml then native_xml_stream?
        when :yaml then native_yaml_stream?
        else false
        end
      end

      # True when the native stream serves +format+ for the caller's
      # `native:` option: the format has a native lane, and either the
      # caller forced it or the native lane is byte-identical to the
      # pure-Ruby writer (XML).
      def native_stream_selected?(format, native)
        return false unless native_stream_format?(format)

        native == true || format == :xml
      end

      def native_xml_stream?
        return false if Canon::XmlBackend.nokogiri?
        return false unless Canon::XmlParsing.moxml_adapter_name == :leptris
        return false if ENV["CANON_C14N_BACKEND"].to_s.casecmp("ruby").zero?

        Canon::Xml::C14n.native_c14n_available?
      end

      def native_yaml_stream?
        Canon::YamlBackend.active == :yeptris
      end

      def raise_native_stream_unsupported!(native, format)
        return unless native == true

        raise Canon::Error,
              "native streaming is not available for #{format.inspect}"
      end

      # The streaming digest through the canon-rs chunk-fed state
      # machines: the native digest stream for SHA-256 (the hash is
      # computed in Rust), the canonical stream plus OpenSSL for any
      # other algorithm.
      def native_stream_digest(io, format, algorithm)
        digest = OpenSSL::Digest.new(algorithm.to_s)
        if digest.name.to_s.downcase.delete("-") == "sha256"
          stream = Canon::Native::DigestStream.new(format)
          feed_io(io) { |chunk| stream.update(chunk) }
          stream.finish
        else
          stream = Canon::Native::CanonicalStream.new(format)
          feed_io(io) do |chunk|
            bytes = stream.update(chunk)
            digest.update(bytes) unless bytes.empty?
          end
          tail = stream.finish
          digest.update(tail) unless tail.empty?
          digest.hexdigest
        end
      end

      # The streaming canonical bytes through the canon-rs `CanonicalStream`.
      def native_stream_canonicalize(io, sink, format)
        stream = Canon::Native::CanonicalStream.new(format)
        feed_io(io) do |chunk|
          bytes = stream.update(chunk)
          sink << bytes.force_encoding(Encoding::UTF_8) unless bytes.empty?
        end
        tail = stream.finish
        sink << tail.force_encoding(Encoding::UTF_8) unless tail.empty?
        sink.finish
      end

      # Feeds the io's remaining bytes to the block in bounded chunks.
      def feed_io(io)
        while (chunk = io.read(DEFAULT_CHUNK_SIZE))
          yield chunk unless chunk.empty?
        end
      end
    end
  end
end
