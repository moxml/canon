# frozen_string_literal: true

module Canon
  module Jsonld
    # JSON-LD 1.1 context processing (Section 4.1), Create Term Definition
    # (Section 4.2) and IRI Expansion (Section 5.2), with the static /
    # offline context loader and the context-depth hazard limit. Mirrors
    # `canon_rs::jsonld::context`.
    module Context
      # Boolean values accepted for @protected.
      BOOLEAN_VALUES = [true, false].freeze

      # Term-definition @container keywords.
      GRAPH_CONTAINER_KEYWORDS = ["@graph", "@id", "@index", "@set"].freeze
      SET_CONTAINER_KEYWORDS = [
        "@set", "@index", "@id", "@type", "@language"
      ].freeze

      # A term definition (JSON-LD 1.1 Section 4.2).
      class TermDefinition
        attr_accessor :iri, :reverse, :type_mapping, :language, :direction,
                      :language_explicit, :direction_explicit,
                      :container, :index_mapping, :prefix, :protected, :nest,
                      :local_context, :local_context_explicit, :base_url

        def initialize
          @iri = nil
          @reverse = false
          @type_mapping = nil
          @language = nil
          @direction = nil
          @language_explicit = false
          @direction_explicit = false
          @container = []
          @index_mapping = nil
          @prefix = false
          @protected = false
          @nest = nil
          @local_context = nil
          @local_context_explicit = false
          @base_url = nil
        end

        # Compares all definition fields other than `protected` (the
        # specification's protected-term redefinition check).
        def same_definition?(other)
          @iri == other.iri && @reverse == other.reverse &&
            @type_mapping == other.type_mapping &&
            @language == other.language && @direction == other.direction &&
            @language_explicit == other.language_explicit &&
            @direction_explicit == other.direction_explicit &&
            @container == other.container &&
            @index_mapping == other.index_mapping &&
            @prefix == other.prefix && @nest == other.nest &&
            @local_context == other.local_context &&
            @local_context_explicit == other.local_context_explicit &&
            @base_url == other.base_url
        end

        def container?(keyword)
          @container.include?(keyword)
        end

        def dup
          copy = TermDefinition.new
          copy.iri = @iri
          copy.reverse = @reverse
          copy.type_mapping = @type_mapping
          copy.language = @language
          copy.direction = @direction
          copy.language_explicit = @language_explicit
          copy.direction_explicit = @direction_explicit
          copy.container = @container.dup
          copy.index_mapping = @index_mapping
          copy.prefix = @prefix
          copy.protected = @protected
          copy.nest = @nest
          copy.local_context = @local_context
          copy.local_context_explicit = @local_context_explicit
          copy.base_url = @base_url
          copy
        end
      end

      # The active context (JSON-LD 1.1 Section 4.1).
      class ActiveContext
        attr_accessor :base, :original_base, :vocab, :language, :direction,
                      :terms, :previous_context

        def initialize(base: nil, original_base: nil)
          @base = base
          @original_base = original_base
          @vocab = nil
          @language = nil
          @direction = nil
          @terms = {}
          @previous_context = nil
        end

        def term(name)
          @terms[name]
        end

        def protected_terms?
          @terms.any? { |_name, definition| definition.protected }
        end

        def dup
          copy = ActiveContext.new(base: @base, original_base: @original_base)
          copy.vocab = @vocab
          copy.language = @language
          copy.direction = @direction
          copy.terms = @terms.transform_values(&:dup)
          copy.previous_context = @previous_context&.dup
          copy
        end
      end

      module_function

      def jsonld_error(message)
        Canon::JsonLdError.new(message)
      end

      def remote_context_error(message)
        Canon::JsonLdRemoteContextError.new(message)
      end

      def resolve_context_url(url, base_url)
        base_url ? Iri.resolve(base_url, url) : url
      end

      def load_remote_context(proc, url)
        cached = proc.context_cache[url]
        return [cached[:context], cached[:document_url]] if cached

        source = proc.loader&.call(url)
        unless source
          raise remote_context_error(
            "remote context refused: #{url} is not registered in the " \
            "static context loader and no explicit resolver supplied it " \
            "(canon performs no network access)",
          )
        end
        document =
          if source.is_a?(String)
            parse_json_text(source, "invalid remote context document " \
                                    "at #{url}")
          else
            source
          end
        context = Canon::Jsonld.context_document(document,
                                                 "remote context #{url}")
        proc.context_cache[url] = { context: context, document_url: url }
        [context, url]
      end

      def parse_json_text(text, what)
        Canon::JsonParsing.parse(text, strict_duplicate_keys: true)
      rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError => e
        raise jsonld_error("#{what}: #{e.message}")
      end

      # Context Processing Algorithm (JSON-LD 1.1 Section 4.1).
      def process(proc, active, local_context, base_url, remote_contexts,
                  override_protected: false, propagate: true,
                  validate_scoped_context: true)
        result = active.dup
        if local_context.is_a?(Hash) && local_context.key?("@propagate")
          flag = local_context["@propagate"]
          unless [true, false].include?(flag)
            raise jsonld_error("invalid @propagate value")
          end

          propagate = flag
        end
        if !propagate && result.previous_context.nil?
          result.previous_context = active.dup
        end
        items = local_context.is_a?(Array) ? local_context : [local_context]
        items.each do |context|
          case context
          when nil
            if !override_protected && result.protected_terms?
              raise jsonld_error(
                "invalid context nullification: protected term definitions " \
                "are active",
              )
            end
            previous_result = propagate ? nil : result.dup
            original_base = result.original_base
            result = ActiveContext.new(base: original_base,
                                       original_base: original_base)
            result.previous_context = previous_result if previous_result
          when String
            resolved = resolve_context_url(context, base_url)
            unless Iri.absolute_iri?(resolved)
              raise remote_context_error(
                "loading remote context failed: cannot resolve context URL " \
                "#{context.inspect} without a base URL",
              )
            end
            if !validate_scoped_context && remote_contexts.include?(resolved)
              next
            end
            if remote_contexts.length >= proc.options.max_context_depth
              raise Canon::SizeLimitExceededError.new(
                :jsonld_context_depth, remote_contexts.length + 1,
                proc.options.max_context_depth
              )
            end
            remote_contexts << resolved
            loaded_context, document_url = load_remote_context(proc, resolved)
            result = process(
              proc, result, loaded_context, document_url,
              remote_contexts.dup, override_protected: false, propagate: true,
                                   validate_scoped_context: validate_scoped_context
            )
          when Hash
            result = process_definition(
              proc, result, context, base_url, remote_contexts,
              override_protected: override_protected,
              validate_scoped_context: validate_scoped_context
            )
          else
            raise jsonld_error("invalid local context")
          end
        end
        result
      end

      def process_definition(proc, result, context, base_url, remote_contexts,
                             override_protected:, validate_scoped_context:)
        if context.key?("@version")
          version = context["@version"]
          unless version.is_a?(Float) && (version - 1.1).abs < 1e-12
            raise jsonld_error(
              "invalid @version value (JSON-LD 1.1 requires 1.1)",
            )
          end
        end

        if context.key?("@import")
          import_url = context["@import"]
          unless import_url.is_a?(String)
            raise jsonld_error("invalid @import value: must be a string")
          end

          resolved = resolve_context_url(import_url, base_url)
          unless Iri.absolute_iri?(resolved)
            raise remote_context_error(
              "loading remote context failed: cannot resolve @import URL " \
              "#{import_url.inspect} without a base URL",
            )
          end
          imported, = load_remote_context(proc, resolved)
          unless imported.is_a?(Hash)
            raise jsonld_error(
              "invalid remote context: @import context must be an object",
            )
          end
          if imported.key?("@import")
            raise jsonld_error(
              "invalid context entry: @import context may not contain @import",
            )
          end
          merged = imported.dup
          context.each do |key, value|
            next if key == "@import"

            merged[key] = value
          end
          return process_definition(
            proc, result, merged, base_url, remote_contexts,
            override_protected: override_protected,
            validate_scoped_context: validate_scoped_context
          )
        end

        if context.key?("@base") && remote_contexts.empty?
          base_value = context["@base"]
          if base_value.nil?
            result.base = nil
          elsif base_value.is_a?(String)
            if Iri.has_scheme?(base_value)
              result.base = base_value
            elsif result.base
              result.base = Iri.resolve(result.base, base_value)
            else
              raise jsonld_error(
                "invalid base IRI: #{base_value.inspect} is relative and no " \
                "base IRI is set",
              )
            end
          else
            raise jsonld_error("invalid base IRI: must be a string or null")
          end
        end

        if context.key?("@vocab")
          vocab_value = context["@vocab"]
          if vocab_value.nil?
            result.vocab = nil
          elsif vocab_value.is_a?(String)
            params = {
              base_url: base_url, override_protected: override_protected,
              protected: false,
              validate_scoped_context: validate_scoped_context,
              remote_contexts: remote_contexts.dup
            }
            expanded = expand_iri_ctx(proc, result, vocab_value,
                                      document_relative: true, vocab: true,
                                      local_context: nil, defined: nil,
                                      params: params)
            unless expanded && Iri.absolute_iri?(expanded)
              raise jsonld_error(
                "invalid vocab mapping: #{vocab_value.inspect} does not " \
                "expand to an IRI",
              )
            end
            result.vocab = expanded
          else
            raise jsonld_error(
              "invalid vocab mapping: must be a string or null",
            )
          end
        end

        if context.key?("@language")
          language_value = context["@language"]
          if language_value.nil?
            result.language = nil
          elsif language_value.is_a?(String)
            result.language = language_value
          else
            raise jsonld_error(
              "invalid default language: must be a string or null",
            )
          end
        end

        if context.key?("@direction")
          direction_value = context["@direction"]
          if direction_value.nil?
            result.direction = nil
          elsif ["ltr", "rtl"].include?(direction_value)
            result.direction = direction_value
          else
            raise jsonld_error(
              "invalid base direction: must be \"ltr\", \"rtl\" or null",
            )
          end
        end

        protected_flag = if context.key?("@protected")
                           flag = context["@protected"]
                           unless [true, false].include?(flag)
                             raise jsonld_error(
                               "invalid @protected value: must be a boolean",
                             )
                           end
                           flag
                         else
                           false
                         end

        params = {
          base_url: base_url, override_protected: override_protected,
          protected: protected_flag,
          validate_scoped_context: validate_scoped_context,
          remote_contexts: remote_contexts.dup
        }
        defined = {}
        reserved = ["@base", "@direction", "@import", "@language",
                    "@propagate", "@protected", "@version", "@vocab"]
        context.each_key do |key|
          next if reserved.include?(key)

          create_term_definition(proc, result, context, key, defined, params)
        end
        result
      end

      def term_needs_consistency_check?(term)
        return true if term.include?("/")

        index = term.index(":")
        index ? index.positive? && index + 1 < term.length : false
      end

      def ends_with_gen_delim?(iri)
        [":", "/", "?", "#", "[", "]", "@"].include?(iri[-1])
      end

      # Create Term Definition (JSON-LD 1.1 Section 4.2).
      # rubocop:disable Metrics/MethodLength
      def create_term_definition(proc, active, local_context, term, defined,
                                 params)
        return if defined[term] == true
        raise jsonld_error("cyclic IRI mapping: #{term.inspect}") if defined[term] == false

        raise jsonld_error("invalid term definition: the empty term") if term.empty?

        defined[term] = false
        value = local_context[term]

        if term == "@type"
          unless value.is_a?(Hash)
            raise jsonld_error(
              "keyword redefinition: @type may only carry @container/@protected",
            )
          end

          if value.empty?
            raise jsonld_error(
              "keyword redefinition: @type definition must not be empty",
            )
          end
          container = []
          protected_flag = params[:protected]
          value.each do |key, entry|
            case key
            when "@container"
              unless entry == "@set"
                raise jsonld_error(
                  "keyword redefinition: @type may only use @container: @set",
                )
              end
              container = ["@set"]
            when "@protected"
              unless BOOLEAN_VALUES.include?(entry)
                raise jsonld_error(
                  "invalid @protected value: must be a boolean",
                )
              end
              protected_flag = entry
            else
              raise jsonld_error(
                "keyword redefinition: @type may only carry @container and " \
                "@protected",
              )
            end
          end
          definition = TermDefinition.new
          definition.iri = "@type"
          definition.container = container
          definition.protected = protected_flag
          previous = active.terms[term]
          if !params[:override_protected] && previous&.protected
            unless definition.same_definition?(previous)
              raise jsonld_error("protected term redefinition: \"@type\" is protected")
            end

            definition = previous
          end
          active.terms[term] = definition
          defined[term] = true
          return
        end

        if Iri.keyword?(term)
          raise jsonld_error(
            "keyword redefinition: #{term.inspect} cannot be overridden",
          )
        end
        if Iri.looks_like_keyword?(term)
          defined[term] = true
          return
        end

        previous_definition = active.terms.delete(term)
        value_object, simple_term =
          case value
          when nil
            [{ "@id" => nil }, false]
          when String
            [{ "@id" => value }, true]
          when Hash
            [value, false]
          else
            raise jsonld_error(
              "invalid term definition for #{term.inspect}",
            )
          end

        definition = TermDefinition.new
        definition.protected = params[:protected]

        if value_object.key?("@protected")
          flag = value_object["@protected"]
          unless [true, false].include?(flag)
            raise jsonld_error("invalid @protected value: must be a boolean")
          end

          definition.protected = flag
        end

        if value_object.key?("@type")
          type_string = value_object["@type"]
          unless type_string.is_a?(String)
            raise jsonld_error("invalid type mapping: @type must be a string")
          end

          expanded = expand_iri_ctx(proc, active, type_string,
                                    document_relative: false, vocab: true,
                                    local_context: local_context,
                                    defined: defined, params: params)
          unless expanded
            raise jsonld_error(
              "invalid type mapping: #{type_string.inspect} expands to nothing",
            )
          end
          allowed = ["@id", "@json", "@none", "@vocab"].include?(expanded)
          unless allowed || Iri.has_scheme?(expanded)
            raise jsonld_error(
              "invalid type mapping: #{type_string.inspect} does not expand " \
              "to an IRI",
            )
          end
          definition.type_mapping = expanded
        end

        if value_object.key?("@reverse")
          if value_object.key?("@id") || value_object.key?("@nest")
            raise jsonld_error(
              "invalid reverse property: @reverse may not combine with " \
              "@id or @nest",
            )
          end
          reverse_string = value_object["@reverse"]
          unless reverse_string.is_a?(String)
            raise jsonld_error(
              "invalid IRI mapping: @reverse must be a string",
            )
          end
          if Iri.looks_like_keyword?(reverse_string)
            defined[term] = true
            return
          end
          expanded = expand_iri_ctx(proc, active, reverse_string,
                                    document_relative: false, vocab: true,
                                    local_context: local_context,
                                    defined: defined, params: params)
          unless expanded
            raise jsonld_error(
              "invalid IRI mapping: @reverse #{reverse_string.inspect} " \
              "expands to nothing",
            )
          end
          unless Iri.absolute_iri?(expanded)
            raise jsonld_error(
              "invalid IRI mapping: @reverse #{reverse_string.inspect} does " \
              "not expand to an IRI",
            )
          end
          definition.iri = expanded
          if value_object.key?("@container")
            container = value_object["@container"]
            case container
            when "@set", "@index"
              definition.container = [container]
            when nil
              nil
            else
              raise jsonld_error(
                "invalid reverse property: @container must be @set, @index " \
                "or null",
              )
            end
          end
          definition.reverse = true
          active.terms[term] = definition
          defined[term] = true
          return
        end

        explicit_id = value_object.key?("@id") ? value_object["@id"] : :absent
        explicit_id_differs =
          case explicit_id
          when :absent then false
          when String then explicit_id != term
          else true
          end

        if explicit_id_differs
          if explicit_id.nil?
            definition.iri = nil
          else
            unless explicit_id.is_a?(String)
              raise jsonld_error(
                "invalid IRI mapping: @id must be a string or null",
              )
            end
            if !Iri.keyword?(explicit_id) &&
                Iri.looks_like_keyword?(explicit_id)
              defined[term] = true
              return
            end
            expanded = expand_iri_ctx(proc, active, explicit_id,
                                      document_relative: false, vocab: true,
                                      local_context: local_context,
                                      defined: defined, params: params)
            unless expanded
              raise jsonld_error(
                "invalid IRI mapping: @id #{explicit_id.inspect} expands to " \
                "nothing",
              )
            end
            if Iri.keyword?(expanded)
              if expanded == "@context"
                raise jsonld_error(
                  "invalid keyword alias: @context cannot be aliased",
                )
              end
            elsif !Iri.absolute_iri?(expanded)
              raise jsonld_error(
                "invalid IRI mapping: #{explicit_id.inspect} does not expand " \
                "to an IRI",
              )
            end
            definition.iri = expanded
          end

          if definition.iri
            mapped = definition.iri
            if term_needs_consistency_check?(term)
              defined[term] = true
              check = expand_iri_ctx(proc, active, term,
                                     document_relative: false, vocab: true,
                                     local_context: local_context,
                                     defined: defined, params: params)
              unless check == mapped
                raise jsonld_error(
                  "invalid IRI mapping: term #{term.inspect} conflicts with " \
                  "its @id mapping",
                )
              end
            end
            if !term.include?(":") && !term.include?("/") && simple_term &&
                ((Iri.has_scheme?(mapped) && ends_with_gen_delim?(mapped)) ||
                 Iri.blank_node_id?(mapped))
              definition.prefix = true
            end
          end
        elsif (colon = term.index(":"))
          if colon.positive?
            prefix = term[0...colon]
            suffix = term[(colon + 1)..]
            if local_context.key?(prefix) && defined[prefix] != true
              create_term_definition(proc, active, local_context, prefix,
                                     defined, params)
            end
            prefix_definition = active.terms[prefix]
            definition.iri =
              if prefix_definition&.iri
                "#{prefix_definition.iri}#{suffix}"
              else
                term
              end
          else
            definition.iri = derive_term_iri(proc, active, term, local_context,
                                             defined, params)
          end
        else
          definition.iri = derive_term_iri(proc, active, term, local_context,
                                           defined, params)
        end

        if value_object.key?("@container")
          definition.container = validate_container(value_object["@container"])
          if definition.container?("@type")
            case definition.type_mapping
            when nil
              definition.type_mapping = "@id"
            when "@id", "@vocab"
              nil
            else
              raise jsonld_error(
                "invalid type mapping: @type container requires @id or @vocab",
              )
            end
          end
        end

        if value_object.key?("@index")
          unless definition.container?("@index")
            raise jsonld_error(
              "invalid term definition: @index mapping requires an @index " \
              "container",
            )
          end
          index_string = value_object["@index"]
          unless index_string.is_a?(String)
            raise jsonld_error(
              "invalid term definition: @index mapping must be a string",
            )
          end
          expanded = expand_iri_ctx(proc, active, index_string,
                                    document_relative: false, vocab: true,
                                    local_context: local_context,
                                    defined: defined, params: params)
          unless expanded && Iri.has_scheme?(expanded)
            raise jsonld_error(
              "invalid term definition: @index #{index_string.inspect} does " \
              "not expand to an IRI",
            )
          end
          definition.index_mapping = index_string
        end

        if value_object.key?("@context")
          scoped_context = value_object["@context"]
          begin
            process(proc, active, scoped_context, params[:base_url],
                    params[:remote_contexts].dup,
                    override_protected: true, propagate: true,
                    validate_scoped_context: false)
          rescue Canon::SizeLimitExceededError, Canon::JsonLdRemoteContextError
            raise
          rescue Canon::Error => e
            raise jsonld_error("invalid scoped context: #{e.message}")
          end
          definition.local_context = scoped_context
          definition.local_context_explicit = true
          definition.base_url = params[:base_url]
        end

        if value_object.key?("@language") && !value_object.key?("@type")
          language_value = value_object["@language"]
          if language_value.nil? || language_value.is_a?(String)
            definition.language = language_value
            definition.language_explicit = true
          else
            raise jsonld_error(
              "invalid language mapping: must be a string or null",
            )
          end
        end

        if value_object.key?("@direction") && !value_object.key?("@type")
          direction_value = value_object["@direction"]
          if direction_value.nil? || ["ltr", "rtl"].include?(direction_value)
            definition.direction = direction_value
            definition.direction_explicit = true
          else
            raise jsonld_error(
              "invalid base direction: @direction must be \"ltr\", \"rtl\" " \
              "or null",
            )
          end
        end

        if value_object.key?("@nest")
          nest_string = value_object["@nest"]
          unless nest_string.is_a?(String)
            raise jsonld_error("invalid @nest value: must be a string")
          end
          if Iri.keyword?(nest_string) && nest_string != "@nest"
            raise jsonld_error(
              "invalid @nest value: must not be a keyword other than @nest",
            )
          end
          definition.nest = nest_string
        end

        if value_object.key?("@prefix")
          if term.include?(":") || term.include?("/")
            raise jsonld_error(
              "invalid term definition: @prefix may not be used on terms " \
              "containing ':' or '/'",
            )
          end
          prefix_value = value_object["@prefix"]
          unless [true, false].include?(prefix_value)
            raise jsonld_error("invalid @prefix value: must be a boolean")
          end

          definition.prefix = prefix_value
          if definition.prefix && Iri.keyword?(definition.iri.to_s)
            raise jsonld_error(
              "invalid term definition: a prefix term may not map to a keyword",
            )
          end
        end

        allowed_entries = ["@id", "@reverse", "@container", "@context",
                           "@direction", "@index", "@language", "@nest",
                           "@prefix", "@protected", "@type"]
        value_object.each_key do |key|
          next if allowed_entries.include?(key)

          raise jsonld_error(
            "invalid term definition: unsupported entry #{key.inspect} for " \
            "term #{term.inspect}",
          )
        end

        if !params[:override_protected] && previous_definition&.protected
          unless definition.same_definition?(previous_definition)
            raise jsonld_error(
              "protected term redefinition: #{term.inspect} is protected",
            )
          end
          definition = previous_definition
        end

        active.terms[term] = definition
        defined[term] = true
      end

      # rubocop:enable Metrics/MethodLength
      def derive_term_iri(proc, active, term, local_context, defined, params)
        if term.include?("/")
          expanded = expand_iri_ctx(proc, active, term,
                                    document_relative: true, vocab: true,
                                    local_context: local_context,
                                    defined: defined, params: params)
          unless expanded && Iri.has_scheme?(expanded)
            raise jsonld_error(
              "invalid IRI mapping: relative IRI term #{term.inspect} does " \
              "not expand to an IRI",
            )
          end
          return expanded
        end
        return "@type" if term == "@type"

        vocab = active.vocab
        unless vocab
          raise jsonld_error(
            "invalid IRI mapping: term #{term.inspect} has no @vocab mapping",
          )
        end
        "#{vocab}#{term}"
      end

      def validate_container(value)
        allowed = ["@graph", "@id", "@index", "@language", "@list", "@set",
                   "@type"]
        case value
        when String
          unless allowed.include?(value)
            raise jsonld_error("invalid container mapping: #{value.inspect}")
          end

          [value]
        when Array
          keywords = []
          value.each do |item|
            unless item.is_a?(String)
              raise jsonld_error(
                "invalid container mapping: non-string entry",
              )
            end
            unless allowed.include?(item)
              raise jsonld_error(
                "invalid container mapping: #{item.inspect}",
              )
            end
            if keywords.include?(item)
              raise jsonld_error(
                "invalid container mapping: duplicate #{item.inspect}",
              )
            end
            keywords << item
          end
          raise jsonld_error("invalid container mapping: empty array") if keywords.empty?
          return keywords if keywords.length == 1
          if keywords.include?("@list")
            raise jsonld_error(
              "invalid container mapping: @list may not be combined",
            )
          end
          if keywords.include?("@graph")
            others_ok = keywords.all? do |keyword|
              GRAPH_CONTAINER_KEYWORDS.include?(keyword)
            end
            id_or_index = (keywords.include?("@id") ? 1 : 0) +
              (keywords.include?("@index") ? 1 : 0)
            unless others_ok && id_or_index <= 1 &&
                !(id_or_index.zero? && !keywords.include?("@set"))
              raise jsonld_error(
                "invalid container mapping: @graph combines only with @id or " \
                "@index, optionally @set",
              )
            end
          else
            unless keywords.include?("@set")
              raise jsonld_error(
                "invalid container mapping: combined containers require @set",
              )
            end
            others_ok = keywords.all? do |keyword|
              SET_CONTAINER_KEYWORDS.include?(keyword)
            end
            unless others_ok
              raise jsonld_error(
                "invalid container mapping: invalid combination",
              )
            end
          end
          keywords
        else
          raise jsonld_error(
            "invalid container mapping: must be a string or array",
          )
        end
      end

      # IRI Expansion (JSON-LD 1.1 Section 5.2) during context processing.
      def expand_iri_ctx(proc, active, value, document_relative:, vocab:,
                         local_context:, defined:, params:)
        return value if Iri.keyword?(value)
        return nil if Iri.looks_like_keyword?(value)

        if local_context && defined
          if local_context.key?(value) && defined[value] != true
            create_term_definition(proc, active, local_context, value,
                                   defined, params)
          end
          if (colon = value.index(":")) && colon.positive?
            prefix = value[0...colon]
            suffix = value[(colon + 1)..]
            if prefix != "_" && !suffix.start_with?("//") &&
                local_context.key?(prefix) && defined[prefix] != true
              create_term_definition(proc, active, local_context, prefix,
                                     defined, params)
            end
          end
        end
        expand_iri_pure(active, value, document_relative, vocab)
      end

      # IRI expansion against an active context without context-processing
      # side effects (the Expansion Algorithm's form).
      def expand_iri_pure(active, value, document_relative, vocab)
        return value if Iri.keyword?(value)
        return nil if Iri.looks_like_keyword?(value)

        definition = active.terms[value]
        if definition
          mapped = definition.iri
          if mapped && Iri.keyword?(mapped)
            return mapped
          elsif mapped && vocab
            return mapped
          elsif mapped.nil? && vocab
            return nil
          end
        end

        if (colon = value.index(":")) && colon.positive?
          prefix = value[0...colon]
          suffix = value[(colon + 1)..]
          return value if prefix == "_" || suffix.start_with?("//")

          prefix_definition = active.terms[prefix]
          if prefix_definition&.prefix && prefix_definition.iri
            return "#{prefix_definition.iri}#{suffix}"
          end
          return value if Iri.has_scheme?(value)
        end

        if vocab && active.vocab
          return "#{active.vocab}#{value}"
        end
        return Iri.resolve_against(active.base, value) if document_relative

        value
      end
    end
  end
end
