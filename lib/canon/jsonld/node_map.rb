# frozen_string_literal: true

module Canon
  module Jsonld
    # Node Map Generation (JSON-LD 1.1 Section 7.2), Generate Blank Node
    # Identifier (Section 7.4) and the Deserialize JSON-LD to RDF
    # algorithm (Section 8). Mirrors `canon_rs::jsonld::node_map`.
    module NodeMap
      RDF_TYPE = "http://www.w3.org/1999/02/22-rdf-syntax-ns#type"
      RDF_FIRST = "http://www.w3.org/1999/02/22-rdf-syntax-ns#first"
      RDF_REST = "http://www.w3.org/1999/02/22-rdf-syntax-ns#rest"
      RDF_NIL = "http://www.w3.org/1999/02/22-rdf-syntax-ns#nil"
      RDF_JSON = "http://www.w3.org/1999/02/22-rdf-syntax-ns#JSON"
      RDF_VALUE = "http://www.w3.org/1999/02/22-rdf-syntax-ns#value"
      RDF_LANGUAGE = "http://www.w3.org/1999/02/22-rdf-syntax-ns#language"
      RDF_DIRECTION = "http://www.w3.org/1999/02/22-rdf-syntax-ns#direction"
      XSD_BOOLEAN = "http://www.w3.org/2001/XMLSchema#boolean"
      XSD_INTEGER = "http://www.w3.org/2001/XMLSchema#integer"
      XSD_DOUBLE = "http://www.w3.org/2001/XMLSchema#double"
      I18N_NAMESPACE = "https://www.w3.org/ns/i18n#"

      # 10^21: JSON numbers with an absolute value at or above this are
      # serialized as doubles (JSON-LD 1.1 Section 8.2).
      DOUBLE_THRESHOLD = 1_000_000_000_000_000_000_000

      NodeRef = Struct.new(:id)
      ValueItem = Struct.new(:value, :datatype, :language, :direction, :index)
      ListItem = Struct.new(:items, :index)
      NodeRecord = Struct.new(:types, :properties, :index) do
        def initialize
          super([], {}, nil)
        end
      end

      # The Generate Blank Node Identifier issuer (Section 7.4).
      class BlankNodeIssuer
        def initialize
          @issued = {}
          @counter = 0
        end

        def issue(identifier = nil)
          if identifier && @issued.key?(identifier)
            return @issued[identifier]
          end

          new_identifier = "_:b#{@counter}"
          @counter += 1
          @issued[identifier] = new_identifier if identifier
          new_identifier
        end
      end

      module_function

      def jsonld_error(message)
        Canon::JsonLdError.new(message)
      end

      def blank_label(id)
        id.delete_prefix("_:")
      end

      def into_array(value)
        value.is_a?(Array) ? value : [value]
      end

      def string_entry(entries, key)
        value = entries[key]
        value.is_a?(String) ? value : nil
      end

      def type_string_from_entry(entries)
        value = entries["@type"]
        case value
        when String then value
        when Array then value.length == 1 && value[0].is_a?(String) ? value[0] : nil
        end
      end

      def push_unique_property(node_map, graph, subject, property, value)
        record = (node_map[graph] ||= {})[subject] ||= NodeRecord.new
        values = (record.properties[property] ||= [])
        values << value unless values.include?(value)
      end

      def append_node_value(node_map, active_graph, active_subject,
                            active_property, list, value)
        if list
          list << value
          return
        end
        if active_subject.is_a?(Array) && active_subject[0] == :node &&
            active_property
          push_unique_property(node_map, active_graph, active_subject[1],
                               active_property, value)
        end
      end

      # Node Map Generation (JSON-LD 1.1 Section 7.2).
      def generate_node_map(proc, element, node_map, active_graph,
                            active_subject, active_property, list, issuer,
                            depth)
        if depth > proc.options.max_depth
          raise Canon::SizeLimitExceededError.new(:jsonld_depth, depth,
                                                  proc.options.max_depth)
        end

        case element
        when Array
          element.each do |item|
            generate_node_map(proc, item, node_map, active_graph,
                              active_subject, active_property, list, issuer,
                              depth + 1)
          end
        when Hash
          generate_node_object(proc, element, node_map, active_graph,
                               active_subject, active_property, list, issuer,
                               depth)
        end
      end

      def generate_node_object(proc, entries, node_map, active_graph,
                               active_subject, active_property, list, issuer,
                               depth)
        if entries.key?("@value")
          value_object = ValueItem.new(
            entries["@value"], type_string_from_entry(entries),
            string_entry(entries, "@language"),
            string_entry(entries, "@direction"),
            string_entry(entries, "@index")
          )
          append_node_value(node_map, active_graph, active_subject,
                            active_property, list, value_object)
          return
        end

        if entries.key?("@list")
          list_items = []
          generate_node_map(proc, entries["@list"], node_map, active_graph,
                            active_subject, active_property, list_items,
                            issuer, depth + 1)
          node_value = ListItem.new(list_items,
                                    string_entry(entries, "@index"))
          append_node_value(node_map, active_graph, active_subject,
                            active_property, list, node_value)
          return
        end

        types =
          case entries["@type"]
          when String then [entries["@type"]]
          when Array then entries["@type"].grep(String)
          else []
          end
        mapped_types = []
        types.each do |raw_type|
          mapped = Iri.blank_node_id?(raw_type) ? issuer.issue(raw_type) : raw_type
          mapped_types << mapped unless mapped_types.include?(mapped)
        end

        raw_id = entries["@id"]
        id =
          if raw_id.is_a?(String)
            Iri.blank_node_id?(raw_id) ? issuer.issue(raw_id) : raw_id
          elsif entries.key?("@id")
            "@null"
          else
            issuer.issue
          end

        (node_map[active_graph] ||= {})[id] ||= NodeRecord.new

        if active_subject.is_a?(Array) && active_subject[0] == :reverse
          if active_property
            push_unique_property(node_map, active_graph, id, active_property,
                                 NodeRef.new(active_subject[1]))
          end
        elsif active_property
          reference = NodeRef.new(id)
          if list
            list << reference
          elsif active_subject.is_a?(Array) && active_subject[0] == :node
            push_unique_property(node_map, active_graph, active_subject[1],
                                 active_property, reference)
          end
        end

        record = node_map[active_graph][id]
        mapped_types.each do |mapped|
          record.types << mapped unless record.types.include?(mapped)
        end

        if entries.key?("@index")
          index = string_entry(entries, "@index")
          if index
            if record.index && record.index != index
              raise jsonld_error(
                "conflicting indexes: node #{id} has both " \
                "#{record.index.inspect} and #{index.inspect}",
              )
            end
            record.index = index
          end
        end

        if entries["@reverse"].is_a?(Hash)
          entries["@reverse"].each do |property, values|
            into_array(values).each do |value|
              generate_node_map(proc, value, node_map, active_graph,
                                [:reverse, id], property, nil, issuer,
                                depth + 1)
            end
          end
        end

        if entries.key?("@graph")
          generate_node_map(proc, entries["@graph"], node_map, id, nil, nil,
                            nil, issuer, depth + 1)
        end

        if entries.key?("@included")
          generate_node_map(proc, entries["@included"], node_map, active_graph,
                            nil, nil, nil, issuer, depth + 1)
        end

        keywords = ["@id", "@type", "@value", "@language", "@direction",
                    "@index", "@list", "@set", "@reverse", "@graph",
                    "@included"]
        entries.keys.reject { |key| keywords.include?(key) }.sort.each do |key|
          property_name =
            Iri.blank_node_id?(key) ? issuer.issue(key) : key
          generate_node_map(proc, entries[key], node_map, active_graph,
                            [:node, id], property_name, nil, issuer,
                            depth + 1)
        end
      end

      # Converts an expanded JSON-LD document to an RDF dataset.
      def dataset_from_expanded(proc, expanded)
        node_map = { "@default" => {} }
        issuer = BlankNodeIssuer.new
        if expanded.is_a?(Array) || expanded.is_a?(Hash)
          generate_node_map(proc, expanded, node_map, "@default", nil, nil,
                            nil, issuer, 0)
        end
        builder = ToRdf.new(proc, issuer)
        builder.convert(node_map)
        Canon::Rdfc::Dataset.new(builder.quads)
      end

      # Canonical `xsd:double` lexical form (JSON-LD 1.1 Section 8.6):
      # `(value).toExponential(15).replace(/(\d)0*e\+?/, '$1E')`, with
      # zero serialized as `0.0E0`.
      def canonical_double(value)
        return "0.0E0" if value == 0.0

        unless value.finite?
          return "NaN" if value.nan?

          return value.positive? ? "INF" : "-INF"
        end

        formatted = format("%.15e", value)
        match = formatted.match(/\A(-?)(\d)\.(\d+)e([+-]\d+)\z/)
        sign, integer_digit, fraction, exponent = match.captures
        trimmed = fraction.sub(/0+\z/, "")
        trimmed = "0" if trimmed.empty?
        "#{sign}#{integer_digit}.#{trimmed}E#{exponent.to_i}"
      end

      # Object to RDF and List to RDF conversion (Sections 8.2 and 8.3).
      class ToRdf
        def initialize(proc, issuer)
          @proc = proc
          @issuer = issuer
          @quads = []
          @seen = {}
        end

        attr_reader :quads

        def add_quad(subject, predicate, object, graph)
          quad = Canon::Rdfc::Quad.new(subject, predicate, object, graph)
          return if @seen.key?(quad)

          if @quads.length >= @proc.options.max_quads
            raise Canon::SizeLimitExceededError.new(
              :jsonld_quads, @quads.length + 1, @proc.options.max_quads
            )
          end
          @seen[quad] = true
          @quads << quad
        end

        def term_for_id(id)
          if id.start_with?("_:")
            return nil unless Iri.well_formed_blank_node?(id)

            Canon::Rdfc::BlankNode.new(NodeMap.blank_label(id))
          elsif Iri.well_formed_iri?(id)
            Canon::Rdfc::Iri.new(id)
          end
        end

        def convert(node_map)
          node_map.keys.sort.each do |graph_name|
            graph_term =
              if graph_name == "@default"
                nil
              else
                term_for_id(graph_name)
              end
            next if graph_name != "@default" && graph_term.nil?

            node_map[graph_name].keys.sort.each do |subject_id|
              subject = term_for_id(subject_id)
              next unless subject

              node = node_map[graph_name][subject_id]
              node.types.each do |type_id|
                object = term_for_id(type_id)
                next unless object

                add_quad(subject, RDF_TYPE, object, graph_term)
              end
              node.properties.keys.sort.each do |property|
                next if property.start_with?("@")
                next if Iri.blank_node_id?(property)
                next unless Iri.well_formed_iri?(property)

                node.properties[property].each do |item|
                  list_triples = []
                  object = object_to_rdf(item, list_triples)
                  add_quad(subject, property, object, graph_term) if object
                  list_triples.each do |triple|
                    add_quad(triple[0], triple[1], triple[2], graph_term)
                  end
                end
              end
            end
          end
        end

        def object_to_rdf(item, list_triples)
          case item
          when NodeRef
            term_for_id(item.id)
          when ListItem
            list_to_rdf(item.items, list_triples)
          when ValueItem
            value_object_to_rdf(item, list_triples)
          end
        end

        def value_object_to_rdf(value_object, list_triples)
          datatype = value_object.datatype
          if datatype && datatype != "@json" &&
              !Iri.well_formed_iri?(datatype)
            return nil
          end
          if value_object.language &&
              !Iri.well_formed_language?(value_object.language)
            return nil
          end

          if datatype == "@json"
            datatype = RDF_JSON
            lexical =
              begin
                Canon::Json::JCS.serialize(value_object.value)
              rescue Canon::Error => e
                raise jsonld_error("invalid @json literal: #{e.message}")
              end
          else
            lexical, datatype = literal_for_value(value_object, datatype)
          end

          if value_object.direction
            case @proc.options.rdf_direction
            when :i18n_datatype
              language = (value_object.language || "").downcase
              return Canon::Rdfc::Literal.new(
                lexical, "#{I18N_NAMESPACE}#{language}_#{value_object.direction}"
              )
            when :compound_literal
              return compound_literal(lexical, value_object, list_triples)
            end
          end

          language = datatype == Canon::Rdfc::RDF_LANGSTRING ? value_object.language : nil
          Canon::Rdfc::Literal.new(lexical, datatype || Canon::Rdfc::XSD_STRING,
                                   language)
        end

        def literal_for_value(value_object, datatype)
          value = value_object.value
          case value
          when true, false
            datatype ||= XSD_BOOLEAN
            [value ? "true" : "false", datatype]
          when Integer, Float
            use_double = number_use_double?(value, datatype)
            if use_double
              float = value.is_a?(Integer) ? value.to_f : value
              datatype ||= XSD_DOUBLE
              [NodeMap.canonical_double(float), datatype]
            else
              lexical = value.is_a?(Integer) ? value.to_s : value.to_i.to_s
              datatype ||= XSD_INTEGER
              [lexical, datatype]
            end
          when String
            datatype ||=
              if value_object.language
                Canon::Rdfc::RDF_LANGSTRING
              else
                Canon::Rdfc::XSD_STRING
              end
            [value, datatype]
          else
            raise jsonld_error(
              "invalid value object: @value #{value.inspect} cannot become " \
              "an RDF literal",
            )
          end
        end

        def number_use_double?(value, datatype)
          return true if datatype == XSD_DOUBLE

          if value.is_a?(Integer)
            value.abs >= DOUBLE_THRESHOLD
          else
            unless value.finite?
              raise jsonld_error(
                "invalid number: non-finite JSON numbers cannot be " \
                "canonicalized",
              )
            end
            (value % 1) != 0 || value.abs >= 1e21
          end
        end

        def compound_literal(lexical, value_object, list_triples)
          label = NodeMap.blank_label(@issuer.issue)
          subject = Canon::Rdfc::BlankNode.new(label)
          list_triples << [subject, RDF_VALUE,
                           Canon::Rdfc::Literal.new(lexical, Canon::Rdfc::XSD_STRING)]
          if value_object.language
            list_triples << [
              subject, RDF_LANGUAGE,
              Canon::Rdfc::Literal.new(value_object.language.downcase,
                                       Canon::Rdfc::XSD_STRING)
            ]
          end
          list_triples << [
            subject, RDF_DIRECTION,
            Canon::Rdfc::Literal.new(value_object.direction,
                                     Canon::Rdfc::XSD_STRING)
          ]
          subject
        end

        def list_to_rdf(items, list_triples)
          return Canon::Rdfc::Iri.new(RDF_NIL) if items.empty?

          bnodes = items.map { NodeMap.blank_label(@issuer.issue) }
          items.each_with_index do |item, index|
            embedded = []
            object = object_to_rdf(item, embedded)
            if object
              list_triples << [Canon::Rdfc::BlankNode.new(bnodes[index]),
                               RDF_FIRST, object]
            end
            rest =
              if index + 1 < bnodes.length
                Canon::Rdfc::BlankNode.new(bnodes[index + 1])
              else
                Canon::Rdfc::Iri.new(RDF_NIL)
              end
            list_triples << [Canon::Rdfc::BlankNode.new(bnodes[index]),
                             RDF_REST, rest]
            list_triples.concat(embedded)
          end
          Canon::Rdfc::BlankNode.new(bnodes.first)
        end
      end
    end
  end
end
