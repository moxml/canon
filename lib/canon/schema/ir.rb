# frozen_string_literal: true

module Canon
  module Schema
    # A loaded Schema IR: the dialect, the root {Node}, named
    # definitions and local-reference resolution. Remote references are
    # never fetched (safe remote-ref refusal).
    class IR
      # @return [String] schema dialect URI
      attr_reader :dialect
      # @return [Node] root schema node
      attr_reader :root
      # @return [Hash{String => Node}] named definitions ($defs entries)
      attr_reader :definitions
      # @return [Object, nil] raw schema document (for pointer resolution)
      attr_reader :raw

      def initialize(dialect:, root:, definitions: {}, raw: nil,
                     resolver: nil)
        @dialect = dialect.to_s
        @root = validate_root(root)
        @definitions = normalize_definitions(definitions)
        @raw = raw
        @resolver = resolver
        @ref_cache = {}
        freeze
      end

      # Rebuilds an IR from {#to_h}. Reference resolution against raw
      # documents is only available on an IR produced by a loader.
      def self.from_h(hash)
        value = hash.each_with_object({}) { |(k, v), out| out[k.to_sym] = v }
        definitions = (value[:definitions] || {}).each_with_object({}) do |(k, v), out|
          out[k.to_s] = v.is_a?(Hash) ? Node.from_h(v) : v
        end
        new(
          dialect: value.fetch(:dialect),
          root: Node.from_h(value.fetch(:root)),
          definitions: definitions,
        )
      end

      # Resolves a local reference ("#" or "#/..." JSON Pointer). Remote
      # references are refused.
      def resolve_ref(ref)
        text = ref.to_s
        unless text.start_with?("#")
          raise RemoteRefError,
                "remote schema reference refused: #{ref.inspect}"
        end
        return @ref_cache[text] if @ref_cache.key?(text)

        node = if @resolver
                 @resolver.call(self, text)
               else
                 resolve_definition_ref(text)
               end
        @ref_cache[text] = node
        node
      end

      # Resolves a node whose kind is :ref; other nodes return self.
      def resolve_node(node)
        return nil if node.nil?
        return node unless node.is_a?(Node) && node.kind == :ref && node.ref

        resolve_ref(node.ref)
      end
      alias deref resolve_node

      # Looks up a definition by name (without the `$defs/` prefix).
      def definition(name)
        @definitions[name.to_s]
      end

      # Finds a Node by schema path or name; the root path is "".
      def node_at(path)
        return @root if path.nil? || path.to_s.empty?

        target = path.to_s
        return @root if @root.path == target
        return @root if @root.name == target

        found = find_node(@root, target)
        return found if found

        raise InvalidSchemaError, "schema node not found: #{path.inspect}"
      end

      # @return [Hash] JSON-ready representation
      def to_h
        {
          dialect: @dialect,
          root: @root.to_h,
          definitions: @definitions.each_with_object({}) do |(key, node), out|
            out[key] = node.to_h
          end,
        }
      end

      def ==(other)
        other.is_a?(IR) && other.to_h == to_h
      end
      alias eql? ==

      def hash
        [self.class, to_h].hash
      end

      private

      def validate_root(root)
        return root if root.is_a?(Node)

        raise InvalidSchemaError,
              "schema root must be a Node, got #{root.class}"
      end

      def normalize_definitions(definitions)
        unless definitions.is_a?(Hash)
          raise InvalidSchemaError, "definitions must be a Hash"
        end

        definitions.each_with_object({}) do |(key, value), out|
          unless value.is_a?(Node)
            raise InvalidSchemaError,
                  "definition #{key.inspect} must be a Node"
          end
          out[key.to_s] = value
        end.freeze
      end

      def resolve_definition_ref(text)
        pointer = text.delete_prefix("#")
        pointer = pointer.delete_prefix("/")
        tokens = pointer.split("/").map do |token|
          token.gsub("~1", "/").gsub("~0", "~")
        end
        if tokens.length == 2 &&
            %w[$defs definitions].include?(tokens[0]) &&
            @definitions.key?(tokens[1])
          return @definitions[tokens[1]]
        end
        if tokens.empty?
          return @root
        end

        raise InvalidSchemaError,
              "unresolved local schema reference: #{text.inspect}"
      end

      def find_node(node, target)
        return node if node.path == target || node.name == target

        node.children.each do |child|
          found = find_node(child, target)
          return found if found
        end
        node.properties.each_value do |child|
          found = find_node(child, target)
          return found if found
        end
        [node.items, node.contains, node.additional_properties,
         node.unevaluated_properties, node.property_names].each do |child|
          next unless child

          found = find_node(child, target)
          return found if found
        end
        node.prefix_items.each do |child|
          found = find_node(child, target)
          return found if found
        end
        (node.any_of + node.one_of + node.all_of +
          [node.not_schema].compact).each do |child|
          found = find_node(child, target)
          return found if found
        end
        node.pattern_properties.each_value do |child|
          found = find_node(child, target)
          return found if found
        end
        node.dependent_schemas.each_value do |child|
          found = find_node(child, target)
          return found if found
        end
        nil
      end
    end
  end
end
