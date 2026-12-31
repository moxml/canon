# frozen_string_literal: true

require "date"
require "yaml"

module Canon
  # The only place canon talks to a YAML engine. All string loads go
  # through safe_load here (see XmlParsing for the XML equivalent);
  # YAML.dump stays on Psych everywhere — canonical output bytes are
  # canon's product and the writers differ.
  module YamlParsing
    module_function

    # Psych::safe_load semantics. yeptris is safe-by-default plain
    # data with Symbol/Date/Time built in (aliases resolve), so the
    # permitted-class list is inherently satisfied; parse failures are
    # normalized to Psych::SyntaxError so canon's rescues hold on both
    # engines. Canon always resolves anchors (aliases: true at every
    # call site) — a canonicalizer treats anchors as content: yeptris
    # resolves them unconditionally, so :true keeps both engines
    # behavior-identical.
    # Serialize a Ruby object graph to YAML. yeptris 0.6.5+'s
    # emitter is byte-identical to Psych across canon's dump corpus
    # (nil/Time/special-float/block-scalar/key-type families —
    # yeptris#290/#300 closed) with header: true supplying the
    # "---" document start Psych emits; Psych serves when yeptris
    # is inactive (CANON_YAML_BACKEND=psych forces it for dumps as
    # for loads).
    #
    # A top-level null object is the one document where the Psych
    # emitter diverges (`---\n` for every Psych release, where yeptris
    # writes `--- \n`). `--- \n` is canon's canonical null document
    # (the yeptris dump bytes, the streaming YAML writer's bytes and
    # the canon-rs YAML emitter's bytes), so the Psych branch pins it.
    def dump(obj)
      if YamlBackend.yeptris?
        ::Yeptris::YAML.dump(obj, header: true)
      else
        return "--- \n" if obj.nil?

        YAML.dump(obj)
      end
    end

    def safe_load(yaml, permitted_classes: [Symbol, Date, Time],
                  aliases: true)
      Canon::Limits.check_file_size!(yaml, :yaml)
      value = if YamlBackend.yeptris?
                begin
                  ::Yeptris::YAML.load(yaml)
                rescue ::Yeptris::ParseError => e
                  Canon::Limits.raise_for_yaml_depth_error!(e, format: :yaml)
                  raise Psych::SyntaxError.new(nil, 0, 0, 0, e.message, "")
                end
              else
                begin
                  YAML.safe_load(yaml, permitted_classes: permitted_classes,
                                       aliases: aliases)
                rescue Psych::SyntaxError => e
                  Canon::Limits.raise_for_yaml_depth_error!(e, format: :yaml)
                  raise
                rescue SystemStackError => e
                  Canon::Limits.raise_for_yaml_depth_error!(e, format: :yaml)
                  raise
                end
              end
      Canon::Limits.check_yaml_loaded!(yaml, value, format: :yaml)
    end

    # Load every document of a YAML stream, in stream order (the
    # multi-document counterpart of {safe_load}, used by
    # {Canon::Multidoc::Yaml}). Document boundaries follow the engine's
    # stream parser — Ruby `Psych.parse_stream`: a document-less stream
    # (empty, whitespace-only, or comments only) returns `[]`; a bare
    # `---` (or trailing `---`) is a null document (`nil`); parse
    # failures are normalized to Psych::SyntaxError so canon's rescues
    # hold on both engines.
    def safe_load_stream(yaml, permitted_classes: [Symbol, Date, Time],
                         aliases: true)
      unless YamlBackend.yeptris?
        return psych_load_stream(yaml, permitted_classes: permitted_classes,
                                       aliases: aliases)
      end

      begin
        documents = ::Yeptris::YAML.load_stream(yaml)
      rescue ::Yeptris::ParseError => e
        raise Psych::SyntaxError.new(nil, 0, 0, 0, e.message, "")
      end
      # Engine versions that report a document-less stream as `[nil]`:
      # the DOM document count discriminates a comments/blank-only
      # stream (zero documents) from a real null document ("---\n" IS
      # one). The good path (any non-null document) pays nothing.
      documents = [] if documents == [nil] && yeptris_null_only_stream?(yaml)
      documents
    end

    # true when +yaml+ is a document-less stream on the yeptris engine
    # (its stream loader yielded the single `nil` placeholder).
    def yeptris_null_only_stream?(yaml)
      document = begin
        ::Yeptris::Document.parse(yaml)
      rescue ::Yeptris::ParseError
        nil
      end
      return true if document.nil?

      document_count = document.document_count
      document.free
      document_count.zero?
    end

    # Psych's multi-document safe load through the AST, version-safe
    # across the Psych releases the gem supports (Psych 3 has no
    # safe_load_stream): each document node is re-emitted alone and
    # loaded through safe_load, so permitted_classes and aliases apply
    # exactly as in {safe_load}.
    def psych_load_stream(yaml, permitted_classes:, aliases:)
      YAML.parse_stream(yaml).children.map do |document|
        stream = Psych::Nodes::Stream.new
        stream.children << document
        YAML.safe_load(
          stream.to_yaml,
          permitted_classes: permitted_classes, aliases: aliases,
        )
      end
    end

    private_class_method :yeptris_null_only_stream?, :psych_load_stream
  end
end
