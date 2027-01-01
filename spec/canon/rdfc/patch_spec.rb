# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Rdfc::Patch do
  let(:first) do
    "<http://example.org/s2> <http://example.org/p> <http://example.org/o> .\n" \
      "<http://example.org/s> <http://example.org/p> \"old\" .\n" \
      "<http://example.org/s> <http://example.org/p> <http://example.org/o> " \
      "<http://example.org/g> .\n"
  end
  let(:second) do
    "<http://example.org/s2> <http://example.org/p> <http://example.org/o> .\n" \
      "<http://example.org/s> <http://example.org/p> \"new\" .\n" \
      "<http://example.org/s> <http://example.org/p> <http://example.org/o> " \
      "<http://example.org/g> .\n" \
      "<http://example.org/s3> <http://example.org/p> \"added\" .\n"
  end

  describe ".operations" do
    it "returns deterministic deletes then adds with parsed quads" do
      operations = described_class.operations(first, second)
      expect(operations.map(&:to_h)).to eq(
        [
          { action: :delete,
            statement: "<http://example.org/s> " \
                       "<http://example.org/p> \"old\" .",
            blank_node: false },
          { action: :add,
            statement: "<http://example.org/s3> " \
                       "<http://example.org/p> \"added\" .",
            blank_node: false },
          { action: :add,
            statement: "<http://example.org/s> " \
                       "<http://example.org/p> \"new\" .",
            blank_node: false },
        ],
      )
      expect(operations.map(&:action)).to eq(%i[delete add add])
      expect(operations.first.statement)
        .to eq('<http://example.org/s> <http://example.org/p> "old" .')
      expect(described_class.operations(first, first)).to eq([])
    end

    it "flags blank-node operations" do
      blank_a = "_:x <http://example.org/p> \"a\" .\n"
      blank_b = "_:x <http://example.org/p> \"b\" .\n"
      operations = described_class.operations(blank_a, blank_b)
      expect(operations.map(&:blank_node?)).to eq([true, true])
      expect(operations.first.statement)
        .to eq('_:c14n0 <http://example.org/p> "a" .')
    end

    it "is value-comparable" do
      one = described_class.operations(first, second).first
      two = described_class.operations(first, second).first
      expect(one).to eq(two)
      expect(one.hash).to eq(two.hash)
    end
  end

  describe ".rdf_patch" do
    it "emits a deterministic transaction with deletes before adds" do
      patch = described_class.rdf_patch(first, second)
      expect(patch).to eq(
        "TX .\n" \
        "D <http://example.org/s> <http://example.org/p> \"old\" .\n" \
        "A <http://example.org/s3> <http://example.org/p> \"added\" .\n" \
        "A <http://example.org/s> <http://example.org/p> \"new\" .\n" \
        "TC .\n",
      )
      expect(described_class.rdf_patch(first, second)).to eq(patch)
      expect(described_class.rdf_patch(first, first)).to eq("")
    end

    it "emits graph-scoped quads" do
      a = "<http://example.org/s> <http://example.org/p> \"a\" " \
          "<http://example.org/g> .\n"
      b = "<http://example.org/s> <http://example.org/p> \"b\" " \
          "<http://example.org/g> .\n"
      patch = described_class.rdf_patch(a, b)
      expect(patch).to include(
        'D <http://example.org/s> <http://example.org/p> "a" ' \
        "<http://example.org/g> .\n",
      )
      expect(patch).to include(
        'A <http://example.org/s> <http://example.org/p> "b" ' \
        "<http://example.org/g> .\n",
      )
    end

    it "emits sorted prefix additions and deletions" do
      patch = described_class.rdf_patch(
        first, second,
        prefixes: { "ex" => "http://example.org/",
                    "a" => "http://example.org/a#" },
        prefix_deletes: { "old" => "http://old.example/" }
      )
      expect(patch).to include(
        "TX .\n" \
        "PA \"a\" \"http://example.org/a#\" .\n" \
        "PA \"ex\" \"http://example.org/\" .\n" \
        "PD \"old\" \"http://old.example/\" .\n",
      )
    end

    it "omits transactions when transaction: false" do
      patch = described_class.rdf_patch(first, second, transaction: false)
      expect(patch).not_to include("TX .")
      expect(patch).not_to include("TC .")
      expect(patch.lines.first).to start_with("D ")
    end

    it "marks blank-node operations by default and can allow or refuse them" do
      blank_a = "_:x <http://example.org/p> \"a\" .\n"
      blank_b = "_:x <http://example.org/p> \"b\" .\n"
      marked = described_class.rdf_patch(blank_a, blank_b)
      expect(marked).to include(described_class::BLANK_NODE_WARNING)
      expect(marked.scan(described_class::BLANK_NODE_WARNING).length)
        .to eq(2)
      unmarked = described_class.rdf_patch(blank_a, blank_b,
                                           blank_nodes: :allow)
      expect(unmarked).not_to include(described_class::BLANK_NODE_WARNING)
      expect do
        described_class.rdf_patch(blank_a, blank_b, blank_nodes: :refuse)
      end.to raise_error(Canon::RdfPatchError, /blank-node operations/)
    end

    it "validates options and limits" do
      expect do
        described_class.rdf_patch(first, second, blank_nodes: :other)
      end.to raise_error(Canon::RdfPatchError, /blank_nodes/)
      expect do
        described_class.rdf_patch(first, second, prefixes: "ex")
      end.to raise_error(Canon::RdfPatchError, /prefixes must be a Hash/)
      expect do
        described_class.rdf_patch(first, second,
                                  prefixes: { "ex" => "" })
      end.to raise_error(Canon::RdfPatchError, /namespace/)
      expect do
        described_class.rdf_patch(first, second, max_operations: 1)
      end.to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:rdf_patch_operations)
      end
      expect do
        described_class.rdf_patch(first, second, max_patch_bytes: 10)
      end.to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:rdf_patch_bytes)
      end
      expect do
        described_class.rdf_patch(first, second, max_operations: 0)
      end.to raise_error(Canon::RdfPatchError, /max_operations/)
    end

    it "is exposed through Canon::Rdfc.rdf_patch" do
      expect(Canon::Rdfc.rdf_patch(first, second))
        .to eq(described_class.rdf_patch(first, second))
    end
  end

  describe ".sparql_update" do
    it "emits DELETE DATA and INSERT DATA with graph blocks" do
      update = described_class.sparql_update(first, second)
      expect(update).to eq(
        "DELETE DATA {\n  " \
        "<http://example.org/s> <http://example.org/p> \"old\" .\n" \
        "} ;\n" \
        "INSERT DATA {\n  " \
        "<http://example.org/s3> <http://example.org/p> \"added\" .\n  " \
        "<http://example.org/s> <http://example.org/p> \"new\" .\n" \
        "}\n",
      )
    end

    it "emits GRAPH blocks for named graphs" do
      a = "<http://example.org/s> <http://example.org/p> \"a\" " \
          "<http://example.org/g> .\n"
      b = "<http://example.org/s> <http://example.org/p> \"b\" " \
          "<http://example.org/g> .\n"
      update = described_class.sparql_update(a, b)
      expect(update).to include(
        "DELETE DATA {\n  GRAPH <http://example.org/g> {\n    " \
        "<http://example.org/s> <http://example.org/p> \"a\" .\n  " \
        "}\n}",
      )
      expect(update).to include(
        "INSERT DATA {\n  GRAPH <http://example.org/g> {\n    " \
        "<http://example.org/s> <http://example.org/p> \"b\" .\n  " \
        "}\n}",
      )
    end

    it "emits only the non-empty block and empty text for equivalents" do
      add_only = described_class.sparql_update(
        first, "#{first}<http://example.org/s4> <http://example.org/p> \"4\" .\n"
      )
      expect(add_only).to start_with("INSERT DATA {\n")
      expect(add_only).not_to include("DELETE DATA")
      expect(described_class.sparql_update(first, first)).to eq("")
    end

    it "refuses blank-node operations" do
      blank_a = "_:x <http://example.org/p> \"a\" .\n"
      blank_b = "_:x <http://example.org/p> \"b\" .\n"
      expect do
        described_class.sparql_update(blank_a, blank_b)
      end.to raise_error(Canon::RdfPatchError, /blank-node operations/)
    end

    it "enforces operation and byte limits" do
      expect do
        described_class.sparql_update(first, second, max_operations: 1)
      end.to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:rdf_patch_operations)
      end
      expect do
        described_class.sparql_update(first, second, max_patch_bytes: 10)
      end.to raise_error(Canon::SizeLimitExceededError) do |error|
        expect(error.limit_type).to eq(:rdf_patch_bytes)
      end
    end

    it "is exposed through Canon::Rdfc.sparql_update" do
      expect(Canon::Rdfc.sparql_update(first, second))
        .to eq(described_class.sparql_update(first, second))
    end
  end

  describe ".apply" do
    it "round-trips a generated patch to the second canonical dataset" do
      patch = described_class.rdf_patch(first, second)
      applied = described_class.apply(patch, first)
      expect(Canon::Rdfc.equivalent?(second, applied)).to be(true)
      expect(applied).to eq(Canon::Rdfc.canonicalize(second))
      expect(described_class.apply("", first))
        .to eq(Canon::Rdfc.canonicalize(first))
    end

    it "round-trips named graphs and blank nodes through canonical labels" do
      a = "_:x <http://example.org/p> \"a\" <http://example.org/g> .\n"
      b = "_:x <http://example.org/p> \"b\" <http://example.org/g> .\n"
      patch = described_class.rdf_patch(a, b)
      applied = described_class.apply(patch, a)
      expect(Canon::Rdfc.equivalent?(b, applied)).to be(true)
    end

    it "ignores prefix, transaction and comment lines" do
      patch = described_class.rdf_patch(
        first, second, prefixes: { "ex" => "http://example.org/" }
      )
      expect(described_class.apply(patch, first))
        .to eq(described_class.apply(
                 described_class.rdf_patch(first, second, transaction: false),
                 first,
               ))
    end

    it "treats deletes of absent quads and duplicate adds as set operations" do
      patch = "TX .\n" \
              "D <http://example.org/missing> <http://example.org/p> \"x\" .\n" \
              "A <http://example.org/s2> <http://example.org/p> " \
              "<http://example.org/o> .\n" \
              "TC .\n"
      expect(described_class.apply(patch, first))
        .to eq(Canon::Rdfc.canonicalize(first))
    end

    it "rejects malformed and unsupported patch lines" do
      expect do
        described_class.apply("X <s> <p> <o> .\n", first)
      end.to raise_error(Canon::RdfPatchError, /unsupported RDF Patch line 1/)
      expect do
        described_class.apply("A <s> <p> .\n", first)
      end.to raise_error(Canon::RdfPatchError, /malformed RDF Patch quad/)
      expect do
        described_class.apply("TA .\n", first)
      end.to raise_error(Canon::RdfPatchError, /transaction abort/)
      expect do
        described_class.apply("PA bad .\n", first)
      end.to raise_error(Canon::RdfPatchError, /malformed RDF Patch prefix/)
      expect do
        described_class.apply(42, first)
      end.to raise_error(Canon::RdfPatchError, /must both be/)
      expect do
        described_class.apply("A <http://example.org/s> <http://example.org/p> " \
                              "\"x\" .\n", first, max_operations: 0)
      end.to raise_error(Canon::RdfPatchError, /max_operations/)
    end

    it "is exposed through Canon::Rdfc.apply_patch" do
      patch = described_class.rdf_patch(first, second)
      expect(Canon::Rdfc.apply_patch(patch, first))
        .to eq(described_class.apply(patch, first))
    end
  end
end
