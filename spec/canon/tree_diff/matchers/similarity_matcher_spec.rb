# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../lib/canon/tree_diff"

RSpec.describe Canon::TreeDiff::Matchers::SimilarityMatcher do
  def build_tree(prefix, count)
    root = Canon::TreeDiff::Core::TreeNode.new(label: "root")
    count.times do |i|
      root.add_child(Canon::TreeDiff::Core::TreeNode.new(
                       label: "item", value: "#{prefix} #{i}",
                     ))
    end
    root
  end

  it "scans a large signature group without rebuilding the similarity sets" do
    tree1 = build_tree("alpha", 300)
    tree2 = build_tree("beta", 300)
    matching = Canon::TreeDiff::Core::Matching.new

    GC.start
    before = GC.stat(:total_allocated_objects)
    described_class.new(tree1, tree2, matching, threshold: 0.95).match
    allocated = GC.stat(:total_allocated_objects) - before

    # Only the two roots match (identical content sets); the 300x300
    # item-group scan finds no pair at the threshold.
    expect(matching.size).to eq(1)
    # The unmemoized scan built two content sets (and their strings)
    # per pair — 90,000 pairs; the memoized scan allocates the sets
    # once per node and a handful of objects per pair.
    expect(allocated).to be < 50_000
  end

  it "produces the same matches through the probe and exhaustive scans" do
    build_tree = lambda do |variant|
      root = Canon::TreeDiff::Core::TreeNode.new(label: "root")
      order = variant == :reverse ? (0...120).to_a.reverse : (0...120).to_a
      order.each do |i|
        value = "shared value #{i % 30}"
        attributes = { "id" => (i % 40).to_s }
        if (i % 10).zero?
          children = (0...40).map do |j|
            label = j == 39 && variant == :reverse ? "tail-b" : "c#{j}"
            Canon::TreeDiff::Core::TreeNode.new(label: label)
          end
          root.add_child(Canon::TreeDiff::Core::TreeNode.new(
                           label: "item", value: value,
                           attributes: attributes, children: children
                         ))
        else
          root.add_child(Canon::TreeDiff::Core::TreeNode.new(
                           label: "item", value: value,
                           attributes: attributes
                         ))
        end
      end
      root
    end

    shape = lambda do |matching|
      matching.pairs.map do |node1, node2|
        [node1.label, node1.value, node1.attributes,
         node2.label, node2.value, node2.attributes]
      end
    end

    tree1a = build_tree.call(:forward)
    tree2a = build_tree.call(:reverse)
    exhaustive = Canon::TreeDiff::Core::Matching.new
    described_class.new(tree1a, tree2a, exhaustive, threshold: 0.95,
                                                    large_group_product: 10_000_000).match

    tree1b = build_tree.call(:forward)
    tree2b = build_tree.call(:reverse)
    probe = Canon::TreeDiff::Core::Matching.new
    described_class.new(tree1b, tree2b, probe, threshold: 0.95,
                                               large_group_product: 0).match

    expect(probe.size).to be > 1
    expect(shape.call(probe)).to eq(shape.call(exhaustive))
  end
end
