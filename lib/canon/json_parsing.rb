# frozen_string_literal: true

require "moxml"

module Canon
  # The only place canon talks to a JSON engine: the moxml JSON face
  # (`Moxml::JSON`, over the yeptris C engine — the strict JSON surface
  # pinned to exact JSON.parse semantics upstream). Canon does not use
  # the stdlib json gem.
  module JsonParsing
    module_function

    # Parse a JSON document.
    #
    # @param json [String] the JSON text
    # @param strict_duplicate_keys [Boolean] refuse duplicate object
    #   keys in the engine's own scan (RFC 7493 / I-JSON, whatever the
    #   resolved json gem's default contract is)
    # @return [Object] the parsed Ruby document
    # @raise [Moxml::FormatParseError] on malformed JSON or duplicate keys
    def parse(json, strict_duplicate_keys: false)
      Canon::Limits.check_json_input!(json, format: :json)
      Moxml::JSON.parse(json, strict: strict_duplicate_keys)
    end

    # Generate compact JSON text.
    #
    # @param obj [Object] the Ruby document
    # @return [String] the JSON text
    def generate(obj)
      Moxml::JSON.serialize(obj)
    end

    # Generate pretty-printed JSON text.
    #
    # The moxml JSON face's native document-writer lane: compact dump,
    # native document parse, native pretty serialization (~5x faster and
    # ~20x fewer allocations than the per-node pretty walk), with the
    # single trailing newline stripped and the facet's depth fallback.
    #
    # @param obj [Object] the Ruby document
    # @param indent [String] the indent string
    # @return [String] the JSON text
    def pretty_generate(obj, indent: "  ")
      Moxml::JSON.serialize_pretty(obj, indent: indent)
    end
  end
end
