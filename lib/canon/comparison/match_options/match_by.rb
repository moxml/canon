# frozen_string_literal: true

module Canon
  module Comparison
    module MatchOptions
      # Identity-keyed matching specification (`match_by`).
      #
      # A keyed collection is aligned by a stable identity instead of by
      # position:
      #
      # * XML/HTML — an element attribute name (`@id`, `id`, `xml:id`,
      #   `@name`, `@key`).
      # * JSON/YAML — a field path inside array object items (`id`, `name`,
      #   `metadata.name`).
      #
      # Accepted option forms:
      #
      #   match_by: "@id"                       # XML/HTML attribute
      #   match_by: "metadata.name"             # JSON/YAML field path
      #   match_by: { attribute: "@id" }        # XML/HTML explicit form
      #   match_by: { key: "metadata.name" }    # JSON/YAML explicit form
      #   match_by: { attribute: "@id", unordered: true }
      #
      # The `unordered` flag makes the keyed collection a set: reordering
      # keyed items is not a difference. XML/HTML ordered behavior also
      # honors the existing `element_position` dimension (`:ignore` turns
      # reordering into an informative/absent difference).
      module MatchBy
        # Format families.
        XML_HTML_FORMATS = %i[xml html html4 html5].freeze
        TYPED_FORMATS = %i[json yaml toml].freeze

        XML_NAMESPACE_URI = "http://www.w3.org/XML/1998/namespace"

        # XML/HTML attribute QName (optional prefix).
        ATTRIBUTE_NAME = /\A(?:[A-Za-z_][A-Za-z0-9_.-]*:)?[A-Za-z_][A-Za-z0-9_.-]*\z/

        # Allowed keys in the hash option form.
        ATTRIBUTE_HASH_KEYS = %i[attribute unordered].freeze
        KEY_HASH_KEYS = %i[key unordered].freeze

        # Normalized, validated match_by specification.
        #
        # kind        :attribute or :key
        # name        attribute local name (attribute kind)
        # prefix      attribute namespace prefix (attribute kind, or nil)
        # display     spelling used in DiffNode paths and native options
        # path        dotted field path (key kind)
        # segments    path split into field names (key kind)
        # unordered   true when keyed reordering is not a difference
        class Spec
          attr_reader :kind, :name, :prefix, :display, :path, :segments
          attr_accessor :unordered

          def initialize(kind:, display:, name: nil, prefix: nil, path: nil,
                         segments: nil, unordered: false)
            @kind = kind
            @name = name
            @prefix = prefix
            @display = display
            @path = path
            @segments = segments
            @unordered = unordered
          end

          def attribute?
            kind == :attribute
          end

          def key?
            kind == :key
          end
        end

        class << self
          # Build the normalized spec from resolved match options, or nil
          # when `match_by` is unset.
          #
          # @param options [Hash, nil] resolved match options
          # @return [Spec, nil]
          def spec(options)
            return nil unless options.is_a?(Hash) && options.key?(:match_by)

            value = options[:match_by]
            return nil if value.nil?

            format = options[:format] || :xml
            parse(format, value)
          end

          # Parse and validate a `match_by` value for a format.
          #
          # @param format [Symbol] comparison format
          # @param value [String, Hash, nil] raw option value
          # @return [Spec, nil]
          # @raise [Canon::Error] when the value is invalid for the format
          def parse(format, value)
            return nil if value.nil?

            format = format.to_sym if format.is_a?(String)
            case value
            when String
              parse_string(format, value)
            when Hash
              parse_hash(format, value)
            else
              raise Canon::Error,
                    "Invalid match_by: #{value.inspect}. " \
                    "Expected a String or a Hash"
            end
          end

          # Validate a `match_by` value for a format.
          #
          # @param format [Symbol] comparison format
          # @param value [String, Hash, nil] raw option value
          # @raise [Canon::Error] when the value is invalid for the format
          def validate!(format, value)
            parse(format, value)
            nil
          end

          # The spelling passed to canon-rs's semantic options (`match_by`).
          # canon-rs parses the string per format: an attribute name for
          # XML/HTML, a field path for JSON/YAML.
          #
          # @param spec [Spec, nil] normalized spec
          # @return [String, nil]
          def native_value(spec)
            spec&.display
          end

          # Identity attribute value of an XML/HTML node under the spec.
          #
          # @param node [Object, nil] Canon, Nokogiri, Moxml or TreeNode node
          # @param spec [Spec, nil] match_by spec
          # @return [String, nil]
          def attribute_value(node, spec)
            return nil unless spec&.attribute? && node

            if node.is_a?(Canon::Xml::Nodes::ElementNode)
              canonical_attribute_value(node, spec)
            elsif defined?(Canon::TreeDiff::Core::TreeNode) &&
                node.is_a?(Canon::TreeDiff::Core::TreeNode)
              tree_attribute_value(node, spec)
            elsif Canon::XmlParsing.element?(node)
              Canon::XmlParsing.attribute_value(node, spec.display)
            end
          end

          # Identity key of a JSON/YAML array object item.
          #
          # @param item [Object] array item
          # @param spec [Spec, nil] match_by spec
          # @return [Array(String, String), nil] [typed key, display value]
          def object_identity(item, spec)
            return nil unless spec&.key? && item.is_a?(Hash)

            current = item
            last_index = spec.segments.length - 1
            spec.segments.each_with_index do |segment, index|
              return nil unless current.is_a?(Hash) && current.key?(segment)

              current = current[segment]
              return nil if index < last_index && !current.is_a?(Hash)
            end

            typed = scalar_identity(current)
            return nil unless typed

            [typed, display_scalar(current)]
          end

          # Identity key of a semantic TreeNode under the spec (used by the
          # semantic lane's keyed move detection).
          #
          # @param node [Object] TreeNode
          # @param spec [Spec, nil] match_by spec
          # @return [String, nil]
          def tree_node_key(node, spec)
            return nil unless node && spec

            if spec.attribute?
              value = node.attributes[spec.display]
              value.nil? || value.empty? ? nil : value
            elsif node.label == "object"
              tree_object_identity(node, spec)
            end
          end

          # Path segment identifying an XML/HTML element by its key when
          # present, nil when the element is unkeyed.
          #
          # @param node [Object] element node
          # @param spec [Spec, nil] match_by spec
          # @return [String, nil]
          def element_suffix(node, spec)
            value = attribute_value(node, spec)
            return nil if value.nil? || value.empty?

            "[#{spec.display}=#{value}]"
          end

          # Human-readable keyed element label (`item[id=a]`).
          #
          # @param node [Object] element node
          # @param spec [Spec] match_by spec
          # @return [String]
          def element_label(node, spec)
            name = Canon::Comparison::NodeInspector.name(node).to_s
            "#{name}#{element_suffix(node, spec)}"
          end

          # Diff path for a JSON/YAML array item: keyed items identify by
          # key (`items[id=a]`), unkeyed items by index (`items[0]`).
          #
          # @param base_path [String] enclosing object path
          # @param item [Object] array item
          # @param fallback_index [Integer] index used when unkeyed
          # @param spec [Spec] match_by spec
          # @return [String]
          def array_item_path(base_path, item, fallback_index, spec)
            identity = object_identity(item, spec)
            segment = identity ? "#{spec.display}=#{identity[1]}" : fallback_index.to_s
            base_path.empty? ? "[#{segment}]" : "#{base_path}[#{segment}]"
          end

          private

          def attribute_format?(format)
            XML_HTML_FORMATS.include?(format)
          end

          def key_format?(format)
            TYPED_FORMATS.include?(format)
          end

          def parse_string(format, raw)
            if attribute_format?(format)
              parse_attribute_string(format, raw)
            elsif key_format?(format)
              parse_key_string(format, raw)
            else
              raise Canon::Error,
                    "match_by is not supported for format #{format.inspect}"
            end
          end

          def parse_attribute_string(format, raw)
            name = raw.strip
            name = name[1..] if name.start_with?("@")
            if name.nil? || name.empty?
              raise invalid_match_by(format, raw,
                                     "expected an XML/HTML attribute name")
            end
            unless ATTRIBUTE_NAME.match?(name)
              raise invalid_match_by(format, raw,
                                     "expected an XML/HTML attribute name " \
                                     "such as @id or xml:id")
            end

            prefix, local = split_qname(name)
            Spec.new(kind: :attribute, name: local, prefix: prefix,
                     display: name, unordered: false)
          end

          def parse_key_string(format, raw)
            path = raw.strip
            path = path[1..] if path.start_with?("@")
            if path.nil? || path.empty?
              raise invalid_match_by(format, raw,
                                     "expected a JSON/YAML field path")
            end

            segments = path.split(".", -1)
            invalid_segment = segments.any? do |segment|
              segment.empty? || segment.match?(/\s/) ||
                segment.include?("[") || segment.include?("]")
            end
            if invalid_segment
              raise invalid_match_by(format, raw,
                                     "expected a JSON/YAML field path such " \
                                     "as id or metadata.name")
            end

            Spec.new(kind: :key, path: path, segments: segments.freeze,
                     display: path, unordered: false)
          end

          def parse_hash(format, hash)
            normalized = normalize_hash_keys(format, hash)
            if attribute_format?(format)
              parse_attribute_hash(format, hash, normalized)
            elsif key_format?(format)
              parse_key_hash(format, hash, normalized)
            else
              raise Canon::Error,
                    "match_by is not supported for format #{format.inspect}"
            end
          end

          def normalize_hash_keys(format, hash)
            normalized = {}
            hash.each do |key, value|
              unless key.is_a?(Symbol) || key.is_a?(String)
                raise invalid_match_by(format, hash,
                                       "hash keys must be symbols or strings")
              end

              normalized[key.to_sym] = value
            end
            normalized
          end

          def parse_attribute_hash(format, raw, normalized)
            validate_hash_keys(format, raw, normalized, ATTRIBUTE_HASH_KEYS)
            value = normalized[:attribute]
            unless value.is_a?(String)
              raise invalid_match_by(format, raw,
                                     "expected an XML/HTML attribute name")
            end

            spec = parse_attribute_string(format, value)
            with_unordered(format, raw, spec, normalized)
          end

          def parse_key_hash(format, raw, normalized)
            validate_hash_keys(format, raw, normalized, KEY_HASH_KEYS)
            value = normalized[:key]
            unless value.is_a?(String)
              raise invalid_match_by(format, raw,
                                     "expected a JSON/YAML field path")
            end

            spec = parse_key_string(format, value)
            with_unordered(format, raw, spec, normalized)
          end

          def validate_hash_keys(format, raw, normalized, allowed)
            unknown = normalized.keys - allowed
            return if unknown.empty?

            hint = allowed == ATTRIBUTE_HASH_KEYS ? "attribute" : "key"
            raise invalid_match_by(
              format, raw,
              "unknown key(s) #{unknown.join(', ')} (expected :#{hint} " \
              "and optional :unordered)"
            )
          end

          def with_unordered(format, raw, spec, normalized)
            unordered = normalized.fetch(:unordered, false)
            unless [true, false].include?(unordered)
              raise invalid_match_by(format, raw,
                                     ":unordered must be true or false")
            end

            spec.unordered = unordered
            spec
          end

          def invalid_match_by(format, raw, detail)
            Canon::Error.new(
              "Invalid match_by: #{raw.inspect} for #{format}: #{detail}",
            )
          end

          def split_qname(name)
            if name.include?(":")
              name.split(":", 2)
            else
              [nil, name]
            end
          end

          def canonical_attribute_value(element, spec)
            element.attribute_nodes.each do |attr|
              next unless attr.local_name == spec.name

              if spec.prefix
                return attr.value if attribute_prefix_matches?(attr, spec.prefix)
              elsif unprefixed_attribute?(attr)
                return attr.value
              end
            end
            nil
          end

          def attribute_prefix_matches?(attr, prefix)
            return true if attr.prefix == prefix

            prefix == "xml" && attr.namespace_uri == XML_NAMESPACE_URI
          end

          def unprefixed_attribute?(attr)
            (attr.prefix.nil? || attr.prefix.empty?) &&
              (attr.namespace_uri.nil? || attr.namespace_uri.empty?)
          end

          def tree_attribute_value(node, spec)
            node.attributes[spec.display]
          end

          def tree_object_identity(node, spec)
            current = node
            spec.segments.each_with_index do |segment, index|
              child = current.children.find do |candidate|
                candidate.attributes["key"] == segment
              end
              return nil unless child
              return nil if index < spec.segments.length - 1 && child.label != "object"

              current = child
            end
            return nil unless current.label == "value"

            type = current.attributes["type"]
            "#{type}:#{current.value}"
          end

          def scalar_identity(value)
            case value
            when String then "string:#{value}"
            when Integer then "integer:#{value}"
            when Float then "float:#{value}"
            when TrueClass, FalseClass then "boolean:#{value}"
            when NilClass then "null:"
            end
          end

          def display_scalar(value)
            case value
            when NilClass then "null"
            when String then value
            else value.to_s
            end
          end
        end
      end
    end
  end
end
