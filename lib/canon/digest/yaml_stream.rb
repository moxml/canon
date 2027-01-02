# frozen_string_literal: true

require "moxml"

module Canon
  module Digest
    # Canonical YAML writer over the moxml YAML face: the io is read
    # through the Psych-compatible scalar schema (the same permitted
    # classes, alias resolution, merge keys and rules as the in-memory
    # safe_load lane; the stream's first document is parsed, matching
    # the in-memory lane) and its canonical bytes are emitted through
    # {Canon::YamlParsing.dump}: mapping keys sorted, `---` document
    # header retained, scalar spellings identical to the in-memory lane.
    # The streaming digest and canonicalize lanes stay byte-identical to
    # the in-memory lane by construction.
    class YamlStream
      def self.digest(io, sink)
        write(io, sink)
        sink.hexdigest
      end

      # Stream the canonical YAML bytes into `sink` without hashing —
      # the canonicalize lane's entry point ({Canon::Digest.canonicalize_io}).
      def self.write(io, sink)
        source = io.is_a?(String) ? io : io.read
        value = begin
          Moxml::YAML.parse(source.to_s, schema: :psych)
        rescue Moxml::FormatParseError => e
          raise Canon::ValidationError.new(e.message, format: :yaml)
        end
        sorted = Canon::Formatters::YamlFormatter.sort_yaml_keys(value)
        sink << Canon::YamlParsing.dump(sorted)
        sink
      end
    end
  end
end
