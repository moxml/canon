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
    autoload :Sink, "canon/digest/sink"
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
      # @param io [IO, StringIO] the document source
      # @param format [Symbol] the format
      # @param algorithm [String, Symbol] any OpenSSL digest name
      # @param chunk [Integer] characters read per io read (JSON)
      # @param xml_profile [Symbol] the XML canonical rendering
      # @return [String] the hex digest of the canonical form
      def digest_io(io, format, algorithm: DEFAULT_ALGORITHM,
                    chunk: DEFAULT_CHUNK_SIZE,
                    xml_profile: :c14n10_stream)
        format = format.to_sym
        case format
        when :xml
          unless xml_profile == :c14n10_stream
            raise Canon::Error, "Unsupported xml_profile: #{xml_profile.inspect}"
          end

          stream = C14nStream.new(Sink.new(algorithm))
          Canon::Xml::Sax.parse_io(io, stream)
          stream.finish
          stream.hexdigest
        when :json
          JsonStream.digest(io, Sink.new(algorithm), chunk: chunk)
        when :yaml
          YamlStream.digest(io, Sink.new(algorithm))
        when :html, :html4, :html5
          digest(io.read, format, algorithm: algorithm)
        else
          raise Canon::Error, "Unsupported format: #{format}"
        end
      end

      # The streaming digest of a file path.
      def digest_file(path, format, algorithm: DEFAULT_ALGORITHM,
                      chunk: DEFAULT_CHUNK_SIZE,
                      xml_profile: :c14n10_stream)
        File.open(path, "rb") do |io|
          digest_io(io, format, algorithm: algorithm, chunk: chunk,
                                xml_profile: xml_profile)
        end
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
    end
  end
end
