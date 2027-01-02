# frozen_string_literal: true

require "moxml"
require "yeptris"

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
    # The pretty serializer is a native C document serializer:
    # feeding it the compact native dump (parse_json) is ~5x faster
    # and allocates ~20x fewer objects than Yeptris::JSON.dump(pretty:
    # true), whose document is built by a per-node Ruby walk. The
    # output is byte-identical (the document writer's trailing newline
    # is stripped). The moxml JSON face does not expose this native
    # document lane yet (moxml/moxml-ruby#1034); once it does this
    # gateway moves to it and the direct engine reference goes.
    #
    # @param obj [Object] the Ruby document
    # @param indent [String] the indent string
    # @return [String] the JSON text
    def pretty_generate(obj, indent: "  ")
      doc = ::Yeptris::Document.parse_json(generate(obj))
      out = doc.serialize_json_pretty(indent)
      out.end_with?("\n") ? out.byteslice(0, out.bytesize - 1) : out
    rescue ::Yeptris::ParseError
      # The document parser enforces a nesting-depth limit the strict
      # JSON load does not (i_structure_500_nested_arrays): fall back
      # to the per-node pretty walk, which has no such limit.
      ::Yeptris::JSON.dump(obj, pretty: true, indent: indent)
    ensure
      doc&.free
    end
  end
end
