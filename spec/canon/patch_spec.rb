# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Patch do
  describe "RFC 6902 generation on JSON" do
    def round_trip(from, to)
      ops = described_class.generate(from, to)
      [ops, described_class.apply(from, ops)]
    end

    it "emits a replace for a changed scalar" do
      ops, out = round_trip('{"a":1,"b":2}', '{"a":1,"b":3}')
      expect(ops).to eq([{ "op" => "replace", "path" => "/b", "value" => 3 }])
      expect(out).to eq(Canon.format_json('{"a":1,"b":3}'))
    end

    it "emits add and remove for a members added and dropped" do
      ops, out = round_trip('{"a":1,"b":2}', '{"a":1,"c":3}')
      expect(ops).to contain_exactly(
        { "op" => "remove", "path" => "/b" },
        { "op" => "add", "path" => "/c", "value" => 3 },
      )
      expect(out).to eq(Canon.format_json('{"a":1,"c":3}'))
    end

    it "emits a move for a reordered array element" do
      ops, out = round_trip("[1,2,3]", "[1,3,2]")
      expect(ops).to eq([
                          { "op" => "move", "from" => "/2", "path" => "/1" },
                        ])
      expect(out).to eq(Canon.format_json("[1,3,2]"))
    end

    it "emits adds at the tail of a growing array" do
      ops, out = round_trip("[1,2]", "[1,2,3,4]")
      expect(ops).to eq([
                          { "op" => "add", "path" => "/2", "value" => 3 },
                          { "op" => "add", "path" => "/3", "value" => 4 },
                        ])
      expect(out).to eq(Canon.format_json("[1,2,3,4]"))
    end

    it "emits removes from the tail of a shrinking array" do
      ops, out = round_trip("[1,2,3]", "[1]")
      expect(ops).to eq([
                          { "op" => "remove", "path" => "/2" },
                          { "op" => "remove", "path" => "/1" },
                        ])
      expect(out).to eq(Canon.format_json("[1]"))
    end

    it "replaces an array with duplicates correctly" do
      ops, out = round_trip("[1,1,2]", "[1,2,2]")
      expect(out).to eq(Canon.format_json("[1,2,2]"))
      expect(ops).not_to be_empty
    end

    it "replaces the root when the document shape changes" do
      ops, out = round_trip('{"a":1}', "[1,2]")
      expect(ops).to eq([{ "op" => "replace", "path" => "", "value" => [1, 2] }])
      expect(out).to eq(Canon.format_json("[1,2]"))
    end

    it "escapes RFC 6901 pointer tokens" do
      ops, out = round_trip('{"a/b":1,"m~n":2}', '{"a/b":9,"m~n":2}')
      expect(ops).to eq([
                          { "op" => "replace", "path" => "/a~1b", "value" => 9 },
                        ])
      expect(out).to eq(Canon.format_json('{"a/b":9,"m~n":2}'))
    end

    it "treats canon-equivalent documents as equal: no operations" do
      expect(described_class.generate('{"b":2,"a":1}', '{"a":1,"b":2}')).to eq([])
      expect(described_class.generate('{"a":{"y":1,"x":2}}', '{"a":{"x":2,"y":1}}')).to eq([])
    end

    it "treats canon-inequivalent scalars (1 vs 1.0) as different" do
      ops = described_class.generate('{"a":1}', '{"a":1.0}')
      expect(ops).to eq([{ "op" => "replace", "path" => "/a", "value" => 1.0 }])
    end

    it "applies an empty patch as the canonical identity" do
      doc = '{"b":2,"a":1}'
      expect(described_class.apply(doc, [])).to eq(Canon.format_json(doc))
    end
  end

  describe "RFC 6902 generation on YAML" do
    def round_trip(from, to)
      ops = described_class.generate(from, to, format: :yaml)
      [ops, described_class.apply(from, ops, format: :yaml)]
    end

    it "patches mappings and sequences" do
      ops, out = round_trip("a: 1\nb: [1, 2, 3]\n", "a: 2\nb: [3, 1, 2]\n")
      expect(ops).to include(
        { "op" => "replace", "path" => "/a", "value" => 2 },
        { "op" => "move", "from" => "/b/2", "path" => "/b/0" },
      )
      expect(out).to eq(Canon.format_yaml("a: 2\nb: [3, 1, 2]\n"))
    end

    it "keeps YAML scalar types distinct (1 vs 1.0)" do
      ops = described_class.generate("a: 1\n", "a: 1.0\n", format: :yaml)
      expect(ops).to eq([{ "op" => "replace", "path" => "/a", "value" => 1.0 }])
    end

    it "addresses non-string scalar keys by their spelling" do
      ops, out = round_trip("1: a\n", "1: b\n")
      expect(ops).to eq([{ "op" => "replace", "path" => "/1", "value" => "b" }])
      expect(out).to eq(Canon.format_yaml("1: b\n"))
    end

    it "keeps the original key object when patching a non-string key" do
      patched = described_class.apply_data(
        { 1 => "a" }, [{ "op" => "replace", "path" => "/1", "value" => "b" }],
        format: :yaml
      )
      expect(patched).to eq({ 1 => "b" })
    end

    it "raises when two mapping keys share a pointer spelling" do
      data = { "a" => 1, :a => 2 }
      expect { described_class.generate(data, { "a" => 1, :a => 3 }, format: :yaml) }
        .to raise_error(Canon::PatchUnrepresentableError, /pointer spelling/)
    end
  end

  describe "application semantics" do
    it "applies add, remove, replace, move, copy and test" do
      patch = [
        { "op" => "test", "path" => "/a", "value" => 1 },
        { "op" => "replace", "path" => "/a", "value" => 10 },
        { "op" => "add", "path" => "/c", "value" => true },
        { "op" => "move", "from" => "/c", "path" => "/d" },
        { "op" => "copy", "from" => "/a", "path" => "/e" },
        { "op" => "remove", "path" => "/d" },
      ]
      out = described_class.apply('{"a":1}', patch)
      expect(out).to eq(Canon.format_json('{"a":10,"e":10}'))
    end

    it "accepts a JSON patch document text" do
      text = '[{"op":"add","path":"/b","value":2}]'
      out = described_class.apply('{"a":1}', text)
      expect(out).to eq(Canon.format_json('{"a":1,"b":2}'))
    end

    it "accepts symbol-keyed operation hashes" do
      out = described_class.apply(
        '{"a":1}', [{ op: "replace", path: "/a", value: 2 }]
      )
      expect(out).to eq(Canon.format_json('{"a":2}'))
    end

    it "supports the RFC 6902 '-' array append token" do
      out = described_class.apply(
        "[1,2]", [{ "op" => "add", "path" => "/-", "value" => 3 }]
      )
      expect(out).to eq(Canon.format_json("[1,2,3]"))
    end

    it "does not mutate the input data" do
      data = { "a" => [1, 2] }
      described_class.apply_data(data, [{ "op" => "replace", "path" => "/a/0", "value" => 9 }])
      expect(data).to eq({ "a" => [1, 2] })
    end

    it "raises a PatchError naming the operation for an unresolvable pointer" do
      bad = { "op" => "replace", "path" => "/nope", "value" => 1 }
      expect { described_class.apply('{"a":1}', [bad]) }
        .to raise_error(Canon::PatchError) { |error|
          expect(error.message).to include("/nope")
          expect(error.op).to eq(bad)
        }
    end

    it "raises for an out-of-range array index" do
      bad = { "op" => "remove", "path" => "/1" }
      expect { described_class.apply("[1]", [bad]) }
        .to raise_error(Canon::PatchError, /out of range/)
    end

    it "raises when a test operation fails" do
      expect do
        described_class.apply('{"a":1}', [{ "op" => "test", "path" => "/a", "value" => 2 }])
      end.to raise_error(Canon::PatchError, /test operation failed/)
    end

    it "raises for a malformed pointer or operation" do
      expect { described_class.apply("{}", [{ "op" => "zip", "path" => "" }]) }
        .to raise_error(Canon::PatchError, /unknown op/)
      expect { described_class.apply("{}", [{ "op" => "add", "path" => "a", "value" => 1 }]) }
        .to raise_error(Canon::PatchError, /must start with/)
      expect { described_class.apply("{}", '{"op":"add"}') }
        .to raise_error(Canon::PatchError, /array of operations/)
    end

    it "round-trips through serialize/load_ops" do
      ops = described_class.generate('{"a":1}', '{"a":2,"b":[1,2]}')
      text = described_class.serialize(ops)
      expect(described_class.load_ops(text)).to eq(ops)
    end
  end

  describe "RFC 7396 JSON Merge Patch" do
    # The RFC 7396 section 3 test table.
    [
      ['{"a":"b"}', '{"a":"c"}', '{"a":"c"}'],
      ['{"a":"b"}', '{"b":"c"}', '{"a":"b","b":"c"}'],
      ['{"a":"b"}', '{"a":null}', "{}"],
      ['{"a":"b","b":"c"}', '{"a":null}', '{"b":"c"}'],
      ['{"a":["b"]}', '{"a":"c"}', '{"a":"c"}'],
      ['{"a":"c"}', '{"a":["b"]}', '{"a":["b"]}'],
      ['{"a":{"b":"c"}}', '{"a":{"b":"d","c":null}}', '{"a":{"b":"d"}}'],
      ['{"a":[{"b":"c"}]}', '{"a":[1]}', '{"a":[1]}'],
      ['{"e":null}', '{"a":1}', '{"e":null,"a":1}'],
      ["[1,2]", '{"a":"b","c":null}', '{"a":"b"}'],
      ["{}", '{"a":{"bb":{"ccc":null}}}', '{"a":{"bb":{}}}'],
    ].each do |target, patch, expected|
      it "applies #{patch} to #{target}" do
        expect(described_class.merge_patch(target, patch))
          .to eq(Canon.format_json(expected))
      end
    end

    it "generates a merge patch whose application is the target" do
      from = '{"a":1,"b":{"c":2,"d":3},"e":[1,2]}'
      to = '{"a":1,"b":{"c":9},"f":"new"}'
      patch = described_class.merge_generate(from, to)
      expect(described_class.merge_patch(from, patch)).to eq(Canon.format_json(to))
    end

    it "refuses a merge patch for a target carrying a null" do
      expect { described_class.merge_generate('{"a":1}', '{"a":null}') }
        .to raise_error(Canon::PatchUnrepresentableError, /null/)
    end
  end

  describe "the round-trip property" do
    # A seeded generator of JSON-shaped documents: the property must hold
    # for every (from, to) pair — apply(from, generate(from, to)) is the
    # canonical form of to.
    def random_value(rng, depth)
      case rng.rand(depth.zero? ? 4 : 7)
      when 0 then nil
      when 1 then rng.rand(2).zero?
      when 2 then rng.rand(100)
      when 3 then %w[alpha beta gamma delta].sample(random: rng)
      when 4 then Array.new(rng.rand(4)) { random_value(rng, depth - 1) }
      else
        keys = %w[a b c d e]
        keys.sample(rng.rand(4), random: rng).to_h do |key|
          [key, random_value(rng, depth - 1)]
        end
      end
    end

    it "holds across seeded random document pairs" do
      rng = Random.new(20_261_227)
      200.times do
        from = described_class.deep_copy(random_value(rng, 3))
        to = described_class.deep_copy(random_value(rng, 3))
        from_text = Canon::JsonParsing.generate(from)
        to_text = Canon::JsonParsing.generate(to)
        ops = described_class.generate(from_text, to_text)
        expect(described_class.apply(from_text, ops))
          .to eq(Canon.format_json(to_text))
      end
    end

    it "holds for canon-equivalent inputs with an empty patch" do
      rng = Random.new(20_261_227)
      50.times do
        doc = random_value(rng, 3)
        text = Canon::JsonParsing.generate(doc)
        expect(described_class.generate(text, Canon.format_json(text))).to eq([])
      end
    end

    it "holds for the merge patch generator on null-free documents" do
      rng = Random.new(424_242)
      100.times do
        from = ensure_no_null(random_value(rng, 3))
        to = ensure_no_null(random_value(rng, 3))
        from_text = Canon::JsonParsing.generate(from)
        to_text = Canon::JsonParsing.generate(to)
        patch = described_class.merge_generate(from_text, to_text)
        patch_text = Canon::JsonParsing.generate(patch)
        expect(described_class.merge_patch(from_text, patch_text))
          .to eq(Canon.format_json(to_text))
      end
    end

    def ensure_no_null(value)
      case value
      when Hash then value.transform_values { |v| ensure_no_null(v) }
      when Array then value.map { |v| ensure_no_null(v) }
      when nil then "null-replaced"
      else value
      end
    end
  end

  describe "format validation" do
    it "rejects formats without a patch layer" do
      expect { described_class.generate("a", "b", format: :html) }
        .to raise_error(Canon::Error, /Unsupported patch format/)
    end
  end

  describe "the Canon shorthands" do
    it "exposes patch, apply_patch and merge_patch" do
      ops = Canon.patch('{"a":1}', '{"a":2}')
      expect(ops).to eq([{ "op" => "replace", "path" => "/a", "value" => 2 }])
      expect(Canon.apply_patch('{"a":1}', ops)).to eq(Canon.format_json('{"a":2}'))
      expect(Canon.merge_patch('{"a":1,"b":2}', '{"b":null}'))
        .to eq(Canon.format_json('{"a":1}'))
    end
  end
end
