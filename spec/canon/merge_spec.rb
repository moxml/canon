# frozen_string_literal: true

require "spec_helper"

# The merge corpus: one directory per case under spec/fixtures/merge,
# carrying base/ours/theirs documents in the case's format plus
# expected.json with the clean flag, canonical merged text and conflicts.
module MergeSpecFixtures
  CORPUS_ROOT = File.expand_path("../fixtures/merge", __dir__)
end

RSpec.describe Canon::Merge do
  # Every behavioural example runs the pure-Ruby lane (`native: false`);
  # the native lane is pinned by the differential parity block at the
  # bottom, which runs only when the magnus extension is built.
  def merge(base, ours, theirs, **options)
    described_class.merge(base, ours, theirs, native: false, **options)
  end

  def merge_yaml(base, ours, theirs, **options)
    merge(base, ours, theirs, format: :yaml, **options)
  end

  def json_canonical(source)
    Canon::Json::JCS.canonicalize(source)
  end

  describe "clean merges" do
    it "composes disjoint JSON edits into the canonical form" do
      result = merge('{"a":1,"b":{"c":2,"d":3}}',
                     '{"a":1,"b":{"c":9,"d":3}}',
                     '{"a":1,"b":{"c":2,"d":4}}')
      expect(result.clean?).to be(true)
      expect(result.conflicts).to eq([])
      expect(result.merged).to eq('{"a":1,"b":{"c":9,"d":4}}')
      expect(result.format).to eq(:json)
    end

    it "takes an identical edit on both sides once" do
      result = merge('{"a":1,"b":2}', '{"a":9,"b":2}', '{"a":9,"b":2}')
      expect(result.clean?).to be(true)
      expect(result.merged).to eq('{"a":9,"b":2}')
    end

    it "accepts an identical deletion on both sides" do
      result = merge('{"a":1,"b":2}', '{"a":1}', '{"a":1}')
      expect(result.clean?).to be(true)
      expect(result.merged).to eq('{"a":1}')
    end

    it "accepts a deletion from one side only" do
      expect(merge('{"a":1,"b":2}', '{"a":1}', '{"a":1,"b":2}').merged)
        .to eq('{"a":1}')
      expect(merge('{"a":1,"b":2}', '{"a":1,"b":2}', '{"a":1}').merged)
        .to eq('{"a":1}')
      expect(merge('{"a":1,"b":2}', '{"a":9,"b":2}', '{"a":1}').merged)
        .to eq('{"a":9}')
    end

    it "accepts an addition from one side only" do
      expect(merge('{"a":1}', '{"a":1,"b":2}', '{"a":1}').merged)
        .to eq('{"a":1,"b":2}')
      expect(merge('{"a":1}', '{"a":1,"b":2}', '{"a":1,"c":3}').merged)
        .to eq('{"a":1,"b":2,"c":3}')
    end

    it "treats reformatting and key reordering as no change" do
      base = "{\n  \"b\": 2,\n  \"a\": 1\n}"
      ours = '{"a":10,"b":2}'
      theirs = "{ \"b\" : 2, \"a\" : 1 }"
      result = merge(base, ours, theirs)
      expect(result.clean?).to be(true)
      expect(result.merged).to eq('{"a":10,"b":2}')
    end

    it "treats canonical-equivalent differences on both sides as agreement" do
      result = merge('{"a":1,"b":2}', '{"b":2,"a":1}', "{\n  \"a\": 1,\n  \"b\": 2\n}")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq('{"a":1,"b":2}')
    end

    it "renders JSON root scalars and containers canonically" do
      expect(merge("1", "2", "1", format: :json).merged).to eq("2")
      expect(merge("{}", "{}", '{"a":1}').merged).to eq('{"a":1}')
      expect(merge("[1]", "[1]", "[1,2]").merged).to eq("[1,2]")
    end

    it "keeps JSON numeric types distinct (1 vs 1.0)" do
      result = merge('{"a":1}', '{"a":2}', '{"a":1.0}')
      expect(result.clean?).to be(false)
      expect(result.conflicts.first[:path]).to eq("/a")
      expect(result.conflicts.first[:reason]).to eq(:value)
    end

    it "merges YAML mappings into canonical key-sorted YAML" do
      result = merge_yaml("b:\n  c: 2\n  d: 3\na: 1\n",
                          "a: 10\nb:\n  d: 3\n  c: 2\n",
                          "b:\n  c: 2\n  d: 30\na: 1\n")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("---\na: 10\nb:\n  c: 2\n  d: 30\n")
      expect(result.format).to eq(:yaml)
    end

    it "detects YAML from the document content when format is omitted" do
      result = described_class.merge("a: 1\nb: 2\n", "a: 9\nb: 2\n",
                                     "a: 1\nb: 8\n", native: false)
      expect(result.format).to eq(:yaml)
      expect(result.merged).to eq("---\na: 9\nb: 8\n")
    end

    it "detects JSON from the document content when format is omitted" do
      result = described_class.merge('{"a":1}', '{"a":1,"b":2}', '{"a":1}', native: false)
      expect(result.format).to eq(:json)
      expect(result.merged).to eq('{"a":1,"b":2}')
    end

    it "keeps YAML scalar types distinct (1 vs 1.0)" do
      result = merge_yaml("a: 1\n", "a: 2\n", "a: 1.0\n")
      expect(result.clean?).to be(false)
      expect(result.conflicts.first[:reason]).to eq(:value)
    end

    it "merges XML detected from the document content" do
      result = described_class.merge("<doc><a>1</a></doc>",
                                     "<doc><a>2</a></doc>",
                                     "<doc><a>1</a></doc>", native: false)
      expect(result.format).to eq(:xml)
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("<doc><a>2</a></doc>")
    end

    it "merges HTML detected from the document content" do
      base = '<html><body><p id="a">x</p></body></html>'
      ours = '<html><body><p id="a">y</p></body></html>'
      result = described_class.merge(base, ours, base, native: false)
      expect(result.format).to eq(:html)
      expect(result.clean?).to be(true)
      expect(result.merged)
        .to eq('<html><head></head><body><p id="a">y</p></body></html>')
    end
  end

  describe "conflict reasons" do
    it "reports a value conflict with the base, ours and theirs values" do
      result = merge('{"a":1}', '{"a":2}', '{"a":3}')
      expect(result.clean?).to be(false)
      expect(result.merged).to eq('{"a":2}')
      expect(result.conflicts).to eq([{
                                       path: "/a", base: 1, ours: 2, theirs: 3,
                                       reason: :value
                                     }])
    end

    it "reports a nested value conflict at its pointer" do
      result = merge('{"a":{"b":1}}', '{"a":{"b":2}}', '{"a":{"b":3}}')
      expect(result.conflicts).to eq([{
                                       path: "/a/b", base: 1, ours: 2, theirs: 3,
                                       reason: :value
                                     }])
    end

    it "reports a root value conflict at the empty pointer" do
      result = merge("1", "2", "3", format: :json)
      expect(result.conflicts).to eq([{
                                       path: "", base: 1, ours: 2, theirs: 3,
                                       reason: :value
                                     }])
      expect(result.merged).to eq("2")
    end

    it "escapes RFC 6901 pointer tokens in conflict paths" do
      result = merge('{"a/b":1,"m~n":2}', '{"a/b":9,"m~n":3}', '{"a/b":8,"m~n":4}')
      expect(result.clean?).to be(false)
      expect(result.conflicts.map { |conflict| conflict[:path] })
        .to eq(["/a~1b", "/m~0n"])
    end

    it "reports an add_add conflict for a key added on both sides" do
      result = merge("{}", '{"x":1}', '{"x":2}')
      expect(result.merged).to eq('{"x":1}')
      expect(result.conflicts).to eq([{
                                       path: "/x", base: nil, ours: 1, theirs: 2,
                                       reason: :add_add
                                     }])
    end

    it "reports a modify_delete conflict when theirs deletes the key" do
      result = merge('{"a":1}', '{"a":2}', "{}")
      expect(result.merged).to eq('{"a":2}')
      expect(result.conflicts).to eq([{
                                       path: "/a", base: 1, ours: 2, theirs: nil,
                                       reason: :modify_delete
                                     }])
    end

    it "reports a modify_delete conflict when ours deletes the key" do
      result = merge('{"a":1}', "{}", '{"a":2}')
      expect(result.merged).to eq("{}")
      expect(result.conflicts).to eq([{
                                       path: "/a", base: 1, ours: nil, theirs: 2,
                                       reason: :modify_delete
                                     }])
    end

    it "reports a sequence_overlap conflict at the sequence pointer" do
      result = merge("[1,2]", "[1,9,2]", "[1,8,2]")
      expect(result.merged).to eq("[1,9,2]")
      expect(result.conflicts).to eq([{
                                       path: "", base: [], ours: [9], theirs: [8],
                                       reason: :sequence_overlap
                                     }])
    end

    it "keeps ours at conflicts and applies every non-conflicting theirs change" do
      result = merge('{"a":1,"b":2,"c":3}',
                     '{"a":10,"b":2,"c":3}',
                     '{"a":20,"b":20,"c":30}')
      expect(result.merged).to eq('{"a":10,"b":20,"c":30}')
      expect(result.conflicts.map { |conflict| conflict[:path] }).to eq(["/a"])
    end

    it "sorts conflicts by ascending RFC 6901 pointer" do
      base = '{"z":1,"a":1,"m":1}'
      ours = '{"z":2,"a":2,"m":2}'
      theirs = '{"z":3,"a":3,"m":3}'
      result = merge(base, ours, theirs)
      expect(result.conflicts.map { |conflict| conflict[:path] })
        .to eq(["/a", "/m", "/z"])
    end

    it "normalizes YAML conflict values to the JSON-shaped form" do
      symbols = merge_yaml("x: :one\n", "x: :two\n", "x: :three\n")
      expect(symbols.conflicts.first).to eq({
                                              path: "/x", base: "one", ours: "two",
                                              theirs: "three", reason: :value
                                            })
      dates = merge_yaml("a: 2020-01-01\n", "a: 2020-01-02\n", "a: 2020-01-03\n")
      expect(dates.conflicts.first).to eq({
                                            path: "/a", base: "2020-01-01",
                                            ours: "2020-01-02", theirs: "2020-01-03",
                                            reason: :value
                                          })
      keys = merge_yaml("1: a\n", "1: b\n", "1: c\n")
      expect(keys.conflicts.first).to eq({
                                           path: "/1", base: "a", ours: "b",
                                           theirs: "c", reason: :value
                                         })
    end
  end

  describe "sequence merge" do
    it "composes edits at disjoint positions" do
      result = merge("[1,2,3]", "[1,9,3]", "[1,2,8]")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("[1,9,8]")
    end

    it "composes insertions at disjoint positions" do
      result = merge("[1,2,3]", "[0,1,2,3]", "[1,2,3,4]")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("[0,1,2,3,4]")
    end

    it "accepts an identical insertion on both sides" do
      result = merge("[1,2]", "[1,2,3]", "[1,2,3]")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("[1,2,3]")
    end

    it "conflicts on differing insertions at the same position" do
      result = merge("[1,2]", "[1,2,3]", "[1,2,4]")
      expect(result.clean?).to be(false)
      expect(result.merged).to eq("[1,2,3]")
      expect(result.conflicts).to eq([{
                                       path: "", base: [], ours: [3], theirs: [4],
                                       reason: :sequence_overlap
                                     }])
    end

    it "composes an insertion at the boundary of a replaced range" do
      result = merge("[1,2,3]", "[1,9,3]", "[1,5,2,3]")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("[1,5,9,3]")
    end

    it "conflicts on an insertion strictly inside a replaced range" do
      result = merge("[1,2,3,4]", "[1,9,4]", "[1,2,5,3,4]")
      expect(result.clean?).to be(false)
      expect(result.conflicts).to eq([{
                                       path: "", base: [2, 3], ours: [9],
                                       theirs: [2, 5, 3],
                                       reason: :sequence_overlap
                                     }])
      expect(result.merged).to eq("[1,9,4]")
    end

    it "accepts disjoint deletions from both sides" do
      result = merge("[1,2,3,4]", "[2,3,4]", "[1,2,3]")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("[2,3]")
    end

    it "accepts an identical deletion from both sides" do
      result = merge("[1,2,3]", "[1,3]", "[1,3]")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("[1,3]")
    end

    it "recurses element-wise for same-length overlapping regions" do
      base = '[{"id":1,"x":0,"y":0}]'
      ours = '[{"id":1,"x":1,"y":0}]'
      theirs = '[{"id":1,"x":0,"y":1}]'
      result = merge(base, ours, theirs)
      expect(result.clean?).to be(true)
      expect(result.merged).to eq('[{"id":1,"x":1,"y":1}]')
    end

    it "reports element-wise conflicts at the element field pointer" do
      base = '[{"id":1,"x":0,"y":0}]'
      ours = '[{"id":1,"x":1,"y":0}]'
      theirs = '[{"id":1,"x":2,"y":1}]'
      result = merge(base, ours, theirs)
      expect(result.merged).to eq('[{"id":1,"x":1,"y":1}]')
      expect(result.conflicts).to eq([{
                                       path: "/0/x", base: 0, ours: 1, theirs: 2,
                                       reason: :value
                                     }])
    end

    it "applies a deletion and an edit at disjoint positions" do
      result = merge("[1,2,3]", "[1,3]", "[1,2,4]")
      expect(result.clean?).to be(true)
      expect(result.merged).to eq("[1,4]")
    end

    it "merges whole arrays past the cell budget element-wise when lengths match" do
      base = (0...2001).to_a
      ours = base.dup
      ours[0] = 9
      theirs = base.dup
      theirs[2000] = 8
      result = merge(Canon::JsonParsing.generate(base),
                     Canon::JsonParsing.generate(ours),
                     Canon::JsonParsing.generate(theirs))
      expect(result.clean?).to be(true)
      expect(Canon::JsonParsing.parse(result.merged)[0]).to eq(9)
      expect(Canon::JsonParsing.parse(result.merged)[2000]).to eq(8)
    end

    it "conflicts on whole arrays past the cell budget when lengths differ" do
      base = (0...2000).to_a
      ours = base + [1]
      theirs = base + [2]
      result = merge(Canon::JsonParsing.generate(base),
                     Canon::JsonParsing.generate(ours),
                     Canon::JsonParsing.generate(theirs))
      expect(result.clean?).to be(false)
      expect(result.conflicts.first[:reason]).to eq(:sequence_overlap)
      expect(result.conflicts.first[:base]).to eq(base)
    end

    it "falls back to one whole-array hunk past the cell budget" do
      base = (0..2000).to_a
      side = base.map { |value| value + 10_000 }
      hunks = described_class.side_hunks(base, side, :json)
      expect(hunks.length).to eq(1)
      expect([hunks[0].start, hunks[0].stop]).to eq([0, base.length])
      expect(hunks[0].items).to eq(side)
      expect(described_class::ARRAY_MERGE_CELL_BUDGET).to eq(4_000_000)
    end
  end

  describe "property invariants" do
    samples = {
      json: [
        '{"a":1,"b":[1,2,3]}',
        '{"nested":{"x":1,"y":"text"},"flag":true,"empty":null}',
        '[{"id":1,"v":"a"},{"id":2,"v":"b"}]',
        '{"a/b":{"m~n":[1,2]}}',
        "[]",
        "{}",
      ],
      yaml: [
        "a: 1\nb: [1, 2, 3]\n",
        "nested:\n  x: 1\n  y: text\nflag: true\n",
        "list:\n  - one\n  - two\n",
      ],
    }

    samples.each do |fmt, docs|
      docs.each_with_index do |doc, index|
        it "#{fmt} sample #{index}: merge(base, x, x) == canonical(x)" do
          canonical = if fmt == :json
                        json_canonical(doc)
                      else
                        Canon::format_yaml(doc)
                      end
          result = described_class.merge(docs.first, doc, doc,
                                         format: fmt, native: false)
          expect(result.clean?).to be(true)
          expect(result.merged).to eq(canonical)
        end

        it "#{fmt} sample #{index}: merge(base, base, theirs) == canonical(theirs)" do
          canonical = if fmt == :json
                        json_canonical(doc)
                      else
                        Canon::format_yaml(doc)
                      end
          result = described_class.merge(docs.first, docs.first, doc,
                                         format: fmt, native: false)
          expect(result.clean?).to be(true)
          expect(result.merged).to eq(canonical)
        end
      end
    end

    it "composes disjoint edits across a clean merge (JSON)" do
      keys = (0..9).map { |index| "k#{index}" }
      base = keys.to_h { |key| [key, 0] }
      ours = base.dup
      theirs = base.dup
      composed = base.dup
      keys.each_with_index do |key, index|
        ours[key] = index + 1 if index.even?
        theirs[key] = index + 1 if index.odd?
        composed[key] = index + 1
      end
      result = merge(Canon::JsonParsing.generate(base),
                     Canon::JsonParsing.generate(ours),
                     Canon::JsonParsing.generate(theirs))
      expect(result.clean?).to be(true)
      expect(result.merged).to eq(Canon::Json::JCS.canonicalize(composed))
    end

    it "composes disjoint edits across a clean merge (YAML)" do
      keys = (0..9).map { |index| "k#{index}" }
      base = keys.to_h { |key| [key, 0] }
      ours = base.dup
      theirs = base.dup
      composed = base.dup
      keys.each_with_index do |key, index|
        ours[key] = index + 1 if index.even?
        theirs[key] = index + 1 if index.odd?
        composed[key] = index + 1
      end
      result = merge(Canon::YamlParsing.dump(base),
                     Canon::YamlParsing.dump(ours),
                     Canon::YamlParsing.dump(theirs), format: :yaml)
      expect(result.clean?).to be(true)
      expect(result.merged).to eq(Canon::Patch.render(composed, :yaml))
    end

    symmetry_cases = [
      [:json, '{"a":1}', '{"a":2}', '{"a":3}'],
      [:json, "{}", '{"x":1}', '{"x":2}'],
      [:json, '{"a":1}', '{"a":2}', "{}"],
      [:json, "[1,2]", "[1,9,2]", "[1,8,2]"],
      [:json, '{"a":{"b":1,"c":2}}', '{"a":{"b":3,"c":2}}', '{"a":{"b":4,"c":5}}'],
      [:yaml, "a: 1\n", "a: 2\n", "a: 3\n"],
    ]

    symmetry_cases.each do |fmt, base, ours, theirs|
      it "conflict detection is symmetric for #{fmt} #{ours} vs #{theirs}" do
        forward = described_class.merge(base, ours, theirs, format: fmt, native: false)
        swap = described_class.merge(base, theirs, ours, format: fmt, native: false)
        expect(forward.clean?).to eq(swap.clean?)
        expect(forward.conflicts.map { |c| c.except(:ours, :theirs) })
          .to eq(swap.conflicts.map { |c| c.except(:ours, :theirs) })
        forward.conflicts.zip(swap.conflicts).each do |left, right|
          expect(left[:ours]).to eq(right[:theirs])
          expect(left[:theirs]).to eq(right[:ours])
        end
      end
    end
  end

  describe "result and conflict styles" do
    it "exposes the structured report in the native shape" do
      result = merge('{"a":1}', '{"a":2}', '{"a":3}')
      expect(result.report).to eq(
        merged: '{"a":2}',
        clean: false,
        conflicts: [{ path: "/a", base: 1, ours: 2, theirs: 3, reason: :value }],
      )
    end

    it "renders the canonical merged document for the report style" do
      result = merge('{"a":1}', '{"a":2}', '{"a":3}', conflict_style: :report)
      expect(result.render).to eq(result.merged)
      expect(result.render).to eq('{"a":2}')
    end

    it "renders conflict markers with the merged document and per-conflict blocks" do
      result = merge('{"a":1,"b":2}', '{"a":2,"b":2}', '{"a":3,"b":2}',
                     conflict_style: :markers)
      expect(result.render).to eq(<<~MARKERS)
        {"a":2,"b":2}
        <<<<<<< ours "/a" (value)
        2
        ||||||| base
        1
        =======
        3
        >>>>>>> theirs
      MARKERS
    end

    it "renders markers identically to the merged document when clean" do
      result = merge('{"a":1}', '{"a":1,"b":2}', '{"a":1}')
      expect(result.render(:markers)).to eq('{"a":1,"b":2}')
    end

    it "omits the base section for add_add conflicts in markers" do
      result = merge("{}", '{"x":1}', '{"x":2}')
      expect(result.markers).to eq(<<~MARKERS)
        {"x":1}
        <<<<<<< ours "/x" (add_add)
        1
        ||||||| base
        =======
        2
        >>>>>>> theirs
      MARKERS
    end

    it "omits the deleted side for modify_delete conflicts in markers" do
      result = merge('{"a":1}', '{"a":2}', "{}")
      expect(result.markers).to eq(<<~MARKERS)
        {"a":2}
        <<<<<<< ours "/a" (modify_delete)
        2
        ||||||| base
        1
        =======
        >>>>>>> theirs
      MARKERS
    end

    it "renders YAML conflict values through the canonical YAML value form" do
      result = merge_yaml("a:\n  x: 1\n", "a:\n  x: 2\n", "a:\n  x: 3\n")
      expect(result.markers).to eq(<<~MARKERS)
        ---
        a:
          x: 2
        <<<<<<< ours "/a/x" (value)
        2
        ||||||| base
        1
        =======
        3
        >>>>>>> theirs
      MARKERS
    end

    it "renders the label for a root pointer as the empty pointer" do
      result = merge("1", "2", "3", format: :json)
      expect(result.markers).to include("<<<<<<< ours \"\" (value)\n")
    end

    it "honors a custom marker size" do
      result = merge('{"a":1}', '{"a":2}', '{"a":3}')
      expect(result.markers(marker_size: 5))
        .to include("<<<<< ours \"/a\" (value)\n")
        .and include("=====\n")
        .and include(">>>>> theirs\n")
    end

    it "renders the JSON report for the json style" do
      result = merge('{"a":1,"b":2}', '{"a":2,"b":2}', '{"a":3,"b":2}',
                     conflict_style: :json)
      parsed = Canon::JsonParsing.parse(result.render)
      expect(parsed).to eq(
        "merged" => '{"a":2,"b":2}',
        "clean" => false,
        "conflicts" => [{
          "path" => "/a", "base" => 1, "ours" => 2, "theirs" => 3,
          "reason" => "value"
        }],
      )
    end

    it "reports a clean JSON merge without conflicts" do
      result = merge('{"a":1}', '{"a":1,"b":2}', '{"a":1}', conflict_style: :json)
      parsed = Canon::JsonParsing.parse(result.render)
      expect(parsed).to eq(
        "merged" => '{"a":1,"b":2}',
        "clean" => true,
        "conflicts" => [],
      )
    end

    it "lets render override the requested conflict style" do
      result = merge('{"a":1}', '{"a":2}', '{"a":3}', conflict_style: :markers)
      expect(result.render(:report)).to eq('{"a":2}')
      expect(result.render(:markers)).to include("<<<<<<< ours")
    end

    it "returns the plain merged document from markers when clean" do
      result = merge("a: 1\n", "a: 1\nb: 2\n", "a: 1\n", format: :yaml)
      expect(result.markers).to eq("---\na: 1\nb: 2\n")
    end
  end

  describe "errors and refusals" do
    it "requires String inputs for XML and HTML merges" do
      expect do
        described_class.merge({}, {}, {}, format: :xml, native: false)
      end.to raise_error(Canon::Error, /must be Strings/)
    end

    it "refuses unknown formats" do
      expect do
        described_class.merge('{"a":1}', '{"a":2}', '{"a":3}', format: :string, native: false)
      end.to raise_error(Canon::Error, /Unsupported merge format: string/)
    end

    it "raises Canon::Error for malformed JSON" do
      expect do
        described_class.merge("{", "{}", "{}", format: :json, native: false)
      end.to raise_error(Canon::Error)
    end

    it "raises when the format cannot be detected" do
      expect do
        described_class.merge("plain", "text", "here", native: false)
      end.to raise_error(Canon::Error, /Cannot detect merge format/)
    end

    it "raises Canon::PatchUnrepresentableError for colliding YAML key spellings" do
      expect do
        merge_yaml("a: 1\n:a: 2\n", "a: 9\n:a: 2\n", "a: 1\n:a: 9\n")
      end.to raise_error(Canon::PatchUnrepresentableError, /pointer spelling/)
    end

    it "rejects an unsupported conflict style" do
      expect do
        described_class.merge('{"a":1}', '{"a":1}', '{"a":1}',
                              conflict_style: :yaml, native: false)
      end.to raise_error(Canon::Error, /Unsupported conflict style/)
    end

    it "rejects an unsupported native option" do
      expect do
        described_class.merge('{"a":1}', '{"a":1}', '{"a":1}', native: :nope)
      end.to raise_error(Canon::Error, /Unsupported native option/)
    end

    it "raises an invalid marker size error" do
      result = merge('{"a":1}', '{"a":2}', '{"a":3}')
      expect { result.markers(marker_size: 0) }
        .to raise_error(Canon::Error, /Invalid conflict marker size/)
    end
  end

  describe "top-level Canon.merge shorthand" do
    it "delegates to Canon::Merge.merge" do
      result = Canon.merge('{"a":1,"b":2}', '{"a":9,"b":2}', '{"a":1,"b":8}')
      expect(result).to be_a(described_class::Result)
      expect(result.merged).to eq('{"a":9,"b":8}')
      expect(result.clean?).to be(true)
    end
  end

  describe "merge corpus" do
    Dir.glob(File.join(MergeSpecFixtures::CORPUS_ROOT, "*")).each do |dir|
      it "matches the expected result for #{File.basename(dir)}" do
        expected = Canon::JsonParsing.parse(
          File.read(File.join(dir, "expected.json")),
        )
        ext = expected["format"]
        base = File.read(File.join(dir, "base.#{ext}"))
        ours = File.read(File.join(dir, "ours.#{ext}"))
        theirs = File.read(File.join(dir, "theirs.#{ext}"))
        result = described_class.merge(base, ours, theirs,
                                       format: ext.to_sym, native: false)
        expect(result.clean?).to eq(expected["clean"])
        expect(result.merged).to eq(expected["merged"])
        expect(
          result.conflicts.map do |conflict|
            conflict.transform_keys(&:to_s)
              .merge("reason" => conflict[:reason].to_s)
          end,
        ).to eq(expected["conflicts"])
      end
    end

    it "covers clean and conflicted JSON, YAML, XML and HTML fixtures" do
      names = Dir.glob(File.join(MergeSpecFixtures::CORPUS_ROOT, "*"))
        .map { |dir| File.basename(dir) }
      expect(names).to include(
        "json-clean-disjoint",
        "json-clean-reformat-key-reorder",
        "json-conflict-value",
        "json-conflict-add-add",
        "json-conflict-modify-delete",
        "json-conflict-sequence-overlap",
        "json-clean-sequence-elementwise",
        "yaml-clean-disjoint-reorder",
        "yaml-conflict-value",
        "xml-clean-disjoint",
        "xml-clean-reformat-attr-order",
        "xml-clean-identity-move",
        "xml-conflict-value",
        "xml-conflict-add-add",
        "xml-conflict-modify-delete",
        "xml-conflict-sequence-overlap",
        "html-clean-disjoint",
        "html-conflict-value",
      )
    end
  end

  describe "native vs pure-Ruby differential parity" do
    before do
      skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?
    end

    parity_cases = [
      [:json, '{"a":1,"b":{"c":2,"d":3}}', '{"a":1,"b":{"c":9,"d":3}}',
       '{"a":1,"b":{"c":2,"d":4}}'],
      [:json, '{"a":1}', '{"a":2}', '{"a":3}'],
      [:json, "{}", '{"x":1}', '{"x":2}'],
      [:json, '{"a":1}', '{"a":2}', "{}"],
      [:json, '{"a":1}', "{}", '{"a":2}'],
      [:json, "[1,2]", "[1,9,2]", "[1,8,2]"],
      [:json, "[1,2]", "[1,2,3]", "[1,2,4]"],
      [:json, "[1,2,3,4]", "[2,3,4]", "[1,2,3]"],
      [:json, '[{"id":1,"x":0,"y":0}]', '[{"id":1,"x":1,"y":0}]',
       '[{"id":1,"x":0,"y":1}]'],
      [:json, '[{"id":1,"x":0,"y":0}]', '[{"id":1,"x":1,"y":0}]',
       '[{"id":1,"x":2,"y":1}]'],
      [:json, '{"a/b":1,"m~n":2}', '{"a/b":9,"m~n":2}', '{"a/b":1,"m~n":8}'],
      [:json, "1", "2", "3"],
      [:json, '{"a":1,"b":2,"c":3}', '{"a":10,"b":2,"c":3}',
       '{"a":20,"b":20,"c":30}'],
      [:yaml, "a: 1\nb:\n  c: 2\n  d: 3\n", "a: 10\nb:\n  c: 20\n  d: 3\n",
       "a: 1\nb:\n  c: 2\n  d: 30\n"],
      [:yaml, "a: 1\n", "a: 2\n", "a: 3\n"],
      [:yaml, "s: :one\n", "s: :two\n", "s: :three\n"],
      [:yaml, "a: 2020-01-01\n", "a: 2020-01-02\n", "a: 2020-01-03\n"],
      [:yaml, "1: a\n", "1: b\n", "1: c\n"],
      [:yaml, "list: [1, 2]\n", "list: [1, 9, 2]\n", "list: [1, 8, 2]\n"],
      [:yaml, "a:\n  x: 1\n", "a:\n  x: 2\n", "a:\n  x: 3\n"],
    ]

    parity_cases.each_with_index do |(format, base, ours, theirs), index|
      it "matches the native engine for case #{index}" do
        native = described_class.merge(base, ours, theirs,
                                       format: format, native: true)
        ruby = described_class.merge(base, ours, theirs,
                                     format: format, native: false)
        auto = described_class.merge(base, ours, theirs, format: format)
        expect(native.report).to eq(ruby.report)
        expect(auto.report).to eq(ruby.report)
      end
    end

    it "merges XML and HTML in the native lane (or falls back to pure)" do
      base = '<doc><a x="1">old</a></doc>'
      ours = '<doc><a x="2">old</a></doc>'
      theirs = '<doc><a x="3">old</a></doc>'
      ruby = described_class.merge(base, ours, theirs,
                                   format: :xml, native: false)
      native = described_class.merge(base, ours, theirs,
                                     format: :xml, native: true)
      auto = described_class.merge(base, ours, theirs, format: :xml)
      expect(native.report).to eq(ruby.report)
      expect(auto.report).to eq(ruby.report)

      html_base = '<div><p id="a">one</p><p id="b">two</p></div>'
      html_ours = '<div><p id="a" class="lead">one</p><p id="b">two</p></div>'
      html_theirs = '<div><p id="a">one</p><p id="b">TWO</p></div>'
      html_ruby = described_class.merge(html_base, html_ours, html_theirs,
                                        format: :html, native: false)
      html_native = described_class.merge(html_base, html_ours, html_theirs,
                                          format: :html, native: true)
      expect(html_native.report).to eq(html_ruby.report)
    end

    it "merges TOML through the native automatic lane" do
      base = "a = 1\nb = 2\n"
      ours = "a = 9\nb = 2\n"
      theirs = "a = 1\nb = 8\n"
      auto = described_class.merge(base, ours, theirs, format: :toml)
      expect(auto.merged).to eq("a = 9\nb = 8\n")
      expect(auto.clean?).to be(true)
      forced = described_class.merge(base, ours, theirs, format: :toml,
                                                         native: true)
      expect(forced.report).to eq(auto.report)
    end

    it "matches the pure TOML lane when the TOML engine gem is available" do
      skip "pure-Ruby TOML engine not available" unless Canon::Toml.available?

      toml_parity_cases = [
        ["a = 1\nb = 2\n", "a = 9\nb = 2\n", "a = 1\nb = 8\n"],
        ["a = 1\n", "a = 2\n", "a = 3\n"],
        ["", "x = 1\n", "x = 2\n"],
        ["a = [1, 2]\n", "a = [1, 9, 2]\n", "a = [1, 8, 2]\n"],
        ["a = [1, 2]\n", "a = [1, 2, 3]\n", "a = [1, 2, 4]\n"],
        ["[t]\nx = 1\ny = 2\n", "[t]\nx = 9\ny = 2\n", "[t]\nx = 1\ny = 8\n"],
        ["t = 1979-05-27\n", "t = 1980-01-01\n", "t = 1979-05-27\n"],
        ["t = 1979-05-27\n", "t = 1980-01-01\n", "t = 1981-01-01\n"],
        ["a = {x = 1, y = 2}\n", "a = {x = 9, y = 2}\n",
         "a = {x = 1, y = 8}\n"],
      ]
      toml_parity_cases.each do |base, ours, theirs|
        native = described_class.merge(base, ours, theirs,
                                       format: :toml, native: true)
        ruby = described_class.merge(base, ours, theirs,
                                     format: :toml, native: false)
        auto = described_class.merge(base, ours, theirs, format: :toml)
        expect(native.report).to eq(ruby.report)
        expect(auto.report).to eq(ruby.report)
      end
    end
  end
end
