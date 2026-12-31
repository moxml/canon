# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../lib/canon/tree_diff"

RSpec.describe Canon::TreeDiff::Core::SubtreeHash do
  def node(label, value: nil, attributes: {}, children: [])
    Canon::TreeDiff::Core::TreeNode.new(
      label: label, value: value, attributes: attributes,
      children: children
    )
  end

  describe ".for_trees" do
    it "gives identical subtrees the same identity across trees" do
      tree1 = node("root", children: [
                     node("item", attributes: { "id" => "1" },
                                  children: [node("text", value: "x")]),
                   ])
      tree2 = node("root", children: [
                     node("item", attributes: { "id" => "1" },
                                  children: [node("text", value: "x")]),
                   ])

      ids = described_class.for_trees(tree1, tree2)

      expect(ids[tree1]).to eq(ids[tree2])
      expect(ids[tree1.children.first]).to eq(ids[tree2.children.first])
    end

    it "distinguishes labels, values, attribute keys and child order" do
      base = node("item", value: "x", attributes: { "a" => "1", "b" => "2" })
      other_label = node("other", value: "x",
                                  attributes: { "a" => "1", "b" => "2" })
      other_value = node("item", value: "y",
                                 attributes: { "a" => "1", "b" => "2" })
      other_keys = node("item", value: "x", attributes: { "a" => "1" })
      reordered = node("parent", children: [node("a"), node("b")])
      reversed = node("parent", children: [node("b"), node("a")])

      ids = described_class.for_trees(base, other_label, other_value,
                                      other_keys, reordered, reversed)

      expect(ids[base]).not_to eq(ids[other_label])
      expect(ids[base]).not_to eq(ids[other_value])
      expect(ids[base]).not_to eq(ids[other_keys])
      expect(ids[reordered]).not_to eq(ids[reversed])
    end

    it "ignores attribute values (attributes are content, not identity)" do
      node1 = node("item", attributes: { "id" => "1", "kind" => "alpha" })
      node2 = node("item", attributes: { "id" => "2", "kind" => "beta" })

      ids = described_class.for_trees(node1, node2)

      expect(ids[node1]).to eq(ids[node2])
    end

    it "normalizes text equivalence (entities, whitespace, nil/empty)" do
      node1 = node("text", value: "a  b")
      node2 = node("text", value: "a b")
      node3 = node("text", value: nil)
      node4 = node("text", value: "")

      ids = described_class.for_trees(node1, node2, node3, node4)

      expect(ids[node1]).to eq(ids[node2])
      expect(ids[node3]).to eq(ids[node4])
    end

    it "is deterministic across calls" do
      build = lambda do
        node("root", children: [
               node("a", value: "1"),
               node("b", children: [node("text", value: "two")]),
             ])
      end

      first_tree = build.call
      second_tree = build.call

      first = described_class.for_trees(first_tree)
      second = described_class.for_trees(second_tree)

      expect(first.keys.map { |n| [n.label, first[n]] })
        .to eq(second.keys.map { |n| [n.label, second[n]] })
    end
  end

  describe ".for_tree" do
    it "assigns an identity to every node of the tree" do
      leaf = node("leaf", value: "v")
      root = node("root", children: [leaf])

      ids = described_class.for_tree(root)

      expect(ids.keys).to contain_exactly(root, leaf)
      expect(ids[root]).not_to eq(ids[leaf])
    end
  end
end
