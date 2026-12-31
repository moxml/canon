# frozen_string_literal: true

require "spec_helper"
require "yaml"

# Golden semantic tree diff corpus (moxml/canon#450).
#
# spec/fixtures/semantic_golden/manifest.yml pairs small deterministic
# documents with their expected minimal operation sequence:
#
# * move — a subtree relocated across parents is one MOVE operation
#   (matched by subtree hash identity; `move_matching: true`);
# * rename — a matched label change is one RENAME operation (matched by
#   content similarity; `rename_detection: true`);
# * insert-delete — a plain structural addition is one INSERT;
# * word-text / word-attr — changed text and attribute values carry
#   token-level word diff spans on the DiffNode;
# * word-pair — a changed text node reported as DELETE + INSERT (the
#   default lane) pairs the two DiffNodes onto one shared span set.
#
# Every case is checked in both the pure-Ruby lane and the default
# (native fast path when available) lane, and twice for determinism.
module SemanticGoldenSpecHelpers
  FIXTURE_DIR = File.expand_path("../fixtures/semantic_golden", __dir__)

  module_function

  def cases
    @cases ||= YAML.safe_load_file(
      File.join(FIXTURE_DIR, "manifest.yml"),
    ).fetch("cases")
  end

  def before_content(test_case)
    File.read(File.join(FIXTURE_DIR, test_case.fetch("before")))
  end

  def after_content(test_case)
    File.read(File.join(FIXTURE_DIR, test_case.fetch("after")))
  end

  def semantic_result(test_case, native) # rubocop:disable Naming/PredicateMethod
    Canon::Comparison.equivalent?(
      before_content(test_case), after_content(test_case),
      format: test_case.fetch("format").to_sym,
      diff_algorithm: :semantic, verbose: true, native: native,
      match: (test_case["match"] || {}).transform_keys(&:to_sym)
    )
  end

  def expected_operations(test_case)
    test_case.fetch("operations").map(&:to_s)
  end

  def operation_shape(result)
    result.operations.map do |operation|
      [operation.type.to_s, operation[:path], operation[:changes]&.keys,
       operation[:old_label], operation[:new_label]]
    end
  end

  def difference_shape(result)
    result.differences.map do |diff|
      [
        diff.dimension.to_s,
        diff.path,
        diff.reason,
        diff.normative?,
        diff.serialized_before,
        diff.serialized_after,
        diff.word_diff&.segments&.map { |s| [s.operation.to_s, s.text] },
        diff.word_diff&.to_html,
      ]
    end
  end

  def spans_shape(result)
    result.differences.select(&:word_diff).map do |diff|
      {
        "dimension" => diff.dimension.to_s,
        "segments" => diff.word_diff.segments.map do |segment|
          [segment.operation.to_s, segment.text]
        end,
      }
    end
  end
end

RSpec.describe "Semantic tree diff golden corpus" do
  SemanticGoldenSpecHelpers.cases.each do |test_case|
    describe test_case.fetch("name") do
      it "produces the expected minimal operation sequence" do
        result = SemanticGoldenSpecHelpers.semantic_result(test_case, false)

        expect(result.operations.map { |op| op.type.to_s })
          .to eq(SemanticGoldenSpecHelpers.expected_operations(test_case))
        expect(result.equivalent?)
          .to eq(test_case.fetch("equivalent", false))
      end

      it "matches the default (native fast path) lane" do
        pure = SemanticGoldenSpecHelpers.semantic_result(test_case, false)
        auto = SemanticGoldenSpecHelpers.semantic_result(test_case, :auto)

        expect(SemanticGoldenSpecHelpers.operation_shape(auto))
          .to eq(SemanticGoldenSpecHelpers.operation_shape(pure))
        expect(SemanticGoldenSpecHelpers.difference_shape(auto))
          .to eq(SemanticGoldenSpecHelpers.difference_shape(pure))
      end

      it "is deterministic across repeated runs" do
        first = SemanticGoldenSpecHelpers.semantic_result(test_case, false)
        second = SemanticGoldenSpecHelpers.semantic_result(test_case, false)

        expect(SemanticGoldenSpecHelpers.operation_shape(second))
          .to eq(SemanticGoldenSpecHelpers.operation_shape(first))
        expect(SemanticGoldenSpecHelpers.difference_shape(second))
          .to eq(SemanticGoldenSpecHelpers.difference_shape(first))
      end

      if test_case["word_spans"]
        it "attaches the expected word-level change spans" do
          result = SemanticGoldenSpecHelpers.semantic_result(test_case,
                                                             false)

          expect(SemanticGoldenSpecHelpers.spans_shape(result))
            .to eq(test_case["word_spans"])
        end

        it "renders deterministic inline span html" do
          first = SemanticGoldenSpecHelpers.semantic_result(test_case, false)
          second = SemanticGoldenSpecHelpers.semantic_result(test_case, false)

          marked = first.differences.select(&:word_diff)
          html = marked.map { |diff| diff.word_diff.to_html }
          expect(html).not_to be_empty
          second_html = second.differences.select(&:word_diff)
            .map { |diff| diff.word_diff.to_html }
          expect(second_html).to eq(html)
          expect(html.join).to include("<del>")
        end
      else
        it "carries no word-level spans" do
          result = SemanticGoldenSpecHelpers.semantic_result(test_case,
                                                             false)

          expect(result.differences.select(&:word_diff)).to be_empty
        end
      end
    end
  end

  it "covers moves, renames and word-level changes" do
    names = SemanticGoldenSpecHelpers.cases.map do |test_case|
      test_case.fetch("name")
    end

    expect(names).to include("move", "rename", "word-text", "word-attr")
  end
end
