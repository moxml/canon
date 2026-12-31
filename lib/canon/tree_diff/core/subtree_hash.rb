# frozen_string_literal: true

module Canon
  module TreeDiff
    module Core
      # Bottom-up canonical subtree identities (Merkle-style).
      #
      # Each node is assigned an interned integer identity describing its
      # whole subtree under the same equality rules the hash matcher uses
      # (`HashMatcher#nodes_match?` / `#subtrees_match?`):
      #
      # * the node label;
      # * the node's text value, normalized the same way text equivalence
      #   is (XML entities decoded, whitespace collapsed and stripped;
      #   nil and empty are the same);
      # * the attribute key set (attribute values are content, not
      #   identity, so changed values stay in the same subtree identity);
      # * the ordered child identities.
      #
      # Identities are interned in post-order, so they are deterministic
      # for a given tree (no per-process hash randomization, no digest
      # collisions). Two nodes have the same identity exactly when the
      # hash matcher would consider their subtrees matching.
      #
      # @example
      #   ids = Canon::TreeDiff::Core::SubtreeHash.for_tree(root)
      #   ids[node_a] == ids[node_b] # same subtree content
      class SubtreeHash
        # Compute subtree identities for one tree.
        #
        # Identities are interned within one call: compare ids from the
        # same call only (use {for_trees} when comparing two trees).
        #
        # @param root [TreeNode] Tree root
        # @return [Hash<TreeNode, Integer>] node => identity id
        def self.for_tree(root)
          for_trees(root)
        end

        # Compute subtree identities for several trees with one shared
        # interner, so equal identities mean equal subtrees across trees.
        #
        # @param roots [Array<TreeNode>] Tree roots
        # @return [Hash<TreeNode, Integer>] node => identity id
        def self.for_trees(*roots)
          compute = new
          roots.each { |root| compute.assign(root) }
          compute.ids
        end

        attr_reader :ids

        def initialize
          @ids = {}.compare_by_identity
          @table = {}
          @text_cache = {}
        end

        # Walk the tree bottom-up, assigning an identity to each node.
        #
        # @param root [TreeNode] Tree root
        # @return [void]
        def assign(root)
          stack = [[root, false]]
          until stack.empty?
            node, expanded = stack.pop
            if expanded
              @ids[node] = intern(node)
            else
              stack.push([node, true])
              children = node.children
              index = children.length - 1
              while index >= 0
                stack.push([children[index], false])
                index -= 1
              end
            end
          end
        end

        private

        # Intern the canonical key of a node (children already assigned).
        #
        # @param node [TreeNode] Tree node
        # @return [Integer] identity id
        def intern(node)
          key = [
            node.label,
            text_identity(node.value),
            attribute_identity(node),
            node.children.map { |child| @ids[child] },
          ]
          @table[key] ||= @table.size + 1
        end

        # Normalized text identity (nil and empty are the same; XML
        # entities decoded, whitespace collapsed and stripped).
        #
        # @param value [String, nil] node value
        # @return [String] text identity
        def text_identity(value)
          return "" if value.nil? || value.empty?
          return @text_cache[value] if @text_cache.key?(value)

          @text_cache[value] =
            XmlEntityDecoder.decode_xml_entities(value).gsub(/\s+/, " ").strip
        end

        # Attribute identity: the sorted key set, or the full attribute
        # records when the attributes are an Array of attribute nodes
        # (`HashMatcher#nodes_match?` compares those arrays by value).
        #
        # @param node [TreeNode] Tree node
        # @return [Array] attribute identity
        def attribute_identity(node)
          attributes = node.attributes
          return attributes.keys.sort if attributes.is_a?(Hash)

          attributes.map do |attribute|
            if defined?(Canon::Xml::Nodes::AttributeNode) &&
                attribute.is_a?(Canon::Xml::Nodes::AttributeNode)
              [attribute.name, attribute.value, attribute.namespace_uri,
               attribute.prefix]
            else
              attribute.to_s
            end
          end.sort_by(&:to_s)
        end
      end
    end
  end
end
