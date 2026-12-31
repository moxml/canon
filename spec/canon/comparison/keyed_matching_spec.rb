# frozen_string_literal: true

require "spec_helper"
require "canon/cli"
require "stringio"
require "tmpdir"

RSpec.describe "Identity-keyed matching (match_by)" do
  def fixture(name)
    File.read(File.join(__dir__, "../../fixtures/keyed", name))
  end

  def diff_tuples(result)
    result.differences.map do |diff|
      [diff.dimension, diff.path, diff.reason]
    end
  end

  describe Canon::Comparison::MatchOptions::MatchBy do
    describe ".parse" do
      it "parses XML/HTML attribute specs" do
        spec = described_class.parse(:xml, "@id")
        expect(spec.kind).to eq(:attribute)
        expect(spec.name).to eq("id")
        expect(spec.prefix).to be_nil
        expect(spec.display).to eq("id")
        expect(spec.attribute?).to be(true)
        expect(spec.unordered).to be(false)

        expect(described_class.parse(:xml, "id").display).to eq("id")

        qualified = described_class.parse(:xml, "@xml:id")
        expect(qualified.prefix).to eq("xml")
        expect(qualified.name).to eq("id")
        expect(qualified.display).to eq("xml:id")

        expect(described_class.parse(:html, "key").display).to eq("key")
        expect(described_class.parse(:html, "@name").display).to eq("name")
      end

      it "parses JSON/YAML field-path specs" do
        expect(described_class.parse(:json, "id").segments).to eq(["id"])
        k8s = described_class.parse(:yaml, "metadata.name")
        expect(k8s.kind).to eq(:key)
        expect(k8s.segments).to eq(%w[metadata name])
        expect(k8s.display).to eq("metadata.name")
        expect(k8s.key?).to be(true)
      end

      it "accepts the hash forms including unordered" do
        expect(described_class.parse(:xml, attribute: "@id").display).to eq("id")
        expect(described_class.parse(:json, key: "metadata.name").display)
          .to eq("metadata.name")
        expect(described_class.parse(:xml, "attribute" => "id").name).to eq("id")

        unordered = described_class.parse(
          :json, key: "id", unordered: true
        )
        expect(unordered.unordered).to be(true)
      end

      it "treats nil as unset" do
        expect(described_class.parse(:xml, nil)).to be_nil
      end

      it "rejects invalid XML/HTML specs" do
        ["", "   ", "@", "@@id", "a b", "id/name", "1abc", "{urn:x}id"].each do |raw|
          expect do
            described_class.parse(:xml, raw)
          end.to raise_error(Canon::Error, /Invalid match_by/)
        end

        [123, [], { key: "id" }, { attribute: 5 },
         { attribute: "id", bogus: true },
         { attribute: "id", unordered: "yes" }].each do |value|
          expect do
            described_class.parse(:xml, value)
          end.to raise_error(Canon::Error, /Invalid match_by/)
        end
      end

      it "rejects invalid JSON/YAML specs" do
        ["", "  ", "@", "a..b", ".a", "a.", "a b", "a[0]", "a.b[1]"].each do |raw|
          expect do
            described_class.parse(:json, raw)
          end.to raise_error(Canon::Error, /Invalid match_by/)
        end

        [5, [], { attribute: "id" }, { key: 5 },
         { key: "id", extra: 1 },
         { key: "id", unordered: 1 }].each do |value|
          expect do
            described_class.parse(:yaml, value)
          end.to raise_error(Canon::Error, /Invalid match_by/)
        end
      end
    end

    describe "MatchOptions resolver integration" do
      it "resolves match_by from match: and top-level options" do
        xml = Canon::Comparison::MatchOptions::Xml.resolve(
          format: :xml, match: { match_by: "@id" },
        )
        expect(xml[:match_by]).to eq("@id")

        json = Canon::Comparison::MatchOptions::Json.resolve(
          format: :json, match_by: "metadata.name",
        )
        expect(json[:match_by]).to eq("metadata.name")

        yaml = Canon::Comparison::MatchOptions::Yaml.resolve(
          format: :yaml, match: { match_by: { key: "id", unordered: true } },
        )
        expect(yaml[:match_by]).to eq(key: "id", unordered: true)
      end

      it "leaves the default option set untouched" do
        expect(Canon::Comparison::MatchOptions::Xml.resolve(format: :xml))
          .not_to have_key(:match_by)
        expect(Canon::Comparison::MatchOptions::Json.resolve(format: :json))
          .not_to have_key(:match_by)
      end

      it "raises Canon::Error for invalid values through the resolver" do
        expect do
          Canon::Comparison::MatchOptions::Json.resolve(
            format: :json, match: { match_by: "a..b" },
          )
        end.to raise_error(Canon::Error, /Invalid match_by/)

        expect do
          Canon::Comparison::MatchOptions::Xml.resolve(
            format: :xml, match_by: { key: "id" },
          )
        end.to raise_error(Canon::Error, /Invalid match_by/)
      end

      it "accepts match_by in a custom profile hash" do
        result = Canon::Comparison.equivalent?(
          fixture("json-items-expected.json"),
          fixture("json-items-inserted.json"),
          format: :json,
          profile: { match_by: "id" },
          verbose: true,
        )
        expect(result.differences.length).to eq(1)
        expect(result.differences.first[:path]).to eq("items[id=b]")
      end
    end
  end

  describe "XML keyed element children" do
    let(:expected) { fixture("xml-list-expected.xml") }
    let(:inserted) { fixture("xml-list-inserted.xml") }
    let(:reordered) { fixture("xml-list-reordered.xml") }

    it "produces one insert/missing diff for a mid-list insertion" do
      result = Canon::Comparison.equivalent?(
        expected, inserted, verbose: true, match_by: "@id"
      )
      expect(result).not_to be_equivalent
      expect(result.differences.length).to eq(1)

      diff = result.differences.first
      expect(diff.dimension).to eq(:element_structure)
      expect(diff.normative?).to be(true)
      expect(diff.path).to include("item[id=b]")
      expect(diff.reason).to include("item[id=b]")
      expect(Canon::Comparison.equivalent?(expected, inserted,
                                           match_by: "@id")).to be(false)
    end

    it "also accepts match_by inside match:" do
      result = Canon::Comparison.equivalent?(
        expected, inserted, verbose: true, match: { match_by: "@id" }
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first.path).to include("item[id=b]")
    end

    it "reports a reorder as a move diff" do
      result = Canon::Comparison.equivalent?(
        expected, reordered, verbose: true, match_by: "@id"
      )
      expect(result.differences.length).to eq(1)

      diff = result.differences.first
      expect(diff.dimension).to eq(:element_position)
      expect(diff.normative?).to be(true)
      expect(diff.path).to include("item[id=a]")
      expect(diff.reason).to match(/moved from position \d+ to \d+/)
    end

    it "treats an unordered keyed collection as a set" do
      expect(Canon::Comparison.equivalent?(
               expected, reordered,
               match_by: { attribute: "@id", unordered: true }
             )).to be(true)

      expect(Canon::Comparison.equivalent?(
               expected, reordered,
               match_by: "@id", match: { element_position: :ignore }
             )).to be(true)
    end

    it "uses the key attribute spelling in paths (xml:id, @name)" do
      xml_a = '<r><s xml:id="a">one</s><s xml:id="c">three</s></r>'
      xml_b = '<r><s xml:id="a">one</s><s xml:id="b">two</s>' \
              '<s xml:id="c">three</s></r>'
      ["@xml:id", "xml:id"].each do |spec|
        result = Canon::Comparison.equivalent?(
          xml_a, xml_b, verbose: true, match_by: spec
        )
        expect(result.differences.length).to eq(1)
        expect(result.differences.first.path).to include("s[xml:id=b]")
      end

      rows_a = '<t><row name="a">1</row><row name="c">3</row></t>'
      rows_b = '<t><row name="a">1</row><row name="b">2</row>' \
               '<row name="c">3</row></t>'
      row_result = Canon::Comparison.equivalent?(
        rows_a, rows_b, verbose: true, match_by: "@name"
      )
      expect(row_result.differences.length).to eq(1)
      expect(row_result.differences.first.path).to include("row[name=b]")
    end

    it "identifies a changed keyed element by key in the diff path" do
      a = '<root><item id="a">Alpha</item></root>'
      b = '<root><item id="a">Alpha2</item></root>'
      result = Canon::Comparison.equivalent?(
        a, b, verbose: true, match_by: "@id"
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first.dimension).to eq(:text_content)
      expect(result.differences.first.path).to include("item[id=a]")
    end

    it "aligns nested keyed lists recursively with keyed paths" do
      a = '<root><section id="s1"><item id="a">A</item></section>' \
          '<section id="s2"><item id="b">B</item></section></root>'
      b = '<root><section id="s1"><item id="a">A</item></section>' \
          '<section id="s2"><item id="b">B</item>' \
          '<item id="c">C</item></section></root>'
      result = Canon::Comparison.equivalent?(
        a, b, verbose: true, match_by: "@id"
      )
      expect(result.differences.length).to eq(1)
      path = result.differences.first.path
      expect(path).to include("section[id=s2]")
      expect(path).to include("item[id=c]")
    end

    it "aligns keyed elements around unkeyed children" do
      a = '<root><item id="a">Alpha</item><note>keep</note>' \
          '<item id="c">Gamma</item></root>'
      b = '<root><item id="a">Alpha</item><item id="b">Beta</item>' \
          '<note>keep</note><item id="c">Gamma</item></root>'
      result = Canon::Comparison.equivalent?(
        a, b, verbose: true, match_by: "@id"
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first.path).to include("item[id=b]")
    end

    it "leaves unkeyed fallback behavior unchanged" do
      a = "<root><item>Alpha</item><item>Gamma</item></root>"
      b = "<root><item>Alpha</item><item>Beta</item>" \
          "<item>Gamma</item></root>"

      without = Canon::Comparison.equivalent?(a, b, verbose: true)
      with = Canon::Comparison.equivalent?(
        a, b, verbose: true, match_by: "@id"
      )
      expect(diff_tuples(with)).to eq(diff_tuples(without))
      expect(with.differences.length).to be > 1
    end
  end

  describe "HTML keyed element children" do
    it "aligns by id and reports insertions" do
      a = '<ul><li id="a">A</li><li id="c">C</li></ul>'
      b = '<ul><li id="a">A</li><li id="b">B</li><li id="c">C</li></ul>'
      result = Canon::Comparison.equivalent?(
        a, b, format: :html, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first.path).to include("li[id=b]")
    end

    it "honors element_position for keyed HTML moves" do
      a = '<ul><li id="a">A</li><li id="b">B</li></ul>'
      b = '<ul><li id="b">B</li><li id="a">A</li></ul>'
      expect(Canon::Comparison.equivalent?(
               a, b, format: :html, match_by: "id"
             )).to be(true)

      result = Canon::Comparison.equivalent?(
        a, b, format: :html, verbose: true, match_by: "id",
              match: { element_position: :strict }
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first.dimension).to eq(:element_position)
    end
  end

  describe "JSON keyed array items" do
    let(:expected) { fixture("json-items-expected.json") }
    let(:inserted) { fixture("json-items-inserted.json") }
    let(:reordered) { fixture("json-items-reordered.json") }

    it "produces one insert diff for a mid-list insertion" do
      result = Canon::Comparison.equivalent?(
        expected, inserted, format: :json, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(1)

      diff = result.differences.first
      expect(diff[:path]).to eq("items[id=b]")
      expect(diff[:diff_code]).to eq(Canon::Comparison::MISSING_NODE)
      expect(diff[:value1]).to be_nil
      expect(diff[:value2]).to eq("id" => "b", "name" => "Beta")
    end

    it "reports a reorder as a move diff" do
      result = Canon::Comparison.equivalent?(
        expected, reordered, format: :json, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(1)

      diff = result.differences.first
      expect(diff[:path]).to eq("items[id=a]")
      expect(diff[:diff_code]).to eq(Canon::Comparison::MOVED_NODE)
      expect(diff[:moved_from]).to eq(0)
      expect(diff[:moved_to]).to eq(1)
      expect(diff[:value1]).to eq(diff[:value2])
    end

    it "treats an unordered keyed collection as a set" do
      expect(Canon::Comparison.equivalent?(
               expected, reordered, format: :json,
                                    match_by: { key: "id", unordered: true }
             )).to be(true)
    end

    it "reports deletions and keyed field updates" do
      deleted = '{"items":[{"id":"a","name":"Alpha"}]}'
      result = Canon::Comparison.equivalent?(
        expected, deleted, format: :json, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first[:path]).to eq("items[id=c]")
      expect(result.differences.first[:value2]).to be_nil

      updated = '{"items":[{"id":"a","name":"Alpha2"},' \
                '{"id":"c","name":"Gamma"}]}'
      update = Canon::Comparison.equivalent?(
        expected, updated, format: :json, verbose: true, match_by: "id"
      )
      expect(update.differences.length).to eq(1)
      expect(update.differences.first[:path]).to eq("items[id=a].name")
      expect(update.differences.first[:value1]).to eq("Alpha")
      expect(update.differences.first[:value2]).to eq("Alpha2")
    end

    it "does not collide integer and string identity keys" do
      a = '{"items":[{"id":1,"v":1},{"id":2,"v":2}]}'
      b = '{"items":[{"id":"1","v":1},{"id":2,"v":2}]}'
      result = Canon::Comparison.equivalent?(
        a, b, format: :json, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(2)
      expect(result.differences.map { |diff| diff[:diff_code] }).to all(
        eq(Canon::Comparison::MISSING_NODE),
      )
    end

    it "aligns unkeyed array items by canonical equality" do
      a = '{"tags":["a","b"]}'
      inserted = '{"tags":["a","x","b"]}'
      result = Canon::Comparison.equivalent?(
        a, inserted, format: :json, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first[:path]).to eq("tags[1]")
      expect(result.differences.first[:value2]).to eq("x")
      expect(result.differences.first[:diff_code])
        .to eq(Canon::Comparison::MISSING_NODE)

      reordered = '{"tags":["b","a"]}'
      move = Canon::Comparison.equivalent?(
        a, reordered, format: :json, verbose: true, match_by: "id"
      )
      expect(move.differences.length).to eq(1)
      expect(move.differences.first[:diff_code])
        .to eq(Canon::Comparison::MOVED_NODE)
    end

    it "renders a move diff in the JSON/YAML by-object formatter" do
      result = Canon::Comparison.equivalent?(
        expected, reordered, format: :json, verbose: true, match_by: "id"
      )
      formatter = Canon::DiffFormatter.new(use_color: false, mode: :by_object)
      expect(formatter.format(result, :json))
        .to include("moved from position 0 to 1")
    end

    it "falls back to positional comparison for changed unkeyed scalars" do
      a = '{"vals":[1,2]}'
      b = '{"vals":[1,3]}'
      result = Canon::Comparison.equivalent?(
        a, b, format: :json, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first[:path]).to eq("vals[1]")
      expect(result.differences.first[:value1]).to eq(2)
      expect(result.differences.first[:value2]).to eq(3)
    end
  end

  describe "parsed Ruby Hash/Array inputs" do
    it "aligns keyed arrays of objects by identity key" do
      a = [{ "id" => "a", "v" => 1 }, { "id" => "c", "v" => 3 }]
      b = [{ "id" => "a", "v" => 1 }, { "id" => "b", "v" => 2 },
           { "id" => "c", "v" => 3 }]
      result = Canon::Comparison.equivalent?(
        a, b, verbose: true, match_by: "id"
      )
      expect(result).to be_a(Canon::Comparison::ComparisonResult)
      expect(result.differences.length).to eq(1)
      expect(result.differences.first[:path]).to eq("[id=b]")
      expect(result.differences.first[:diff_code])
        .to eq(Canon::Comparison::MISSING_NODE)
    end

    it "reports a parsed-array reorder as a move diff" do
      a = [{ "id" => "a" }, { "id" => "b" }]
      b = [{ "id" => "b" }, { "id" => "a" }]
      result = Canon::Comparison.equivalent?(
        a, b, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first[:diff_code])
        .to eq(Canon::Comparison::MOVED_NODE)
      expect(result.differences.first[:path]).to eq("[id=a]")
    end

    it "aligns keyed arrays nested in a parsed hash" do
      a = { "items" => [{ "id" => "a" }, { "id" => "c" }] }
      b = { "items" => [{ "id" => "a" }, { "id" => "b" },
                        { "id" => "c" }] }
      result = Canon::Comparison.equivalent?(
        a, b, verbose: true, match_by: "id"
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first[:path]).to eq("items[id=b]")
    end
  end

  describe "YAML Kubernetes-style lists" do
    let(:expected) { fixture("yaml-k8s-expected.yaml") }
    let(:inserted) { fixture("yaml-k8s-inserted.yaml") }
    let(:reordered) { fixture("yaml-k8s-reordered.yaml") }
    let(:match_by) { "metadata.name" }

    it "produces one insert diff for a mid-list insertion" do
      result = Canon::Comparison.equivalent?(
        expected, inserted, format: :yaml, verbose: true,
                            match_by: match_by
      )
      expect(result.differences.length).to eq(1)

      diff = result.differences.first
      expect(diff[:path]).to eq("items[metadata.name=beta]")
      expect(diff[:diff_code]).to eq(Canon::Comparison::MISSING_NODE)
      expect(diff[:value2]).to include(
        "metadata" => { "name" => "beta" },
      )
    end

    it "reports a reorder as a move diff" do
      result = Canon::Comparison.equivalent?(
        expected, reordered, format: :yaml, verbose: true,
                             match_by: match_by
      )
      expect(result.differences.length).to eq(1)

      diff = result.differences.first
      expect(diff[:path]).to eq("items[metadata.name=alpha]")
      expect(diff[:diff_code]).to eq(Canon::Comparison::MOVED_NODE)
      expect(diff[:moved_from]).to eq(0)
      expect(diff[:moved_to]).to eq(1)
    end

    it "treats an unordered keyed collection as a set" do
      expect(Canon::Comparison.equivalent?(
               expected, reordered, format: :yaml,
                                    match_by: { key: "metadata.name", unordered: true }
             )).to be(true)
    end

    it "identifies nested field updates by key" do
      a = "items:\n- metadata:\n    name: alpha\n  spec:\n    replicas: 1\n"
      b = "items:\n- metadata:\n    name: alpha\n  spec:\n    replicas: 2\n"
      result = Canon::Comparison.equivalent?(
        a, b, format: :yaml, verbose: true, match_by: match_by
      )
      expect(result.differences.length).to eq(1)
      expect(result.differences.first[:path])
        .to eq("items[metadata.name=alpha].spec.replicas")
      expect(result.differences.first[:value1]).to eq(1)
      expect(result.differences.first[:value2]).to eq(2)
    end
  end

  describe "semantic lane" do
    let(:a) { fixture("xml-list-expected.xml") }
    let(:b) { fixture("xml-list-inserted.xml") }

    it "passes match_by through the native matcher contract" do
      default = Canon::Comparison::MatchOptions::Xml.resolve(format: :xml)
      with_match_by = default.merge(match_by: "@id")

      expect(Canon::TreeDiff::NativeMatcher.eligible?(
               format: :xml, options: with_match_by, default_options: default,
             )).to be(true)
      expect(
        Canon::TreeDiff::NativeMatcher.native_options(with_match_by)["match_by"],
      ).to eq("id")

      unordered = default.merge(
        match_by: { attribute: "@id", unordered: true },
      )
      expect(Canon::TreeDiff::NativeMatcher.eligible?(
               format: :xml, options: unordered, default_options: default,
             )).to be(false)
    end

    it "rejects match_by in the pure-Ruby semantic matcher" do
      expect do
        Canon::Comparison.equivalent?(
          a, b, diff_algorithm: :semantic, match_by: "@id", native: false
        )
      end.to raise_error(Canon::Error, /pure-Ruby semantic matcher/)
    end

    it "rejects unordered keyed matching in the semantic lane" do
      expect do
        Canon::Comparison.equivalent?(
          fixture("json-items-expected.json"),
          fixture("json-items-inserted.json"),
          format: :json, diff_algorithm: :semantic,
          match_by: { key: "id", unordered: true }
        )
      end.to raise_error(Canon::Error, /pure-Ruby semantic matcher/)
    end

    it "serves match_by through the native engine when available" do
      skip "Canon::Native extension not available" unless Canon::Native.available?

      expect(Canon::Comparison.equivalent?(
               a, b, diff_algorithm: :semantic, match_by: "@id"
             )).to be(false)
      result = Canon::Comparison.equivalent?(
        a, b, verbose: true, diff_algorithm: :semantic, match_by: "@id"
      )
      expect(result).not_to be_equivalent
      expect(result.differences.map(&:dimension)).to include(:element_structure)
    end
  end

  describe "CLI --match-by" do
    def run_cli(args)
      old_stdout = $stdout
      old_stderr = $stderr
      $stdout = StringIO.new
      $stderr = StringIO.new
      status = 0
      begin
        Canon::Cli.start(args)
      rescue SystemExit => e
        status = e.status
      ensure
        stdout = $stdout.string
        stderr = $stderr.string
        $stdout = old_stdout
        $stderr = old_stderr
      end
      [stdout, stderr, status]
    end

    it "exposes --match-by on canon diff" do
      expect(Canon::Cli.commands["diff"].options).to have_key(:match_by)
    end

    it "aligns keyed XML elements and emits a single structure difference" do
      Dir.mktmpdir do |dir|
        file1 = File.join(dir, "a.xml")
        file2 = File.join(dir, "b.xml")
        File.write(file1, fixture("xml-list-expected.xml"))
        File.write(file2, fixture("xml-list-inserted.xml"))

        stdout, stderr, status = run_cli([
                                           "diff", file1, file2, "--match-by", "@id",
                                           "--output-format", "json"
                                         ])
        expect(status).to eq(1)
        expect(stderr).to eq("")
        report = Canon::JsonParsing.parse(stdout)
        expect(report["difference_count"]).to eq(1)
        expect(report["differences"].first["dimension"])
          .to eq("element_structure")
        expect(report["differences"].first["path"]).to include("item[id=b]")
      end
    end

    it "aligns Kubernetes YAML lists by metadata.name" do
      Dir.mktmpdir do |dir|
        file1 = File.join(dir, "a.yaml")
        file2 = File.join(dir, "b.yaml")
        File.write(file1, fixture("yaml-k8s-expected.yaml"))
        File.write(file2, fixture("yaml-k8s-reordered.yaml"))

        stdout, _stderr, status = run_cli([
                                            "diff", file1, file2, "--match-by", "metadata.name",
                                            "--output-format", "json"
                                          ])
        expect(status).to eq(1)
        report = Canon::JsonParsing.parse(stdout)
        expect(report["difference_count"]).to eq(1)
        expect(report["differences"].first["dimension"])
          .to eq("element_position")
        expect(report["differences"].first["path"])
          .to eq("items[metadata.name=alpha]")
      end
    end

    it "rejects an invalid --match-by value with exit 2" do
      Dir.mktmpdir do |dir|
        file1 = File.join(dir, "a.json")
        file2 = File.join(dir, "b.json")
        File.write(file1, '{"items":[]}')
        File.write(file2, '{"items":[]}')

        _stdout, stderr, status = run_cli([
                                            "diff", file1, file2, "--match-by", "a..b"
                                          ])
        expect(status).to eq(2)
        expect(stderr).to include("Invalid match_by")
      end
    end
  end
end
