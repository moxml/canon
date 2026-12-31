# frozen_string_literal: true

module Canon
  module Jsonld
    # The JSON-LD 1.1 Expansion Algorithm (Section 5.1) and Value
    # Expansion (Section 5.3). Mirrors `canon_rs::jsonld::expand`.
    module Expander
      # Keys a graph object may carry besides @graph.
      GRAPH_OBJECT_KEYS = ["@graph", "@id", "@index"].freeze

      # Keywords excluded when scanning a set/list object's other entries.
      SET_LIST_INDEX_KEYS = ["@set", "@list", "@index"].freeze

      module_function

      def jsonld_error(message)
        Canon::JsonLdError.new(message)
      end

      # @param value [Object] an expanded JSON-LD value
      # @return [Boolean] true for a value object (`@value` present)
      def value_object?(value)
        value.is_a?(Hash) && value.key?("@value")
      end

      # @param value [Object] an expanded JSON-LD value
      # @return [Boolean] true for a list object (`@list` present)
      def list_object?(value)
        value.is_a?(Hash) && value.key?("@list")
      end

      # @param value [Object] an expanded JSON-LD value
      # @return [Boolean] true for a node object
      def node_object?(value)
        value.is_a?(Hash) &&
          !(value.key?("@value") || value.key?("@list") || value.key?("@set"))
      end

      # @param value [Object] an expanded JSON-LD value
      # @return [Boolean] true for a graph object (`@graph` plus
      #   optional `@id`/`@index` only)
      def graph_object?(value)
        return false unless value.is_a?(Hash) && value.key?("@graph")

        value.each_key.all? { |key| GRAPH_OBJECT_KEYS.include?(key) }
      end

      def entries_of(value)
        value.is_a?(Hash) ? value : {}
      end

      def into_array(value)
        value.is_a?(Array) ? value : [value]
      end

      def add_property_value(result, property, value)
        items = into_array(value)
        if result.key?(property)
          existing = result[property]
          result[property] = into_array(existing) + items
        else
          result[property] = items
        end
      end

      def add_value_to_object(entries, property, item)
        if entries.key?(property)
          existing = entries[property]
          entries[property] = into_array(existing) + [item]
        else
          entries[property] = [item]
        end
      end

      def ensure_reverse_map(result)
        result["@reverse"] = {} unless result.key?("@reverse")
        result["@reverse"]
      end

      # Expands a JSON-LD document to an RDF dataset, applying the hazard
      # limits.
      def expand_document(document, options, loader)
        proc = Processor.new(options, loader)
        base_url = options.document_base
        active = Context::ActiveContext.new(base: base_url,
                                            original_base: base_url)

        if options.expand_context
          value =
            if options.expand_context.is_a?(String)
              Context.parse_json_text(options.expand_context,
                                      "invalid expandContext document")
            else
              options.expand_context
            end
          context_value = Canon::Jsonld.context_document(
            value, "expandContext document"
          )
          active = Context.process(proc, active, context_value, base_url, [],
                                   override_protected: false, propagate: true,
                                   validate_scoped_context: true)
        end

        expanded = expand_element(proc, active, nil, document, base_url, 0,
                                  false)
        if expanded.is_a?(Hash) && expanded.keys == ["@graph"]
          expanded = expanded["@graph"]
        end
        NodeMap.dataset_from_expanded(proc, expanded)
      end

      def depth_check(proc, depth)
        return if depth <= proc.options.max_depth

        raise Canon::SizeLimitExceededError.new(:jsonld_depth, depth,
                                                proc.options.max_depth)
      end

      # The Expansion Algorithm (JSON-LD 1.1 Section 5.1).
      def expand_element(proc, active, active_property, element, base_url,
                         depth, from_map)
        proc.visit_node!
        depth_check(proc, depth)
        return nil if element.nil?

        property_scoped =
          if active_property
            definition = active.term(active_property)
            if definition&.local_context_explicit
              [definition.local_context, definition.base_url]
            end
          end

        case element
        when true, false, Integer, Float, String
          return nil if active_property.nil? || active_property == "@graph"

          active_ref =
            if property_scoped
              scoped, term_base = property_scoped
              Context.process(
                proc, active, scoped, term_base || base_url, [],
                override_protected: true, propagate: true,
                validate_scoped_context: true
              )
            else
              active
            end
          expand_value(active_ref, active_property, element)
        when Array
          container_is_list =
            active_property &&
            active.term(active_property)&.container?("@list")
          result = []
          element.each do |item|
            expanded_item = expand_element(proc, active, active_property, item,
                                           base_url, depth + 1, from_map)
            next if expanded_item.nil?

            if container_is_list && expanded_item.is_a?(Array)
              result << { "@list" => expanded_item }
              next
            end
            if expanded_item.is_a?(Array)
              result.concat(expanded_item)
            else
              result << expanded_item
            end
          end
          result
        when Hash
          expand_object(proc, active, active_property, element,
                        property_scoped, base_url, depth, from_map)
        end
      end

      # The map (object) branch of the Expansion Algorithm.
      def expand_object(proc, active, active_property, element,
                        property_scoped, base_url, depth, from_map)
        active_ctx = active.dup

        if active_ctx.previous_context && !from_map &&
            !has_expanding_key?(active_ctx, element, "@value") &&
            !single_expanded_id?(active_ctx, element)
          active_ctx = active_ctx.previous_context.dup
        end

        if property_scoped
          scoped, term_base = property_scoped
          active_ctx = Context.process(
            proc, active_ctx, scoped, term_base || base_url, [],
            override_protected: true, propagate: true,
            validate_scoped_context: true
          )
        end

        if element.key?("@context")
          active_ctx = Context.process(
            proc, active_ctx, element["@context"], base_url, [],
            override_protected: false, propagate: true,
            validate_scoped_context: true
          )
        end

        type_scoped_context, active_ctx = apply_type_scoped_contexts(
          proc, active_ctx, element, base_url, depth
        )

        input_type = compute_input_type(active_ctx, element)
        result = {}
        process_object_entries(proc, active_ctx, active_property, input_type,
                               type_scoped_context, base_url, depth, element,
                               result)
        finalize_expanded_object(result, active_property)
      end

      def apply_type_scoped_contexts(proc, active_ctx, element, base_url,
                                     _depth)
        type_scoped_context = active_ctx.dup
        type_keys = element.keys.select do |key|
          Context.expand_iri_pure(active_ctx, key, false, true) == "@type"
        end.sort
        type_keys.each do |key|
          type_value = element[key]
          terms =
            case type_value
            when String then [type_value]
            when Array then type_value.grep(String)
            else []
            end
          terms.sort.each do |term|
            definition = type_scoped_context.term(term)
            next unless definition&.local_context

            scoped_base = definition.base_url || base_url
            active_ctx = Context.process(
              proc, active_ctx, definition.local_context, scoped_base, [],
              override_protected: false, propagate: false,
              validate_scoped_context: true
            )
          end
        end
        [type_scoped_context, active_ctx]
      end

      def compute_input_type(active, element)
        matching = element.select do |key, _value|
          Context.expand_iri_pure(active, key, false, true) == "@type"
        end.keys.sort
        return nil if matching.empty?

        value = element[matching.first]
        raw = value.is_a?(Array) ? value.last : value
        return nil unless raw.is_a?(String)

        Context.expand_iri_pure(active, raw, true, true)
      end

      # Processes the entries of one object element (steps 13 and 14),
      # recursing into `@nest` values.
      def process_object_entries(proc, active_ctx, active_property,
                                 input_type, type_scoped_context, base_url,
                                 depth, current, result)
        nest_keys = []
        current.each do |key, value|
          next if key == "@context"

          expanded_property =
            Context.expand_iri_pure(active_ctx, key, false, true)
          next if expanded_property.nil?
          unless Iri.keyword?(expanded_property) || expanded_property.include?(":")
            next
          end

          if Iri.keyword?(expanded_property)
            handle_keyword(proc, active_ctx, active_property, input_type,
                           type_scoped_context, base_url, depth,
                           expanded_property, key, value, result, nest_keys)
            next
          end

          definition = active_ctx.term(key)
          container = definition ? definition.container : []
          type_is_json = definition&.type_mapping == "@json"
          reverse_property = definition&.reverse == true

          expanded_value =
            if type_is_json
              { "@value" => value, "@type" => "@json" }
            elsif container.include?("@language") && value.is_a?(Hash)
              expand_language_map(active_ctx, definition, value)
            elsif (container.include?("@index") || container.include?("@type") ||
                   container.include?("@id")) && value.is_a?(Hash)
              expand_index_map(proc, active_ctx, key, container, definition,
                               value, base_url, depth)
            else
              expand_element(proc, active_ctx, key, value, base_url,
                             depth + 1, false)
            end
          next if expanded_value.nil?

          if container.include?("@list") && !list_object?(expanded_value)
            expanded_value = { "@list" => into_array(expanded_value) }
          end

          if container.include?("@graph") &&
              !container.include?("@id") && !container.include?("@index")
            expanded_value = into_array(expanded_value).map do |item|
              { "@graph" => into_array(item) }
            end
          end

          if reverse_property
            reverse_map = ensure_reverse_map(result)
            into_array(expanded_value).each do |item|
              if value_object?(item) || list_object?(item)
                raise jsonld_error(
                  "invalid reverse property value: reverse properties accept " \
                  "node objects only",
                )
              end
              add_value_to_object(reverse_map, expanded_property, item)
            end
          else
            add_property_value(result, expanded_property, expanded_value)
          end
        end

        nest_keys.each do |nesting_key|
          next unless current.key?(nesting_key)

          definition = active_ctx.term(nesting_key)
          nested_context =
            if definition&.local_context_explicit
              Context.process(
                proc, active_ctx, definition.local_context,
                definition.base_url || base_url, [],
                override_protected: true, propagate: true,
                validate_scoped_context: true
              )
            else
              active_ctx
            end
          into_array(current[nesting_key]).each do |nested|
            unless nested.is_a?(Hash)
              raise jsonld_error(
                "invalid @nest value: nested value must be an object",
              )
            end
            if has_expanding_key?(nested_context, nested, "@value")
              raise jsonld_error(
                "invalid @nest value: nested value may not contain @value",
              )
            end
            depth_check(proc, depth + 1)
            process_object_entries(proc, nested_context, active_property,
                                   input_type, type_scoped_context, base_url,
                                   depth + 1, nested, result)
          end
        end
      end

      # rubocop:disable Metrics/ParameterLists
      def handle_keyword(proc, active_ctx, active_property, input_type,
                         type_scoped_context, base_url, depth,
                         expanded_property, key, value, result, nest_keys)
        if active_property == "@reverse"
          raise jsonld_error(
            "invalid reverse property map: keywords may not appear inside " \
            "@reverse",
          )
        end
        if !["@included", "@type"].include?(expanded_property) && result.key?(expanded_property)
          raise jsonld_error("colliding keywords: #{expanded_property}")
        end

        case expanded_property
        when "@id" then handle_id_keyword(active_ctx, value, result)
        when "@type"
          expand_type_keyword(type_scoped_context, value, result)
        when "@graph" then handle_graph_keyword(proc, active_ctx, value,
                                                base_url, depth, result)
        when "@included"
          handle_included_keyword(proc, active_ctx, value, base_url, depth,
                                  result)
        when "@value"
          handle_value_keyword(input_type, value, result)
        when "@language"
          handle_language_keyword(value, result)
        when "@direction"
          handle_direction_keyword(value, result)
        when "@index"
          handle_index_keyword(value, result)
        when "@list"
          handle_list_keyword(proc, active_ctx, active_property, value,
                              base_url, depth, result)
        when "@set"
          expanded = expand_element(proc, active_ctx, active_property, value,
                                    base_url, depth + 1, false)
          result["@set"] = expanded unless expanded.nil?
        when "@reverse"
          handle_reverse_keyword(proc, active_ctx, value, base_url, depth,
                                 result)
        when "@nest"
          nest_keys << key
        end
      end

      # rubocop:enable Metrics/ParameterLists
      def handle_id_keyword(active, value, result)
        unless value.is_a?(String)
          raise jsonld_error("invalid @id value: must be a string")
        end

        result["@id"] = Context.expand_iri_pure(active, value, true, false)
      end

      def handle_graph_keyword(proc, active, value, base_url, depth, result)
        expanded = expand_element(proc, active, "@graph", value, base_url,
                                  depth + 1, false)
        expanded =
          case expanded
          when nil then []
          when Array then expanded
          else [expanded]
          end
        result["@graph"] = expanded
      end

      def handle_included_keyword(proc, active, value, base_url, depth, result)
        expanded = expand_element(proc, active, nil, value, base_url,
                                  depth + 1, false)
        items =
          case expanded
          when nil then [nil]
          when Array then expanded
          else [expanded]
          end
        items.each do |item|
          unless node_object?(item)
            raise jsonld_error(
              "invalid @included value: must expand to node objects",
            )
          end
        end
        existing = result.key?("@included") ? result["@included"] : nil
        result["@included"] = into_array(existing) + items
      end

      def handle_value_keyword(input_type, value, result)
        expanded =
          if input_type == "@json"
            value
          elsif value.nil? || value == true || value == false ||
              value.is_a?(String) || value.is_a?(Integer) ||
              value.is_a?(Float)
            value
          else
            raise jsonld_error(
              "invalid value object value: @value must be a scalar or null",
            )
          end
        result["@value"] = expanded
      end

      def handle_language_keyword(value, result)
        unless value.is_a?(String)
          raise jsonld_error(
            "invalid language-tagged string: @language must be a string",
          )
        end

        result["@language"] = value
      end

      def handle_direction_keyword(value, result)
        unless ["ltr", "rtl"].include?(value)
          raise jsonld_error(
            "invalid base direction: @direction must be \"ltr\" or \"rtl\"",
          )
        end

        result["@direction"] = value
      end

      def handle_index_keyword(value, result)
        unless value.is_a?(String)
          raise jsonld_error("invalid @index value: must be a string")
        end

        result["@index"] = value
      end

      def handle_list_keyword(proc, active, active_property, value, base_url,
                              depth, result)
        return if active_property.nil? || active_property == "@graph"

        expanded = expand_element(proc, active, active_property, value,
                                  base_url, depth + 1, false)
        result["@list"] =
          case expanded
          when nil then []
          when Array then expanded
          else [expanded]
          end
      end

      def handle_reverse_keyword(proc, active, value, base_url, depth, result)
        unless value.is_a?(Hash)
          raise jsonld_error("invalid @reverse value: must be an object")
        end

        expanded = expand_element(proc, active, "@reverse", value, base_url,
                                  depth + 1, false)
        return unless expanded.is_a?(Hash)

        if expanded.key?("@reverse")
          expanded["@reverse"].each do |property, items|
            into_array(items).each do |item|
              add_property_value(result, property, item)
            end
          end
        end
        other_entries = expanded.except("@reverse")
        return if other_entries.empty?

        reverse_map = ensure_reverse_map(result)
        other_entries.each do |property, items|
          into_array(items).each do |item|
            if value_object?(item) || list_object?(item)
              raise jsonld_error(
                "invalid reverse property value: @reverse values must be " \
                "node objects",
              )
            end
            add_value_to_object(reverse_map, property, item)
          end
        end
      end

      def expand_type_keyword(active, value, result)
        case value
        when String
          expanded = Context.expand_iri_pure(active, value, true, true)
          return unless expanded

          result["@type"] = if result.key?("@type")
                              into_array(result["@type"]) + [expanded]
                            else
                              expanded
                            end
        when Array
          expanded_items = value.filter_map do |item|
            unless item.is_a?(String)
              raise jsonld_error(
                "invalid type value: @type must be a string or an array of " \
                "strings",
              )
            end
            Context.expand_iri_pure(active, item, true, true)
          end
          result["@type"] = if result.key?("@type")
                              into_array(result["@type"]) + expanded_items
                            else
                              expanded_items
                            end
        else
          raise jsonld_error(
            "invalid type value: @type must be a string or an array of strings",
          )
        end
      end

      def has_expanding_key?(active, element, keyword)
        element.keys.any? do |key|
          Context.expand_iri_pure(active, key, false, true) == keyword
        end
      end

      def single_expanded_id?(active, element)
        element.length == 1 &&
          Context.expand_iri_pure(active, element.keys.first, false, true) == "@id"
      end

      # Value Expansion (JSON-LD 1.1 Section 5.3).
      def expand_value(active, active_property, value)
        definition = active_property ? active.term(active_property) : nil
        type_mapping = definition&.type_mapping

        if type_mapping && ["@id", "@vocab"].include?(type_mapping) &&
            value.is_a?(String)
          expanded = Context.expand_iri_pure(active, value, true,
                                             type_mapping == "@vocab")
          return nil unless expanded

          return { "@id" => expanded }
        end

        result = { "@value" => value }
        if type_mapping &&
            !["@id", "@vocab", "@none"].include?(type_mapping)
          result["@type"] = type_mapping
        elsif value.is_a?(String)
          language =
            if definition&.language_explicit
              definition.language
            else
              active.language
            end
          direction =
            if definition&.direction_explicit
              definition.direction
            else
              active.direction
            end
          result["@language"] = language if language
          result["@direction"] = direction if direction
        end
        result
      end

      # Language map expansion (`@container: @language`).
      def expand_language_map(active, definition, value)
        direction = active.direction
        if definition&.direction_explicit
          direction = definition.direction
        end
        expanded = []
        value.each do |language, language_value|
          into_array(language_value).each do |item|
            next if item.nil?

            unless item.is_a?(String)
              raise jsonld_error(
                "invalid language map value: values must be strings or null",
              )
            end
            entry = { "@value" => item }
            is_none = language == "@none" ||
              Context.expand_iri_pure(active, language, false, true) ==
                "@none"
            entry["@language"] = language unless is_none
            entry["@direction"] = direction if direction
            expanded << entry
          end
        end
        expanded
      end

      # Index, id, and type map expansion (`@container` including
      # `@index`, `@type` or `@id`).
      def expand_index_map(proc, active, key, container, definition, value,
                           base_url, depth)
        index_key = definition&.index_mapping || "@index"
        expanded = []
        value.each do |index, index_value|
          base_for_scoped =
            if container.include?("@id") || container.include?("@type")
              active.previous_context&.dup || active.dup
            else
              active.dup
            end
          map_context = active.dup
          if container.include?("@type")
            index_definition = base_for_scoped.term(index)
            if index_definition&.local_context
              scoped_base = index_definition.base_url || base_url
              map_context = Context.process(
                proc, base_for_scoped, index_definition.local_context,
                scoped_base, [], override_protected: false, propagate: true,
                                 validate_scoped_context: true
              )
            end
          end

          expanded_index =
            Context.expand_iri_pure(map_context, index, false, true)
          expanded_items = expand_element(proc, map_context, key,
                                          into_array(index_value), base_url,
                                          depth + 1, true)
          next if expanded_items.nil?

          into_array(expanded_items).each do |item|
            if container.include?("@graph") && !graph_object?(item)
              item = { "@graph" => into_array(item) }
            end
            index_is_none = expanded_index == "@none"
            if container.include?("@index") && index_key != "@index" &&
                !index_is_none
              item = add_property_valued_index(active, item, index_key, index)
            elsif container.include?("@index") && !index_is_none &&
                !(item.is_a?(Hash) && item.key?("@index"))
              item["@index"] = index if item.is_a?(Hash)
            elsif container.include?("@id") && !index_is_none &&
                !(item.is_a?(Hash) && item.key?("@id"))
              if item.is_a?(Hash)
                expanded_id =
                  Context.expand_iri_pure(active, index, true, false)
                item["@id"] = expanded_id if expanded_id
              end
            elsif container.include?("@type") && !index_is_none &&
                expanded_index && item.is_a?(Hash)
              types = [expanded_index] +
                (item.key?("@type") ? into_array(item["@type"]) : [])
              item["@type"] = types
            end
            expanded << item
          end
        end
        expanded
      end

      def add_property_valued_index(active, item, index_key, index)
        re_expanded = expand_value(active, index_key, index)
        unless re_expanded
          raise jsonld_error(
            "invalid term definition: @index #{index_key.inspect} expands " \
            "to nothing",
          )
        end
        expanded_index_key =
          Context.expand_iri_pure(active, index_key, false, true)
        unless expanded_index_key
          raise jsonld_error(
            "invalid term definition: @index #{index_key.inspect} does not " \
            "expand to an IRI",
          )
        end
        unless item.is_a?(Hash)
          raise jsonld_error(
            "invalid value object: property-valued index requires a node " \
            "object",
          )
        end
        if item.key?("@value")
          raise jsonld_error(
            "invalid value object: property-valued index cannot add " \
            "properties to a value object",
          )
        end

        values = [re_expanded]
        if item.key?(expanded_index_key)
          values.concat(into_array(item[expanded_index_key]))
        end
        item[expanded_index_key] = values
        item
      end

      # The final expansion result checks for value, set, list and
      # free-floating objects.
      def finalize_expanded_object(result, active_property)
        if result.key?("@value")
          result.each_key do |key|
            unless ["@direction", "@index", "@language", "@type",
                    "@value"].include?(key)
              raise jsonld_error(
                "invalid value object: unexpected entry #{key.inspect}",
              )
            end
          end
          if result.key?("@type") &&
              (result.key?("@language") || result.key?("@direction"))
            raise jsonld_error(
              "invalid value object: @type may not combine with @language or " \
              "@direction",
            )
          end
          unless json_type_entry?(result)
            value = result["@value"]
            return nil if value.nil? || (value.is_a?(Array) && value.empty?)

            if result.key?("@language") && !value.is_a?(String)
              raise jsonld_error(
                "invalid language-tagged value: only strings may carry " \
                "@language",
              )
            end
            if result.key?("@type")
              type_value = result["@type"]
              valid = type_value.is_a?(String) &&
                (type_value == "@json" ||
                 Iri.well_formed_iri?(type_value))
              unless valid
                raise jsonld_error(
                  "invalid typed value: @type must expand to an IRI, got " \
                  "#{type_value.inspect}",
                )
              end
            end
          end
        elsif result.key?("@set") || result.key?("@list")
          other_keys = result.keys.reject do |key|
            SET_LIST_INDEX_KEYS.include?(key)
          end
          if !other_keys.empty? ||
              (result.key?("@set") && result.key?("@list"))
            raise jsonld_error(
              "invalid set or list object: only @index may accompany @set " \
              "or @list",
            )
          end
          if result.key?("@set")
            set_value = result.delete("@set")
            return set_value unless set_value.is_a?(Hash)

            result = set_value
          end
        end

        if result.key?("@language") && result.length == 1
          return nil
        end

        if active_property.nil? || active_property == "@graph"
          if result.empty? ||
              (result.length == 1 &&
               ["@value", "@list"].include?(result.keys.first))
            return nil
          end
          return nil if result.length == 1 && result.key?("@id")
        end

        result
      end

      def json_type_entry?(result)
        type_value = result["@type"]
        type_value == "@json" ||
          (type_value.is_a?(Array) && type_value == ["@json"])
      end
    end
  end
end
