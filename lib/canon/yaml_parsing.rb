# frozen_string_literal: true

require "date"
require "moxml"
require "psych"

module Canon
  # The only place canon talks to a YAML engine: the moxml YAML face
  # (`Moxml::YAML`) in its Psych-compatible schema (`schema: :psych`),
  # over the engine moxml selects. All string loads go through
  # {safe_load} here (see XmlParsing for the XML equivalent); canonical
  # dumps use the moxml face's header mode (`header: true`), which emits
  # canon's canonical bytes (the `---` document-start header, a
  # top-level null as `--- \n`, root scalars as `--- value\n`).
  module YamlParsing
    module_function

    # Serialize a Ruby object graph to canonical YAML text.
    #
    # The moxml YAML face forwards `header: true` to the engine emitter,
    # whose bytes are the shared canonical YAML form (the streaming YAML
    # writer and canon-rs's emitter agree with them).
    def dump(obj)
      Moxml::YAML.serialize(obj, header: true)
    end

    # Load a YAML document with Psych `safe_load` semantics.
    #
    # The moxml YAML face's `schema: :psych` matches Psych's implicit
    # typing (YAML 1.1 booleans, ISO dates and timestamps as Date/Time,
    # `:symbol` scalars as Symbol, aliases resolved, duplicate keys
    # last-wins); `permitted_classes` and `aliases` mirror the Psych
    # `safe_load` switches. Parse failures are normalized to
    # Psych::SyntaxError so canon's rescues hold across the face.
    def safe_load(yaml, permitted_classes: [Symbol, Date, Time],
                  aliases: true)
      Canon::Limits.check_file_size!(yaml, :yaml)
      value = begin
        Moxml::YAML.parse(yaml, schema: :psych,
                                permitted_classes: permitted_classes,
                                aliases: aliases)
      rescue Moxml::FormatParseError => e
        Canon::Limits.raise_for_yaml_depth_error!(e, format: :yaml)
        raise Psych::SyntaxError.new(nil, 0, 0, 0, e.message, "")
      end
      Canon::Limits.check_yaml_loaded!(yaml, value, format: :yaml)
    end

    # Load every document of a YAML stream, in stream order (the
    # multi-document counterpart of {safe_load}, used by
    # {Canon::Multidoc::Yaml}). Document boundaries follow the engine's
    # stream parser: a document-less stream (empty, whitespace-only, or
    # comments only) returns `[]`; a bare `---` (or trailing `---`) is a
    # null document (`nil`); parse failures are normalized to
    # Psych::SyntaxError.
    def safe_load_stream(yaml, permitted_classes: [Symbol, Date, Time],
                         aliases: true)
      Moxml::YAML.parse_stream(yaml, schema: :psych,
                                     permitted_classes: permitted_classes,
                                     aliases: aliases)
    rescue Moxml::FormatParseError => e
      raise Psych::SyntaxError.new(nil, 0, 0, 0, e.message, "")
    end
  end
end
