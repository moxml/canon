# frozen_string_literal: true

module Canon
  module Cborld
    # The CBOR-LD active context: the term map in effect for an object,
    # together with type terms and the previous active context chain used
    # by the Revert Term Map Algorithm.
    #
    # This is the specification's simplified CBOR-LD context processing
    # (Active Context Processing algorithms), not the full JSON-LD 1.1
    # expansion context.
    class ActiveContext
      # @return [Hash{String => Hash}] term => definition
      attr_reader :term_map

      # @return [ActiveContext, nil] the context this one extends
      attr_reader :previous

      # @return [Array<String>] `@type` and every alias of `@type`
      attr_reader :type_terms

      # Term-definition keys ignored when comparing definitions for the
      # protected-term redefinition check.
      IGNORED_DEFINITION_KEYS = %w[protected propagate].freeze

      class << self
        # Update Term Map Algorithm.
        #
        # @param state [State]
        # @param active_term_map [Hash] the current term map
        # @param contexts [Object] a context, URL, or array of them
        # @param property_scope [Boolean] allow protected overrides
        # @param type_scope [Boolean] non-propagating by default
        # @return [Hash] the updated term map
        def update_term_map(state, active_term_map, contexts,
                            property_scope: false, type_scope: false)
          if contexts.nil?
            return active_term_map.dup
          end

          contexts = [contexts] unless contexts.is_a?(Array)
          allow_protected_override = property_scope
          propagate_default = !type_scope

          active = active_term_map
          contexts.each do |context_identifier|
            entry = state.context_loader.load(context_identifier)
            context = entry[:context]
            propagate = propagate_for(context, propagate_default)

            new_term_map = {}
            entry[:term_map].each do |key, value|
              new_value = value.dup
              new_value["propagate"] = propagate
              new_term_map[key] = new_value
            end

            resolve_curies!(active_term_map: active, context: context,
                            new_term_map: new_term_map)

            active.each do |term, active_def|
              definition = new_term_map[term]
              if definition
                next unless active_def["protected"] == true

                unless allow_protected_override ||
                    definitions_identical?(definition, active_def)
                  raise CborLdTermDefinitionError.new(
                    "unexpected redefinition of protected term #{term.inspect}",
                    code: "ERR_PROTECTED_TERM_REDEFINITION",
                  )
                end
                merged = active_def.dup
                merged["propagate"] = definition["propagate"]
                new_term_map[term] = merged
              elsif !(context.key?(term) && context[term].nil?)
                new_term_map[term] = active_def.dup
              end
            end

            active = new_term_map
          end
          active
        end

        # @api private
        def propagate_for(context, default)
          return default unless context.key?("@propagate")

          value = context["@propagate"]
          unless value.equal?(true) || value.equal?(false)
            raise CborLdInvalidContextError.new(
              "context @propagate must be a boolean",
              code: "ERR_INVALID_CONTEXT",
            )
          end
          value
        end

        # Resolves CURIE-style `@id` and `@type` values in definitions
        # against the loaded context and the active term map.
        #
        # @api private
        def resolve_curies!(active_term_map:, context:, new_term_map:)
          new_term_map.each do |key, definition|
            if definition.key?("@id")
              definition["@id"] =
                resolve_curie(active_term_map, context, definition["@id"], [])
              unless definition["@id"].is_a?(String)
                raise CborLdTermDefinitionError.new(
                  "invalid JSON-LD term definition for #{key.inspect}; the " \
                  "@id value could not be determined",
                  code: "ERR_INVALID_TERM_DEFINITION",
                )
              end
            else
              resolved = resolve_curie(active_term_map, context, key, [])
              if resolved.is_a?(String) && resolved.include?(":")
                definition["@id"] = resolved
              end
            end

            next unless definition.key?("@type")

            definition["@type"] =
              resolve_curie(active_term_map, context, definition["@type"], [])
            unless definition["@type"].is_a?(String)
              raise CborLdTermDefinitionError.new(
                "invalid JSON-LD term definition for #{key.inspect}; the " \
                "@type value could not be determined",
                code: "ERR_INVALID_TERM_DEFINITION",
              )
            end
          end
        end

        # @api private
        def resolve_curie(active_term_map, context, value, seen)
          return value unless value.is_a?(String) && value.include?(":")
          return value if seen.include?(value)

          seen = seen + [value]
          prefix, suffix = value.split(":", 2)
          prefix_def =
            if context.key?(prefix) && !context[prefix].nil?
              context[prefix]
            else
              active_term_map[prefix]
            end
          return value if prefix_def.nil?

          identifier =
            if prefix_def.is_a?(String)
              prefix_def
            elsif prefix_def.is_a?(Hash)
              prefix_def["@id"]
            end
          return value if identifier.nil?

          resolve_curie(active_term_map, context, "#{identifier}#{suffix}", seen)
        end

        # Compares two term definitions ignoring the top-level
        # `protected` and `propagate` flags.
        #
        # @api private
        def definitions_identical?(first, second)
          keys1 = first.keys.reject do |key|
            IGNORED_DEFINITION_KEYS.include?(key)
          end
          keys2 = second.keys.reject do |key|
            IGNORED_DEFINITION_KEYS.include?(key)
          end
          return false unless keys1.sort == keys2.sort

          keys1.all? { |key| deep_equal?(first[key], second[key]) }
        end

        # @api private
        def deep_equal?(first, second)
          if first.is_a?(Hash) && second.is_a?(Hash)
            first.keys.sort == second.keys.sort &&
              first.keys.all? { |key| deep_equal?(first[key], second[key]) }
          elsif first.is_a?(Array) && second.is_a?(Array)
            first.length == second.length &&
              first.each_index.all? { |index| deep_equal?(first[index], second[index]) }
          else
            first == second
          end
        end
      end

      # Initialize Active Context Algorithm.
      #
      # @param term_map [Hash] the active term map
      # @param previous [ActiveContext, nil] the previous active context
      def initialize(term_map:, previous: nil)
        @term_map = term_map
        @previous = previous
        @type_terms = ["@type"]
        term_map.each do |term, definition|
          @type_terms << term if definition.is_a?(Hash) &&
            definition["@id"] == "@type"
        end
      end

      # Apply Embedded Contexts Algorithm.
      #
      # @param state [State]
      # @param input [Hash] an object whose `@context` to apply
      # @return [ActiveContext] the new active context
      def apply_embedded_contexts(state, input)
        term_map = self.class.update_term_map(state, @term_map,
                                              input["@context"])
        ActiveContext.new(term_map: term_map, previous: self)
      end

      # Apply Property Scoped Contexts Algorithm.
      #
      # @param state [State]
      # @param term [String] the property term
      # @return [ActiveContext] the active context for the term's values
      def apply_property_scoped_contexts(state, term)
        reverted = revert_term_map
        definition = @term_map[term] || {}
        contexts = definition["@context"]
        term_map = self.class.update_term_map(state, reverted, contexts,
                                              property_scope: true)
        ActiveContext.new(term_map: term_map, previous: self)
      end

      # Apply Type-Scoped Contexts Algorithm.
      #
      # @param state [State]
      # @param object_types [Array<Object>] the object's type values
      # @return [ActiveContext] the new active context
      def apply_type_scoped_contexts(state, object_types)
        sorted = object_types
          .map { |type| type.is_a?(String) ? type : type.to_s }
          .uniq.sort
        term_map = @term_map
        sorted.each do |type|
          definition = term_map[type] || {}
          contexts = definition["@context"]
          term_map = self.class.update_term_map(state, term_map, contexts,
                                                type_scope: true)
        end
        ActiveContext.new(term_map: term_map, previous: self)
      end

      # Revert Term Map Algorithm: removes non-propagating terms,
      # restoring the nearest propagating definition from the previous
      # active context chain.
      #
      # @return [Hash] the reverted term map
      def revert_term_map
        new_term_map = {}
        non_propagating = []
        @term_map.each do |term, definition|
          if definition["propagate"] == false
            non_propagating << term
          else
            new_term_map[term] = definition
          end
        end

        non_propagating.each do |term|
          context = @previous
          restored = nil
          while context
            definition = context.term_map[term]
            break if definition.nil?

            if definition["propagate"] != false
              restored = definition
              break
            end
            context = context.previous
          end
          new_term_map[term] = restored if restored
        end
        new_term_map
      end

      # @param term [String]
      # @return [Hash] the term definition, or an empty map
      def definition_for(term)
        @term_map[term] || {}
      end

      # @param term [String]
      # @return [Boolean] whether the term is defined
      def defined?(term)
        @term_map.key?(term)
      end
    end
  end
end
