# frozen_string_literal: true

require "spec_helper"

# The canon-rs native matcher fast path inside the semantic tree diff
# lane (moxml/canon#482). The semantic algorithm is canon's own; the
# native engine supplies the matching result only when its output is the
# same as the pure-Ruby matcher's, and Ruby's OperationDetector and
# OperationConverter still build the operations and DiffNodes.
# `native: false` forces the pure-Ruby matcher; `native: true` requires
# the native matcher (it raises without the extension).
RSpec.describe "semantic tree diff native fast path" do
  # rubocop:disable-next Naming/PredicateMethod
  def semantic_result(left, right, format:, **options)
    opts = {
      format: format, diff_algorithm: :semantic, verbose: true, **options
    }
    Canon::Comparison.equivalent?(left, right, opts)
  end

  def shape(result)
    {
      equivalent: result.equivalent?,
      differences: result.differences.map do |diff|
        [diff.path, diff.dimension.to_s, diff.reason, diff.normative?,
         diff.serialized_before, diff.serialized_after,
         diff.attributes_before, diff.attributes_after]
      end,
      operations: result.operations.map do |operation|
        [operation.type.to_s, operation[:path], operation[:changes]]
      end,
      statistics: result.match_options[:tree_diff_statistics],
      matching: result.match_options[:tree_diff_matching].pairs.map do |a, b|
        [a.xpath, b.xpath, a.label.to_s, b.label.to_s]
      end,
    }
  end

  parity_cases = [
    [:xml, "<root><child>old</child></root>",
     "<root><child>new</child></root>"],
    [:xml, %(<r a="1"/>), %(<r a="2"/>)],
    [:xml, "<root><i><v>1</v></i><i><v>1</v></i><i><v>2</v></i></root>",
     "<root><i><v>1</v></i><i><v>1</v></i><i><v>3</v></i></root>"],
    [:xml, "<root><a>1</a><para>shared text here</para></root>",
     "<root><a>1</a><section>shared text here</section></root>"],
    [:xml, "<root><item>Test</item></root>",
     "<root><item>Test</item></root>"],
    [:xml, "<r><a>1</a><b>2</b></r>", "<r><b>2</b><a>1</a></r>"],
    [:xml, "<root><child1>value</child1></root>",
     "<root><child1>value</child1><child2>new</child2></root>"],
    [:xml, "<root><child1>value</child1><child2>old</child2></root>",
     "<root><child1>value</child1></root>"],
    [:json, '{"a":1,"b":2}', '{"a":1,"b":3}'],
    [:json, '{"a":1,"b":{"x":1}}', '{"a":1,"b":{"x":2}}'],
    [:json, '{"a":1,"b":[1,2,3]}', '{"a":1,"b":[1,2,3,4]}'],
    [:json, "[1,2,3]", "[1,3,2]"],
    [:json, "[1,2,3]", "[2,1,3]"],
    [:json, "[1,2,3]", "[2,3,4]"],
    [:json, '{"a":1,"b":2}', '{"a":2,"b":1}'],
    [:json, '{"a":1,"b":2,"c":3}', '{"a":2,"b":1,"c":3}'],
    [:json, '[{"a":1},{"a":2}]', '[{"a":2},{"a":1}]'],
    [:json, '[{"id":"a"},{"id":"b"}]', '[{"id":"b"},{"id":"a"}]'],
    [:yaml, "a: 1\nb: 2\n", "a: 1\nb: 3\n"],
    [:yaml, "a:\n  x: 1\n  y: 2\n", "a:\n  x: 1\n  y: 3\n"],
    [:yaml, "- 1\n- 2\n- 3\n", "- 1\n- 3\n- 2\n"],
    [:yaml, "a: 1\nb: 2\n", "b: 2\na: 1\n"],
    [:html, "<div><p>a</p><p>b</p></div>", "<div><p>b</p><p>a</p></div>"],
    [:html, "<ul><li>1</li><li>2</li><li>3</li></ul>",
     "<ul><li>1</li><li>3</li><li>2</li></ul>"],
    [:html, "<p>a  b</p>", "<p>a b</p>"],
  ].freeze

  parity_cases.each do |format, left, right|
    it "matches the pure-Ruby semantic lane for #{format}: " \
       "#{left[0, 40].inspect}" do
      pure = semantic_result(left, right, format: format, native: false)
      auto = semantic_result(left, right, format: format)
      expect(shape(auto)).to eq(shape(pure))
      expect(Canon::Comparison.equivalent?(
               left, right, format: format, diff_algorithm: :semantic
             )).to eq(pure.equivalent?)

      next unless Canon::Native.available?

      forced = semantic_result(left, right, format: format, native: true)
      expect(shape(forced)).to eq(shape(pure))
    end
  end

  describe "the canon-rs LCS alignment divergence" do
    it "keeps the Ruby insert/delete semantics for a reordered JSON array" do
      left = "[1,2,3]"
      right = "[1,3,2]"
      result = semantic_result(left, right, format: :json)

      pure = semantic_result(left, right, format: :json, native: false)
      expect(shape(result)).to eq(shape(pure))
      expect(result.operations.map(&:type)).to include(:insert, :delete)
      expect(result.differences.map(&:dimension).uniq)
        .to eq([:element_structure])
    end

    it "keeps the Ruby semantics for reordered JSON object members" do
      left = '{"a":1,"b":2}'
      right = '{"a":2,"b":1}'
      result = semantic_result(left, right, format: :json)

      pure = semantic_result(left, right, format: :json, native: false)
      expect(shape(result)).to eq(shape(pure))
      expect(result.operations.map(&:type)).to include(:insert, :delete)
      expect(result.differences.map(&:dimension).uniq)
        .to eq([:element_structure])
    end
  end

  describe "fixture corpus parity" do
    { xml: "xml/*.xml", json: "json/*.json", yaml: "yaml/*.yaml" }.each do |format, glob|
      it "matches the pure-Ruby lane on every consecutive #{format} fixture pair" do
        files = Dir.glob(File.expand_path("../fixtures/#{glob}", __dir__))
        expect(files.size).to be >= 2

        files.each_cons(2) do |left_path, right_path|
          left = File.read(left_path)
          right = File.read(right_path)
          pure = semantic_result(left, right, format: format, native: false)
          auto = semantic_result(left, right, format: format)
          label = "#{File.basename(left_path)} vs #{File.basename(right_path)}"
          expect(shape(auto)).to eq(shape(pure)), label
          expect(Canon::Comparison.equivalent?(
                   left, right, format: format, diff_algorithm: :semantic
                 )).to eq(pure.equivalent?), label
        end
      end
    end
  end

  describe "inputs outside the parity contract" do
    it "keeps the pure-Ruby lane for custom match options" do
      left = "<r><a>1</a><b>2</b></r>"
      right = "<r><a>1</a><b>3</b></r>"
      pure = semantic_result(left, right, format: :xml, native: false,
                                          match: { comments: :ignore })
      custom = semantic_result(left, right, format: :xml,
                                            match: { comments: :ignore })
      expect(shape(custom)).to eq(shape(pure))
    end

    it "keeps the pure-Ruby lane for custom similarity thresholds" do
      left = "<root><item>alpha beta gamma</item><item>one two</item></root>"
      right = "<root><item>alpha beta delta</item><item>one two</item></root>"
      pure = semantic_result(left, right, format: :xml, native: false,
                                          match: { similarity_threshold: 0.5 })
      custom = semantic_result(left, right, format: :xml,
                                            match: { similarity_threshold: 0.5 })
      expect(shape(custom)).to eq(shape(pure))
    end

    it "rejects an unsupported native option" do
      expect do
        semantic_result("<r/>", "<r/>", format: :xml, native: :nope)
      end.to raise_error(Canon::Error, /Unsupported native option/)
    end
  end
end
