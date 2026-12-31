# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::TreeDiff::OperationConverter do
  def make_tree_node(label:, source_node: nil)
    Canon::TreeDiff::Core::TreeNode.new(label: label).tap do |tn|
      tn.source_node = source_node || Object.new
    end
  end

  let(:format) { :xml }
  let(:match_options) { {} }
  let(:converter) do
    described_class.new(format: format, match_options: match_options)
  end

  describe "#initialize" do
    it "creates converter with format and match options" do
      expect(converter.format).to eq(:xml)
      expect(converter.match_options).to be_a(Canon::Comparison::ResolvedMatchOptions)
    end
  end

  describe "#convert" do
    context "with INSERT operations" do
      it "converts insert operation to DiffNode" do
        node = make_tree_node(label: "div")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :insert,
          node: node,
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.size).to eq(1)
        expect(diff_nodes.first).to be_a(Canon::Diff::DiffNode)
        expect(diff_nodes.first.node1).to be_nil
        expect(diff_nodes.first.node2).to eq(node.source_node)
        expect(diff_nodes.first.dimension).to eq(:element_structure)
        expect(diff_nodes.first.reason).to include("inserted")
        expect(diff_nodes.first.normative?).to be true
      end
    end

    context "with DELETE operations" do
      it "converts delete operation to DiffNode" do
        node = make_tree_node(label: "span")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :delete,
          node: node,
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.size).to eq(1)
        expect(diff_nodes.first.node1).to eq(node.source_node)
        expect(diff_nodes.first.node2).to be_nil
        expect(diff_nodes.first.dimension).to eq(:element_structure)
        expect(diff_nodes.first.reason).to include("deleted")
        expect(diff_nodes.first.normative?).to be true
      end
    end

    context "with UPDATE operations" do
      it "converts text content update to DiffNode" do
        node1 = make_tree_node(label: "node")
        node2 = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :update,
          node1: node1,
          node2: node2,
          changes: { value: true },
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:text_content)
        expect(diff_nodes.first.reason).to eq("text content differs")
      end

      it "converts attribute update to DiffNode" do
        node1 = make_tree_node(label: "node")
        node2 = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :update,
          node1: node1,
          node2: node2,
          changes: { attributes: true },
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:attribute_values)
        expect(diff_nodes.first.reason).to eq("attribute values differ")
      end

      it "converts attribute order update to DiffNode" do
        node1 = make_tree_node(label: "node")
        node2 = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :update,
          node1: node1,
          node2: node2,
          changes: { attribute_order: true },
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:attribute_order)
        expect(diff_nodes.first.reason).to eq("attribute order differs")
      end

      it "defaults to text_content for generic updates" do
        node1 = make_tree_node(label: "node")
        node2 = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :update,
          node1: node1,
          node2: node2,
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:text_content)
      end
    end

    context "with MOVE operations" do
      it "converts move operation to DiffNode" do
        node1 = make_tree_node(label: "node")
        node2 = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :move,
          node1: node1,
          node2: node2,
          from_position: 2,
          to_position: 5,
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:element_position)
        expect(diff_nodes.first.reason).to include("moved")
        expect(diff_nodes.first.reason).to include("2")
        expect(diff_nodes.first.reason).to include("5")
      end
    end

    context "with MERGE operations" do
      it "converts merge operation to DiffNode" do
        nodes = [
          make_tree_node(label: "node"),
          make_tree_node(label: "node"),
        ]
        result = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :merge,
          nodes: nodes,
          result: result,
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:element_structure)
        expect(diff_nodes.first.reason).to include("merged")
        expect(diff_nodes.first.normative?).to be true
      end
    end

    context "with SPLIT operations" do
      it "converts split operation to DiffNode" do
        node = make_tree_node(label: "node")
        results = [
          make_tree_node(label: "node"),
          make_tree_node(label: "node"),
        ]
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :split,
          node: node,
          results: results,
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:element_structure)
        expect(diff_nodes.first.reason).to include("split")
        expect(diff_nodes.first.normative?).to be true
      end
    end

    context "with UPGRADE operations" do
      it "converts upgrade (promote) operation to DiffNode" do
        node1 = make_tree_node(label: "node")
        node2 = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :upgrade,
          node1: node1,
          node2: node2,
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:element_hierarchy)
        expect(diff_nodes.first.reason).to include("promoted")
      end
    end

    context "with DOWNGRADE operations" do
      it "converts downgrade (demote) operation to DiffNode" do
        node1 = make_tree_node(label: "node")
        node2 = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :downgrade,
          node1: node1,
          node2: node2,
        )

        diff_nodes = converter.convert([operation])

        expect(diff_nodes.first.dimension).to eq(:element_hierarchy)
        expect(diff_nodes.first.reason).to include("demoted")
      end
    end

    context "with multiple operations" do
      it "converts all operations in order" do
        insert_node = make_tree_node(label: "div")
        delete_node = make_tree_node(label: "span")

        operations = [
          Canon::TreeDiff::Operations::Operation.new(type: :insert,
                                                     node: insert_node),
          Canon::TreeDiff::Operations::Operation.new(type: :delete,
                                                     node: delete_node),
        ]

        diff_nodes = converter.convert(operations)

        expect(diff_nodes.size).to eq(2)
        expect(diff_nodes[0].dimension).to eq(:element_structure)
        expect(diff_nodes[0].reason).to include("inserted")
        expect(diff_nodes[1].dimension).to eq(:element_structure)
        expect(diff_nodes[1].reason).to include("deleted")
      end
    end

    context "with match options" do
      let(:match_options) { { element_position: :ignore } }

      it "applies match options to determine normative status" do
        node1 = make_tree_node(label: "node")
        node2 = make_tree_node(label: "node")
        operation = Canon::TreeDiff::Operations::Operation.new(
          type: :move,
          node1: node1,
          node2: node2,
        )

        diff_nodes = converter.convert([operation])

        # Since element_position is :ignore, move should be informative
        expect(diff_nodes.first.normative?).to be false
      end
    end
  end

  describe "source node extraction" do
    it "extracts source_node from TreeNode wrapper" do
      source = Object.new
      tree_node = Canon::TreeDiff::Core::TreeNode.new(label: "div")
      tree_node.source_node = source
      operation = Canon::TreeDiff::Operations::Operation.new(
        type: :insert,
        node: tree_node,
      )

      diff_nodes = converter.convert([operation])

      expect(diff_nodes.first.node2).to eq(source)
    end

    it "handles nil nodes" do
      operation = Canon::TreeDiff::Operations::Operation.new(
        type: :insert,
        node: nil,
      )

      diff_nodes = converter.convert([operation])

      expect(diff_nodes.first.node2).to be_nil
    end

    it "returns node as-is if not a TreeNode" do
      raw_node = double("RawNode")
      operation = Canon::TreeDiff::Operations::Operation.new(
        type: :insert,
        node: raw_node,
      )

      diff_nodes = converter.convert([operation])

      expect(diff_nodes.first.node2).to eq(raw_node)
    end
  end

  describe "error handling" do
    it "raises ArgumentError for unknown operation type" do
      # This shouldn't happen in practice since Operation validates types
      # But test the converter's handling
      operation = double("Operation", type: :unknown_type, metadata: {})

      expect do
        converter.convert_operation(operation)
      end.to raise_error(ArgumentError, /Unknown operation type/)
    end
  end

  describe "rename operations and word-level spans" do
    it "converts a rename operation to an element_structure DiffNode" do
      node1 = make_tree_node(label: "para")
      node2 = make_tree_node(label: "section")
      operation = Canon::TreeDiff::Operations::Operation.new(
        type: :rename,
        node1: node1,
        node2: node2,
        old_label: "para",
        new_label: "section",
        path: "/root/section[1]",
      )

      diff_nodes = converter.convert([operation])

      expect(diff_nodes.first.dimension).to eq(:element_structure)
      expect(diff_nodes.first.reason)
        .to eq("Element name changed: <para> → <section>")
      expect(diff_nodes.first.normative?).to be true
    end

    it "attaches word-level spans to a text value update" do
      node1 = make_tree_node(label: "node")
      node2 = make_tree_node(label: "node")
      operation = Canon::TreeDiff::Operations::Operation.new(
        type: :update,
        node1: node1,
        node2: node2,
        changes: { value: { old: "Hello brave world",
                            new: "Hello world" } },
      )

      diff_node = converter.convert([operation]).first

      expect(diff_node.dimension).to eq(:text_content)
      expect(diff_node.redline).to be_nil
      expect(diff_node.word_diff.segments.map { |s| [s.operation, s.text] })
        .to eq([[:equal, "Hello "], [:delete, "brave "],
                [:equal, "world"]])
      expect(diff_node.word_diff.to_html).to eq("Hello <del>brave </del>world")
    end

    it "attaches word-level spans to an attribute value update" do
      node1 = make_tree_node(label: "node")
      node2 = make_tree_node(label: "node")
      operation = Canon::TreeDiff::Operations::Operation.new(
        type: :update,
        node1: node1,
        node2: node2,
        changes: {
          attributes: {
            old: { "id" => "a", "kind" => "alpha" },
            new: { "id" => "a", "kind" => "beta" },
          },
        },
      )

      diff_node = converter.convert([operation]).first

      expect(diff_node.dimension).to eq(:attribute_values)
      expect(diff_node.word_diff.segments.map { |s| [s.operation, s.text] })
        .to eq([[:equal, 'kind="'], [:delete, "alpha"], [:insert, "beta"],
                [:equal, '"']])
    end

    it "pairs a delete and insert at the same path for text spans" do
      deleted_node = Canon::TreeDiff::Core::TreeNode.new(
        label: "text", value: "old text",
      )
      inserted_node = Canon::TreeDiff::Core::TreeNode.new(
        label: "text", value: "new text",
      )
      delete_op = Canon::TreeDiff::Operations::Operation.new(
        type: :delete, node: deleted_node, parent: nil, position: 0,
        path: "/root/item[1]/text[1]", content: "<text> \"old text\""
      )
      insert_op = Canon::TreeDiff::Operations::Operation.new(
        type: :insert, node: inserted_node, parent: nil, position: 0,
        path: "/root/item[1]/text[1]", content: "<text> \"new text\""
      )

      diff_nodes = converter.convert([insert_op, delete_op])
      insert_diff = diff_nodes[0]
      delete_diff = diff_nodes[1]

      expect(insert_diff.word_diff).to equal(delete_diff.word_diff)
      expect(delete_diff.word_diff.segments.map do |s|
        [s.operation, s.text]
      end).to eq([[:delete, "old"], [:insert, "new"], [:equal, " text"]])
    end

    it "leaves delete and insert unpaired at different paths" do
      deleted_node = Canon::TreeDiff::Core::TreeNode.new(
        label: "text", value: "old text",
      )
      inserted_node = Canon::TreeDiff::Core::TreeNode.new(
        label: "text", value: "new text",
      )
      delete_op = Canon::TreeDiff::Operations::Operation.new(
        type: :delete, node: deleted_node, parent: nil, position: 0,
        path: "/root/item[1]/text[1]", content: "old"
      )
      insert_op = Canon::TreeDiff::Operations::Operation.new(
        type: :insert, node: inserted_node, parent: nil, position: 0,
        path: "/root/item[2]/text[1]", content: "new"
      )

      diff_nodes = converter.convert([insert_op, delete_op])

      expect(diff_nodes.map(&:word_diff)).to eq([nil, nil])
    end
  end
end
