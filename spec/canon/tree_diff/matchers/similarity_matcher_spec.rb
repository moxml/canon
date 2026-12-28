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
end
