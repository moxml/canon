# frozen_string_literal: true

require "rbconfig"

module Canon
  # The magnus 0.9.5 native Rust engine (canon-rs behind the Canon Ruby
  # API), mirroring Moxml::Native.
  #
  # Loading this file always succeeds: when the compiled extension is
  # present it is required and defines the module functions; when it is
  # absent `available?` is false and every entry point raises
  # NotBuiltError with build instructions. The rest of Canon does not
  # require this file (it is autoloaded on first reference), so the gem
  # remains loadable and fully functional on the pure-Ruby implementation
  # without the extension.
  #
  # Native entry points (all take a format as Symbol or String):
  #
  #   Canon::Native.version
  #   Canon::Native.canonical_form(format, content, with_comments: false)
  #   Canon::Native.canonical_bytes(format, content)
  #   Canon::Native.canonical_digest(format, content)
  #   Canon::Native.ruby_canonical_form(format, content)
  #   Canon::Native.ruby_canonical_digest(format, content)
  #   Canon::Native.jcs_canonicalize(content)
  #   Canon::Native.equivalent(format, first, second, profile: "default")
  #   Canon::Native.diff(format, first, second, profile: "default")
  #   Canon::Native.semantic_diff(format, first, second, profile: "default")
  #   Canon::Native.semantic_diff_options(format, first, second, options)
  #   Canon::Native.semantic_equivalent(format, first, second, profile: "default")
  #   Canon::Native.patch_generate(format, first, second)
  #   Canon::Native.patch_apply(format, target, patch)
  #   Canon::Native.merge_patch(format, target, patch)
  #   Canon::Native.merge_patch_generate(format, first, second)
  #   Canon::Native.merge(format, base, ours, theirs)
  #   Canon::Native.cbor_canonical_form(bytes)
  #   Canon::Native.cbor_canonical_digest(bytes)
  #   Canon::Native.cbor_equivalent(first, second)
  #   Canon::Native.cbor_diff(first, second)
  #   Canon::Native.rdfc_canonicalize(nquads)
  #   Canon::Native.rdfc_canonical_digest(nquads)
  #   Canon::Native.rdfc_equivalent(first, second)
  #   Canon::Native.rdfc_diff(first, second)
  #   Canon::Native.xml_excl_c14n(xml, with_comments: false,
  #                               inclusive_ns_prefixes: [], xpath: nil)
  #   Canon::Native.xml_c14n_subset(xml, xpath, with_comments: false)
  #   Canon::Native.toml_canonical_form(content)
  #   Canon::Native.toml_canonical_digest(content)
  #   Canon::Native.toml_equivalent(first, second)
  #   Canon::Native.toml_diff(first, second, strict_key_order: false)
  #   Canon::Native.jsonld_canonical_rdf(input)
  #   Canon::Native.jsonld_canonical_digest(input)
  #   Canon::Native.jsonld_equivalent(first, second)
  #   Canon::Native.yaml_multidoc_canonical_form(input)
  #   Canon::Native.yaml_multidoc_canonical_digest(input)
  #   Canon::Native.yaml_multidoc_digests(input)
  #   Canon::Native.yaml_multidoc_equivalent(first, second)
  #   Canon::Native.jsonl_canonical_form(input, sorted: false)
  #   Canon::Native.jsonl_canonical_digest(input, sorted: false)
  #   Canon::Native.jsonl_digests(input, sorted: false)
  #   Canon::Native.jsonl_equivalent(first, second, sorted: false)
  #
  # Streaming (chunk-fed) canonicalization and canonical digest:
  #
  #   stream = Canon::Native::DigestStream.new(format)   # :xml, :json, :yaml
  #   stream.update(chunk)                             # raw bytes of one chunk
  #   stream.finish                                    # lowercase SHA-256 hex
  #
  #   stream = Canon::Native::CanonicalStream.new(format)
  #   stream.update(chunk)   # -> the canonical bytes completed by this chunk
  #   stream.finish          # -> the trailing canonical bytes
  #
  # The stream classes are stateful per object (each stream owns its
  # engine state; nothing is shared between streams) and exist only
  # when the compiled extension is loaded. `Canon::Native.enabled?`
  # resolves the `native:` engine option (`:auto`, `true`, `false`)
  # accepted by the Canon JSON/JCS, CBOR, RDFC-1.0, JSON-LD, TOML,
  # multi-document, XML C14N and streaming entry points, mirroring
  # `Canon::Merge`.
  #
  # The CBOR entry points follow canon-rs 0.1.13's deterministic CBOR
  # face (RFC 8949 Section 4.2.1) and mirror {Canon::Cbor}: inputs are
  # Strings of bytes (read as bytes regardless of encoding; a non-String
  # raises ArgumentError), `cbor_canonical_form` returns the canonical
  # bytes as an ASCII-8BIT String, `cbor_canonical_digest` returns the
  # lowercase SHA-256 hex String, `cbor_equivalent` answers a Boolean,
  # and `cbor_diff` returns the wasm-face diff JSON decoded into String-
  # keyed Hashes: `{ "equivalent", "differences" }` where each
  # difference is `{ "path", "kind", "message", "value_a", "value_b" }`
  # (`kind` one of `"missing_node"`, `"extra_node"`, `"type_mismatch"`,
  # `"value_mismatch"`; `value_a` / `value_b` are diagnostic-notation
  # Strings or nil).
  #
  # The RDFC entry points follow canon-rs 0.1.13's RDF Dataset
  # Canonicalization 1.0 face and mirror {Canon::Rdfc}: N-Quads inputs
  # are UTF-8 Strings, `rdfc_canonicalize` returns the canonical
  # N-Quads String, `rdfc_canonical_digest` the lowercase SHA-256 hex
  # String, `rdfc_equivalent` a Boolean, and `rdfc_diff` the wasm-face
  # diff JSON decoded into String-keyed Hashes: `{ "equivalent",
  # "differences" }` where each difference is `{ "graph", "kind",
  # "message", "statement" }` (`kind` one of `"missing_quad"`,
  # `"extra_quad"`).
  #
  # Semantic entry points return the semantic result decoded from
  # canon-rs's JSON contract (String keys, the `JSON.parse` shape:
  # `"format"`, `"algorithm"`, `"profile"`, `"equivalent"`, `"summary"`,
  # `"differences"`, `"operations"`, `"statistics"`, `"matches"`,
  # `"matcher"`). `semantic_diff_options` takes the options as a Hash
  # (Symbol or String keys) or a JSON object string: `profile`,
  # `similarity_threshold`, `hash_matching`, `similarity_matching`,
  # `propagation`, `match_by` (a spec string, or `{ attribute: "id" }` /
  # `{ key: "id" }`), `rename_detection`, `rename_threshold`,
  # `move_matching`, `max_node_count`.
  #
  # Patch entry points follow canon-rs 0.1.13: `patch_generate` returns
  # the RFC 6902 operations as an Array of String-keyed Hashes for JSON
  # and YAML, and the RFC 5261 `<diff>` document text for XML;
  # `patch_apply` and `merge_patch` take the patch document text and
  # return the patched canonical form; `merge_patch_generate` returns
  # the RFC 7396 merge patch value.
  #
  # `merge` is the structural three-way merge for JSON, YAML, TOML, XML
  # and HTML (canon-rs 0.1.13; `string` raises Canon::Error): it returns
  # a Symbol-keyed Hash `{ merged:, conflicts:, clean: }` where each
  # conflict is a Symbol-keyed Hash `{ path:, base:, ours:, theirs:,
  # reason: }` with `reason` one of `:value`, `:add_add`,
  # `:modify_delete`, `:sequence_overlap`. The optional
  # `identity_attribute:` keyword (`String`; nil selects the format
  # default `xml:id`/`id`, `""` disables identity alignment) controls
  # XML/HTML child alignment.
  #
  # The canon-rs 0.1.13 canonicalization extensions follow the canon-rs
  # surface and wasm-face naming:
  #
  # * `xml_excl_c14n` / `xml_c14n_subset` — W3C Exclusive XML
  #   Canonicalization (with `inclusive_ns_prefixes:` and `xpath:`) and
  #   C14N 1.1 node-set (subset) canonicalization.
  # * `toml_canonical_form` / `toml_canonical_digest` /
  #   `toml_equivalent` — canonical TOML 1.1 form, SHA-256 digest and
  #   data-model equivalence. `toml_diff` returns the comparison-result
  #   Hash shape of {.diff} (Symbol keys, `diff_code` integers and raw
  #   `DiffValue` values; `strict_key_order:` selects the strict
  #   profile).
  # * `jsonld_canonical_rdf` / `jsonld_canonical_digest` /
  #   `jsonld_equivalent` — JSON-LD 1.1 expansion to RDF under RDFC-1.0
  #   with default options (no base, no remote contexts).
  # * `yaml_multidoc_canonical_form` / `yaml_multidoc_canonical_digest` /
  #   `yaml_multidoc_digests` / `yaml_multidoc_equivalent` — YAML
  #   multi-document streams.
  # * `jsonl_canonical_form` / `jsonl_canonical_digest` /
  #   `jsonl_digests` / `jsonl_equivalent` — JSON Lines streams;
  #   `sorted: true` selects the sorted-set dataset mode.
  module Native
    # Raised when the native extension was not built or cannot be loaded.
    class NotBuiltError < StandardError; end

    BUILD_HINT = <<~TEXT.freeze
      The Canon::Native Rust engine is not built or could not be loaded.
      Build it from the repository root with:

        bundle exec rake native:build

      (or: cd ext/canon_native && cargo build --release, then copy the
      resulting shared library to lib/canon/native/canon_native.#{RbConfig::CONFIG['DLEXT']}).

      Alternatively point CANON_NATIVE_LIB at a compiled extension file.
    TEXT

    # Candidate shared objects: an explicit CANON_NATIVE_LIB override,
    # otherwise the installed path beside this file followed by the
    # development Cargo output (only when already named for Ruby's
    # require).
    def self.extension_candidates
      override = ENV.fetch("CANON_NATIVE_LIB", nil)
      return [override] if override && !override.empty?

      dlext = RbConfig::CONFIG["DLEXT"]
      release = File.expand_path("../../ext/canon_native/target/release", __dir__)
      [
        File.join(__dir__, "native", "canon_native.#{dlext}"),
        File.join(__dir__, "native", "canon_native.so"),
        File.join(__dir__, "native", "canon_native.bundle"),
        File.join(release, "canon_native.#{dlext}"),
        File.join(release, "canon_native.bundle"),
      ].uniq
    end

    # Resolves a caller's `native:` engine option to a Boolean:
    # `:auto` follows {available?}, `true` and `false` force the lane,
    # and any other value raises `Canon::Error` (the same contract as
    # `Canon::Merge`).
    #
    # @param option [Symbol, Boolean] :auto, true or false
    # @return [Boolean] whether the native engine should serve the call
    # @raise [Canon::Error] for any value other than :auto, true or false
    def self.enabled?(option)
      case option
      when true then true
      when false then false
      when :auto then available?
      else
        raise Canon::Error,
              "Unsupported native option: #{option.inspect} " \
              "(expected :auto, true or false)"
      end
    end

    # Feature detection for the native fast paths. Returns a frozen
    # Hash describing whether the compiled extension is loaded, its
    # version, the operations and formats it serves, and the paths that
    # automatically route through it under `native: :auto`.
    #
    # Both the loaded and the pure-Ruby fallback shapes contain the same
    # keys (`operations` always has every operation group); when the
    # extension is absent, list values are empty and boolean values are
    # false.
    #
    # @return [Hash] frozen capability description
    def self.capabilities
      return UNAVAILABLE_CAPABILITIES unless available?

      {
        available: true,
        version: version,
        operations: AVAILABLE_CAPABILITY_OPERATIONS,
        automatic: AUTOMATIC_CAPABILITY_PATHS,
      }.freeze
    end

    # Capability groups and automatic-routing paths returned by
    # {capabilities} when the extension is loaded.
    AVAILABLE_CAPABILITY_OPERATIONS = {
      canonicalization: %i[xml json yaml html toml].freeze,
      xml_c14n: %i[exclusive subset].freeze,
      streaming: %i[xml json yaml].freeze,
      jcs: true,
      cbor: true,
      rdfc: true,
      jsonld: true,
      toml: true,
      multidoc: %i[yaml jsonl].freeze,
      semantic_diff: %i[xml json yaml].freeze,
      merge: %i[json yaml toml xml html].freeze,
      patch: %i[xml json yaml].freeze,
    }.freeze

    # Paths that automatically select the native engine under
    # `native: :auto` when the extension is loaded.
    AUTOMATIC_CAPABILITY_PATHS = %i[
      jcs jsonl cbor rdfc jsonld toml yaml_multidoc xml_streaming
      xml_excl_c14n semantic_diff merge
    ].freeze

    # Capability description when the extension is not built.
    UNAVAILABLE_CAPABILITIES = {
      available: false,
      version: nil,
      operations: {
        canonicalization: [].freeze,
        xml_c14n: [].freeze,
        streaming: [].freeze,
        jcs: false,
        cbor: false,
        rdfc: false,
        jsonld: false,
        toml: false,
        multidoc: [].freeze,
        semantic_diff: [].freeze,
        merge: [].freeze,
        patch: [].freeze,
      }.freeze,
      automatic: [].freeze,
    }.freeze

    # Installed only when no compiled extension was loaded: the
    # absent-extension surface answers `available? == false` and raises
    # NotBuiltError with the build instructions on use.
    def self.install_not_built_fallbacks!
      class << self
        def available?
          false
        end

        def version
          raise NotBuiltError, BUILD_HINT
        end

        def canonical_form(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def canonical_bytes(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def canonical_digest(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def ruby_canonical_form(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def ruby_canonical_digest(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def jcs_canonicalize(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def equivalent(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def diff(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def semantic_diff(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def semantic_diff_options(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def semantic_equivalent(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def patch_generate(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def patch_apply(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def merge_patch(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def merge_patch_generate(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def merge(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def cbor_canonical_form(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def cbor_canonical_digest(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def cbor_equivalent(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def cbor_diff(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def rdfc_canonicalize(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def rdfc_canonical_digest(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def rdfc_equivalent(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def rdfc_diff(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def xml_excl_c14n(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def xml_c14n_subset(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def toml_canonical_form(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def toml_canonical_digest(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def toml_equivalent(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def toml_diff(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def jsonld_canonical_rdf(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def jsonld_canonical_digest(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def jsonld_equivalent(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def yaml_multidoc_canonical_form(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def yaml_multidoc_canonical_digest(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def yaml_multidoc_digests(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def yaml_multidoc_equivalent(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def jsonl_canonical_form(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def jsonl_canonical_digest(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def jsonl_digests(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def jsonl_equivalent(*_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end
      end
    end
  end
end

native_path = Canon::Native.extension_candidates.find { |path| File.file?(path) }
loaded = false
if native_path
  begin
    require native_path
    loaded = true
  rescue LoadError => e
    raise Canon::Native::NotBuiltError,
          "Canon::Native failed to load #{native_path}: #{e.message}\n\n" \
          "#{Canon::Native::BUILD_HINT}"
  end
end
Canon::Native.install_not_built_fallbacks! unless loaded
