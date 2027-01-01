# frozen_string_literal: true

require "spec_helper"
require "date"

RSpec.describe Canon::Schema::YAMLNative do
  def parse(source, schema: :core)
    described_class.parse_stream(source, schema: schema)
  end

  def root_value(source, schema: :core)
    parse(source, schema: schema).documents.first.to_ruby
  end

  def root_meta(source, schema: :core)
    document = parse(source, schema: schema).documents.first
    document.collect_meta({}, path: "")
  end

  describe "scalar tag resolution" do
    it "resolves YAML 1.2 core scalars and Canon timestamp extension" do
      value = root_value(<<~YAML)
        int: 42
        neg: -7
        oct: 0o17
        hex: 0x1f
        float: 1.5
        exp: 1e3
        inf: .inf
        bool: True
        null1: null
        null2: ~
        string: plain
        yes_string: yes
        quoted: "42"
        date: 2024-01-02
      YAML
      expect(value).to include(
        "int" => 42, "neg" => -7, "oct" => 15, "hex" => 31,
        "float" => 1.5, "exp" => 1000.0, "inf" => Float::INFINITY,
        "bool" => true, "null1" => nil, "null2" => nil,
        "string" => "plain", "yes_string" => "yes", "quoted" => "42"
      )
      expect(value["date"]).to eq(Date.new(2024, 1, 2))
    end

    it "resolves JSON schema and failsafe schema scalars" do
      json = root_value("a: true\nb: 1\nc: 1.0\nd: null\ne: yes\n",
                        schema: :json)
      failsafe = root_value("a: true\nb: 1\nc: 1.0\nd: null\ne: ~\n",
                            schema: :failsafe)
      expect(json).to eq(
        "a" => true, "b" => 1, "c" => 1.0, "d" => nil, "e" => "yes",
      )
      expect(failsafe).to eq(
        "a" => "true", "b" => "1", "c" => "1.0", "d" => "null", "e" => "~",
      )
    end

    it "resolves explicit tags and preserves custom tags" do
      meta = root_meta(<<~YAML)
        s: !!str 1
        i: !!int "0x10"
        f: !!float "1"
        b: !!bool True
        n: !!null ~
        t: !!timestamp 2024-01-02T10:20:30Z
        bin: !!binary SGVsbG8=
        custom: !Foo bar
        seq: !Tag [a]
      YAML
      expect(meta["/s"][:tag]).to eq("!!str")
      expect(meta["/i"][:tag]).to eq("!!int")
      expect(meta["/f"][:tag]).to eq("!!float")
      expect(meta["/b"][:tag]).to eq("!!bool")
      expect(meta["/n"][:tag]).to eq("!!null")
      expect(meta["/t"][:tag]).to eq("!!timestamp")
      expect(meta["/bin"][:tag]).to eq("!!binary")
      expect(meta["/custom"][:tag]).to eq("!Foo")
      expect(meta["/seq"][:tag]).to eq("!Tag")
    end

    it "refuses malformed explicit tags cleanly" do
      [
        "a: !!int nope\n",
        "a: !!bool maybe\n",
        "a: !!timestamp not-a-date\n",
        "a: !!seq scalar\n",
      ].each do |source|
        expect { parse(source) }
          .to raise_error(Canon::Schema::InvalidInstanceError)
      end
    end
  end

  describe "anchors, aliases and merge keys" do
    it "resolves aliases and merge keys with explicit-key precedence" do
      value = root_value(<<~YAML)
        base: &base
          x: 1
          y: 2
        other: &other
          y: 20
          z: 30
        merged:
          <<: [*base, *other]
          y: 9
        alias_value: *base
      YAML
      expect(value["merged"]).to eq("x" => 1, "y" => 9, "z" => 30)
      expect(value["alias_value"]).to eq("x" => 1, "y" => 2)
    end

    it "keeps anchor names as presentation metadata" do
      left = root_meta("a: &one 1\n")
      right = root_meta("a: &two 1\n")
      expect(left["/a"]).to eq(tag: "!!int", anchor: "one")
      expect(right["/a"]).to eq(tag: "!!int", anchor: "two")
      expect(left["/a"][:tag]).to eq(right["/a"][:tag])
    end

    it "refuses cyclic and unknown aliases cleanly" do
      expect { parse("&a\n- *a\n") }
        .to raise_error(Canon::Schema::InvalidInstanceError,
                        /cyclic YAML alias/)
      expect { parse("a: *missing\n") }
        .to raise_error(Canon::Schema::InvalidInstanceError,
                        /unknown YAML alias/)
      expect { parse("a: [1, 2\n") }.to raise_error(Psych::SyntaxError)
    end

    it "enforces alias-expansion node-count hazard bounds" do
      config = Canon::Config.instance
      saved = config.yaml.diff.max_node_count
      config.yaml.diff.max_node_count = 5
      begin
        expect { parse("a: &a [1, 2, 3, 4]\nb: *a\n") }
          .to raise_error(Canon::SizeLimitExceededError)
      ensure
        config.yaml.diff.max_node_count = saved
      end
    end
  end

  describe "multi-document streams" do
    it "preserves document boundaries including empty streams and null docs" do
      stream = parse("---\na: 1\n---\nb: 2\n")
      expect(stream.document_count).to eq(2)
      expect(stream.documents.map(&:to_ruby))
        .to eq([{ "a" => 1 }, { "b" => 2 }])
      expect(parse("# comment\n").document_count).to eq(0)
      expect(parse("---\n").documents.map(&:to_ruby)).to eq([nil])
    end
  end

  describe "schema-typed YAML view" do
    it "carries native tags and anchors into typed nodes" do
      schema = Canon::Schema.load_json_schema(
        "type" => "object",
        "properties" => { "a" => { "type" => "integer" } },
      )
      doc = Canon::Schema::TypedDocument.build("a: &x 1\n", schema,
                                               format: :yaml)
      node = doc.node_at("/a")
      expect(node.yaml_tag).to eq("!!int")
      expect(node.yaml_anchor).to eq("x")
      expect(node.to_h[:yaml_tag]).to eq("!!int")
    end

    it "builds a TypedStream for multi-document input and prefixes violations" do
      schema = Canon::Schema.load_json_schema(
        "type" => "object",
        "required" => ["id"],
        "properties" => { "id" => { "type" => "integer" } },
      )
      stream = described_class.build_typed("---\nid: 1\n---\nid: x\n", schema)
      expect(stream).to be_a(described_class::TypedStream)
      expect(stream.document_count).to eq(2)
      expect(stream.violations.map(&:path)).to include("/documents/1/id")
    end
  end
end
