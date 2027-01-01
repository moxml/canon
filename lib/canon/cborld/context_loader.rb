# frozen_string_literal: true

module Canon
  module Cborld
    # Context loading and the term-codec map (Context Loading algorithms):
    # loads context definitions from the caller-supplied offline sources,
    # assigns term identifiers in Unicode code point order starting at
    # {Cborld::FIRST_TERM_ID}, and caches context entries by URL or
    # embedded context value.
    #
    # No network access is ever performed: a remote context URL resolves
    # only through the `contexts:` map or an explicit `resolver:` proc;
    # anything else is refused with {Canon::CborLdInvalidContextError}.
    class ContextLoader
      # @return [Hash] context identifier => entry
      attr_reader :context_map

      # @return [Hash{String => Integer}] term => term identifier
      attr_reader :term_to_id

      # @return [Hash{Integer => String}] term identifier => term
      attr_reader :id_to_term

      # @return [Integer] next term identifier to assign
      attr_reader :next_term_id

      # @return [Hash{String => Integer}] fixed keyword term identifiers
      attr_reader :keywords_map

      # @param strategy [Symbol] `:compression` or `:decompression`
      # @param contexts [Hash{String => Hash, String}] static offline
      #   context documents
      # @param resolver [Proc, nil] explicit context resolver
      def initialize(strategy:, contexts: {}, resolver: nil)
        @strategy = strategy
        @contexts = contexts || {}
        @resolver = resolver
        @context_map = {}
        @keywords_map = Cborld::KEYWORDS_TABLE
        @term_to_id = @keywords_map.dup
        @id_to_term = @keywords_map.invert
        @next_term_id = Cborld::FIRST_TERM_ID
        @loading = []
      end

      # Load Context Algorithm: loads one context (URL, embedded map, or
      # nil) and returns its entry `{ context:, term_map: }`.
      #
      # @param identifier [String, Hash, nil]
      # @return [Hash] the context entry
      # @raise [Canon::CborLdInvalidContextError] refused or malformed
      #   context
      # @raise [Canon::SizeLimitExceededError] context depth exceeded
      def load(identifier)
        if (identifier.is_a?(String) || identifier.is_a?(Hash)) &&
            @context_map.key?(identifier)
          return @context_map[identifier]
        end

        if identifier.nil?
          return add_context({}, nil)
        end

        if identifier.is_a?(String)
          with_loading(identifier) do
            context = fetch_context_document(identifier)
            entry = load_context_value(context, identifier)
            @context_map[identifier] ||= entry
            @context_map[identifier]
          end
        elsif identifier.is_a?(Hash)
          entry = add_context(identifier, nil)
          @context_map[identifier] ||= entry
          @context_map[identifier]
        else
          raise CborLdInvalidContextError.new(
            "invalid context value #{identifier.inspect}",
            code: "ERR_INVALID_CONTEXT",
          )
        end
      end

      private

      def with_loading(identifier)
        if @loading.include?(identifier)
          raise CborLdInvalidContextError.new(
            "cyclic remote context reference: #{identifier}",
            code: "ERR_CONTEXT_CYCLE",
          )
        end
        if @loading.length >= Cborld::MAX_CONTEXT_DEPTH
          raise Canon::SizeLimitExceededError.new(
            :cborld_context_depth, @loading.length + 1,
            Cborld::MAX_CONTEXT_DEPTH
          )
        end

        @loading.push(identifier)
        begin
          yield
        ensure
          @loading.pop
        end
      end

      def fetch_context_document(url)
        source = @resolver ? @resolver.call(url) : @contexts[url]
        if source.nil?
          raise CborLdInvalidContextError.new(
            "remote context refused: #{url} is not registered in the " \
            "static context loader and no explicit resolver supplied it " \
            "(canon performs no network access)",
            code: "ERR_REMOTE_CONTEXT_REFUSED",
          )
        end

        document =
          if source.is_a?(String)
            begin
              Canon::Jsonld::Context.parse_json_text(
                source, "invalid remote context document at #{url}"
              )
            rescue Canon::JsonLdError => e
              raise CborLdInvalidContextError.new(
                e.message, code: "ERR_INVALID_CONTEXT"
              )
            end
          else
            source
          end

        begin
          Canon::Jsonld.context_document(document, "remote context #{url}")
        rescue Canon::JsonLdError => e
          raise CborLdInvalidContextError.new(
            e.message, code: "ERR_INVALID_CONTEXT"
          )
        end
      end

      # Processes the `@context` value of a context document: a map or an
      # array of maps/URLs.
      def load_context_value(context, context_url)
        case context
        when Hash
          add_context(context, context_url)
        when Array
          combined_term_map = {}
          combined_context = {}
          context.each do |item|
            entry =
              case item
              when nil then next
              when String then load(item)
              when Hash then add_context(item, nil)
              else
                raise CborLdInvalidContextError.new(
                  "remote context #{context_url} contains an invalid context " \
                  "entry #{item.inspect}",
                  code: "ERR_INVALID_CONTEXT",
                )
              end
            combined_term_map.merge!(entry[:term_map])
            combined_context.merge!(entry[:context])
          end
          entry = { context: combined_context, term_map: combined_term_map }
          @context_map[context_url] = entry if context_url
          entry
        else
          raise CborLdInvalidContextError.new(
            "remote context #{context_url} must contain a context map or " \
            "array, got #{context.class}",
            code: "ERR_INVALID_CONTEXT",
          )
        end
      end

      # Add Context Algorithm.
      def add_context(context, context_url)
        unless context.is_a?(Hash)
          raise CborLdInvalidContextError.new(
            "context must be a map, got #{context.class}",
            code: "ERR_INVALID_CONTEXT",
          )
        end

        if context.key?("@import")
          import_url = context["@import"]
          unless import_url.is_a?(String)
            raise CborLdInvalidContextError.new(
              "context @import must be a string, got #{import_url.class}",
              code: "ERR_INVALID_CONTEXT",
            )
          end
          import_entry = @context_map[import_url] || load_import(import_url)
          context = import_entry[:context].merge(context)
        end

        term_map = {}
        entry = { context: context, term_map: term_map }

        keys = context.keys
        unless keys.all?(String)
          raise CborLdInvalidContextError.new(
            "context keys must be strings",
            code: "ERR_INVALID_CONTEXT",
          )
        end

        is_protected = validate_protected_flag(context)
        keys.sort.each do |term|
          next if @keywords_map.key?(term)

          definition = context[term]
          next if definition.nil?

          new_definition =
            case definition
            when String
              { "@id" => definition }
            when Hash
              definition.dup
            else
              raise CborLdTermDefinitionError.new(
                "invalid JSON-LD term definition for #{term.inspect}; it " \
                "must be a string or an object",
                code: "ERR_INVALID_TERM_DEFINITION",
              )
            end
          new_definition["protected"] = is_protected
          term_map[term] = new_definition

          next if @term_to_id.key?(term)

          term_id = @next_term_id
          @next_term_id += 2
          @term_to_id[term] = term_id
          @id_to_term[term_id] = term
        end

        if context_url
          @context_map[context_url] = entry
        else
          @context_map[context] = entry
        end
        entry
      end

      def validate_protected_flag(context)
        return false unless context.key?("@protected")

        value = context["@protected"]
        unless value.equal?(true) || value.equal?(false)
          raise CborLdInvalidContextError.new(
            "context @protected must be a boolean",
            code: "ERR_INVALID_CONTEXT",
          )
        end
        value
      end

      def load_import(import_url)
        with_loading(import_url) do
          context = fetch_context_document(import_url)
          entry = load_context_value(context, import_url)
          @context_map[import_url] ||= entry
          @context_map[import_url]
        end
      end
    end
  end
end
