# frozen_string_literal: true

# rubocop:disable RSpec/SpecFilePathFormat, RSpec/DescribeMethod, RSpec/ExampleLength

require "spec_helper"

RSpec.describe Canon::Schema::AwareMerge do
  let(:fixture_dir) do
    File.join(__dir__, "../../fixtures/schema_merge")
  end

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  def merge_fixture(base, ours, theirs, schema_name, **options)
    described_class.merge(fixture(base), fixture(ours), fixture(theirs),
                          schema: fixture(schema_name), **options)
  end

  def conflict_at(result, path)
    result.conflicts.find { |conflict| conflict[:path] == path }
  end

  def json_schema
    {
      "type" => "object",
      "required" => ["id"],
      "properties" => {
        "id" => { "type" => "string" },
        "amount" => { "type" => "number" },
        "version" => { "type" => "string", "fixed" => "1" },
        "status" => { "type" => "string", "default" => "open" },
        "opt" => { "type" => "string" },
        "lines" => {
          "type" => "array",
          "items" => {
            "type" => "object",
            "required" => ["no"],
            "x-key" => { "name" => "line-key", "fields" => ["no"] },
            "properties" => {
              "no" => { "type" => "integer" },
              "qty" => { "type" => "integer" },
            },
          },
        },
        "tags" => {
          "type" => "array",
          "items" => { "type" => "integer" },
        },
      },
    }
  end

  describe "JSON schema-aware merge" do
    it "merges clean keyed edits, reorder and typed numeric equality" do
      result = merge_fixture("order_base.json", "order_ours.json",
                             "order_theirs.json", "order.schema.json",
                             format: :json)
      expect(result.clean?).to be(true)
      expect(result.conflicts).to eq([])
      expect(result.format).to eq(:json)
      merged = Canon::JsonParsing.parse(result.merged)
      expect(merged["lines"].map { |line| line["no"] }).to eq([2, 1])
      expect(merged["lines"].map { |line| line["qty"] }).to eq([9, 5])
      expect(merged["version"]).to eq("1")
    end

    it "reports typed conflicts with schema path, type and identity" do
      result = merge_fixture("order_base.json", "order_ours.json",
                             "order_theirs_conflict.json",
                             "order.schema.json", format: :json)
      expect(result.clean?).to be(false)
      conflict = conflict_at(result, "/lines/no=1/qty")
      expect(conflict[:reason]).to eq(:value)
      expect(conflict[:identity_key]).to eq("no=1")
      expect(conflict[:schema_change_kind]).to eq(:typed_value)
      expect(conflict[:schema_type]).to eq("xs:integer")
      expect(conflict[:schema_path]).to include("/qty")
      expect(result.merged).to include('"qty":5')
      expect(result.schema_annotated?).to be(true)
    end

    it "handles defaults, required fields, fixed values and presence" do
      default_clean = described_class.merge(
        { "id" => "x" },
        { "id" => "x", "amount" => 2 },
        { "id" => "x", "status" => "open" },
        schema: json_schema, format: :json,
      )
      expect(default_clean.clean?).to be(true)
      expect(Canon::JsonParsing.parse(default_clean.merged)["status"])
        .to eq("open")

      deleted = described_class.merge(
        { "id" => "x" },
        {},
        { "id" => "x" },
        schema: json_schema, format: :json,
      )
      required = conflict_at(deleted, "/id")
      expect(required[:reason]).to eq(:required)
      expect(required[:schema_required]).to be(true)
      expect(required[:schema_change_kind]).to eq(:missing_required)

      fixed = described_class.merge(
        { "id" => "x", "version" => "1" },
        { "id" => "x", "version" => "2" },
        { "id" => "x", "version" => "1" },
        schema: json_schema, format: :json,
      )
      violation = conflict_at(fixed, "/version")
      expect(violation[:reason]).to eq(:fixed_violation)
      expect(violation[:schema_change_kind]).to eq(:fixed_violation)
    end

    it "distinguishes add_add and modify_delete on mappings" do
      add_add = described_class.merge(
        { "id" => "x" },
        { "id" => "x", "opt" => "a" },
        { "id" => "x", "opt" => "b" },
        schema: json_schema, format: :json,
      )
      expect(add_add.clean?).to be(false)
      expect(conflict_at(add_add, "/opt")[:reason]).to eq(:add_add)

      delete = described_class.merge(
        { "id" => "x", "opt" => "a" },
        { "id" => "x" },
        { "id" => "x", "opt" => "b" },
        schema: json_schema, format: :json,
      )
      expect(delete.clean?).to be(false)
      expect(conflict_at(delete, "/opt")[:reason]).to eq(:modify_delete)
    end

    it "merges ordered arrays positionally and reports overlaps" do
      schema = {
        "type" => "object",
        "properties" => {
          "tags" => { "type" => "array",
                      "items" => { "type" => "integer" } },
        },
      }
      clean = described_class.merge(
        { "tags" => [1, 2, 3] },
        { "tags" => [1, 2, 3, 4] },
        { "tags" => [1, 20, 3] },
        schema: schema, format: :json,
      )
      expect(clean.clean?).to be(true)
      expect(Canon::JsonParsing.parse(clean.merged)["tags"]).to eq([1, 20, 3, 4])

      overlap = described_class.merge(
        { "tags" => [1, 2, 3] },
        { "tags" => [1, 20, 3] },
        { "tags" => [1, 30, 3] },
        schema: schema, format: :json,
      )
      expect(overlap.clean?).to be(false)
      expect(conflict_at(overlap, "/tags/1")[:reason]).to eq(:value)
    end

    it "supports match_by, numeric tolerance and conflict classification" do
      schema = {
        "type" => "object",
        "properties" => {
          "lines" => {
            "type" => "array",
            "items" => {
              "type" => "object",
              "properties" => {
                "code" => { "type" => "string" },
                "amount" => { "type" => "number" },
              },
            },
          },
        },
      }
      result = described_class.merge(
        { "lines" => [{ "code" => "a", "amount" => 1.00 },
                      { "code" => "b", "amount" => 2.00 }] },
        { "lines" => [{ "code" => "b", "amount" => 2.00 },
                      { "code" => "a", "amount" => 1.005 }] },
        { "lines" => [{ "code" => "a", "amount" => 1.00 },
                      { "code" => "b", "amount" => 2.004 }] },
        schema: schema, format: :json, match_by: "code",
        numeric_tolerance: 0.01,
        conflict_classifier: ->(conflict) do
          { labels: ["amount"], severity: "high",
            explanation: conflict[:reason].to_s }
        end
      )
      expect(result.clean?).to be(true)

      conflict = described_class.merge(
        { "id" => "x", "amount" => 1 },
        { "id" => "x", "amount" => 2 },
        { "id" => "x", "amount" => 3 },
        schema: json_schema, format: :json,
        conflict_classifier: ->(conflict) do
          { labels: ["amount"], severity: "high",
            explanation: conflict[:reason].to_s }
        end
      )
      classified = conflict_at(conflict, "/amount")
      expect(classified[:classification]["labels"]).to eq(["amount"])
      expect(classified[:classification]["severity"]).to eq("high")
    end
  end

  describe "YAML and TOML schema-aware merge" do
    it "merges YAML fixtures under the JSON Schema binding" do
      result = merge_fixture("order_base.yaml", "order_ours.yaml",
                             "order_theirs.yaml", "order.schema.json",
                             format: :yaml)
      expect(result.clean?).to be(true)
      expect(result.format).to eq(:yaml)
      parsed = Canon::YamlParsing.safe_load(result.merged)
      expect(parsed["lines"].map { |line| line["no"] }).to eq([2, 1])
      expect(parsed["lines"].map { |line| line["qty"] }).to eq([9, 5])
    end

    it "merges TOML native values and fixtures" do
      skip "teptris gem not available in this bundle" unless
        Canon::Toml.available?

      result = merge_fixture("order_base.toml", "order_ours.toml",
                             "order_theirs.toml", "order.schema.json",
                             format: :toml)
      expect(result.clean?).to be(true)
      expect(result.format).to eq(:toml)
      parsed = Canon::Toml.parse(result.merged)
      expect(parsed["lines"].map { |line| line["no"] }).to eq([2, 1])
      expect(parsed["lines"].map { |line| line["qty"] }).to eq([9, 5])
    end

    it "merges TOML temporal values with typed equality" do
      schema = {
        "type" => "object",
        "properties" => {
          "when" => { "type" => "string", "format" => "date-time" },
        },
      }
      utc = Canon::Toml::Datetime.new(
        kind: :offset, year: 2027, month: 1, day: 1, hour: 10,
        minute: 0, second: 0, offset_seconds: 0
      )
      plus = Canon::Toml::Datetime.new(
        kind: :offset, year: 2027, month: 1, day: 1, hour: 11,
        minute: 0, second: 0, offset_seconds: 3600
      )
      local = Canon::Toml::Datetime.new(
        kind: :local, year: 2027, month: 1, day: 1, hour: 10,
        minute: 0, second: 0
      )
      same = described_class.merge(
        { "when" => utc }, { "when" => plus }, { "when" => utc },
        schema: schema, format: :toml
      )
      expect(same.clean?).to be(true)
      shifted = Canon::Toml::Datetime.new(
        kind: :offset, year: 2027, month: 1, day: 1, hour: 11,
        minute: 0, second: 0, offset_seconds: 0
      )
      mixed = described_class.merge(
        { "when" => utc }, { "when" => local }, { "when" => shifted },
        schema: schema, format: :toml
      )
      expect(mixed.clean?).to be(false)
      expect(conflict_at(mixed, "/when")[:reason]).to eq(:value)
      transition = described_class.merge(
        { "when" => utc }, { "when" => plus }, { "when" => local },
        schema: schema, format: :toml
      )
      expect(transition.clean?).to be(true)
      expect(transition.merged).to include("when = 2027-01-01T10:00:00")
    end
  end

  describe "XML schema-aware merge" do
    it "treats xs:all children as unordered" do
      result = merge_fixture("all_base.xml", "all_ours.xml",
                             "all_theirs.xml", "all_order.xsd",
                             format: :xml)
      expect(result.clean?).to be(true)
      expect(result.merged).to include("<b>y</b>")
      expect(result.merged).to include("<a>2</a>")
      expect(result.merged).to start_with("<doc>")
    end

    it "compares typed values in xs:sequence and reports order violations" do
      schema = fixture("sequence_order.xsd")
      clean = described_class.merge(
        "<doc><a>1.00</a><b>x</b></doc>",
        "<doc><a>1.0</a><b>x</b></doc>",
        "<doc><a>1.00</a><b>y</b></doc>",
        schema: schema, format: :xml,
      )
      expect(clean.clean?).to be(true)
      expect(clean.merged).to include("<a>1.0</a>")
      expect(clean.merged).to include("<b>y</b>")

      reordered = described_class.merge(
        "<doc><a>1</a><b>x</b></doc>",
        "<doc><b>x</b><a>2</a></doc>",
        "<doc><a>1</a><b>y</b></doc>",
        schema: schema, format: :xml,
      )
      expect(reordered.clean?).to be(false)
      expect(conflict_at(reordered, "/doc")[:reason]).to eq(:order)
    end

    it "aligns xs:key keyed elements across reorder and reports conflicts" do
      result = merge_fixture("keyed_base.xml", "keyed_ours.xml",
                             "keyed_theirs.xml", "keyed.xsd",
                             format: :xml)
      expect(result.clean?).to be(true)
      expect(result.merged).to eq(
        '<doc><line id="b" qty="9"></line>' \
        '<line id="a" qty="5"></line></doc>',
      )

      conflict = described_class.merge(
        '<doc><line id="a" qty="1"/></doc>',
        '<doc><line id="a" qty="2"/></doc>',
        '<doc><line id="a" qty="3"/></doc>',
        schema: fixture("keyed.xsd"), format: :xml,
      )
      value = conflict_at(conflict, "/doc/line[@id=a]/@qty")
      expect(value[:reason]).to eq(:value)
      expect(value[:schema_change_kind]).to eq(:typed_value)
      expect(value[:identity_key]).to eq("@id=a")
    end

    it "reports choice alternative conflicts" do
      result = merge_fixture("choice_base.xml", "choice_ours.xml",
                             "choice_theirs.xml", "choice.xsd",
                             format: :xml)
      expect(result.clean?).to be(false)
      choice = conflict_at(result, "/doc")
      expect(choice[:reason]).to eq(:choice_mismatch)
      expect(choice[:schema_change_kind]).to eq(:choice_mismatch)
    end

    it "reports substitution group conflicts" do
      schema = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="item" type="xs:string"/>
          <xs:element name="special" type="xs:string" substitutionGroup="item"/>
          <xs:element name="other" type="xs:string" substitutionGroup="item"/>
          <xs:element name="doc">
            <xs:complexType><xs:sequence><xs:element ref="item"/></xs:sequence></xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      result = described_class.merge(
        "<doc><item>x</item></doc>",
        "<doc><special>o</special></doc>",
        "<doc><other>t</other></doc>",
        schema: schema, format: :xml,
      )
      expect(result.clean?).to be(false)
      expect(result.conflicts.first[:reason]).to eq(:substitution)
      expect(result.conflicts.first[:schema_change_kind]).to eq(:substitution)
    end

    it "handles xsi:nil, fixed and required schema declarations" do
      nil_schema = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="doc">
            <xs:complexType><xs:sequence>
              <xs:element name="a" type="xs:string" nillable="true"/>
              <xs:element name="b" type="xs:string"/>
            </xs:sequence></xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      xsi = 'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'
      clean = described_class.merge(
        "<doc><a>x</a><b>y</b></doc>",
        "<doc #{xsi}><a xsi:nil=\"true\"/><b>y</b></doc>",
        "<doc><a>x</a><b>y</b></doc>",
        schema: nil_schema, format: :xml,
      )
      expect(clean.clean?).to be(true)
      expect(clean.merged).to include("xsi:nil=\"true\"")

      mixed = described_class.merge(
        "<doc><a>x</a><b>y</b></doc>",
        "<doc #{xsi}><a xsi:nil=\"true\"/><b>y</b></doc>",
        "<doc><a>z</a><b>y</b></doc>",
        schema: nil_schema, format: :xml,
      )
      expect(mixed.clean?).to be(false)
      expect(mixed.conflicts.first[:reason]).to eq(:nil_mismatch)

      fixed_schema = <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="doc">
            <xs:complexType>
              <xs:sequence><xs:element name="a" type="xs:string"/></xs:sequence>
              <xs:attribute name="ver" type="xs:string" fixed="1"/>
              <xs:attribute name="req" type="xs:string" use="required"/>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
      fixed = described_class.merge(
        '<doc ver="1" req="x"><a>a</a></doc>',
        '<doc ver="2" req="x"><a>a</a></doc>',
        '<doc ver="1" req="x"><a>a</a></doc>',
        schema: fixed_schema, format: :xml,
      )
      expect(conflict_at(fixed, "/doc/@ver")[:reason])
        .to eq(:fixed_violation)

      required = described_class.merge(
        '<doc ver="1" req="x"><a>a</a></doc>',
        '<doc ver="1"><a>a</a></doc>',
        '<doc ver="1" req="x"><a>a</a></doc>',
        schema: fixed_schema, format: :xml,
      )
      expect(conflict_at(required, "/doc/@req")[:reason]).to eq(:required)
    end
  end

  describe "conflict styles and schema-less compatibility" do
    it "renders the JSON conflict report with schema annotations" do
      result = described_class.merge(
        { "id" => "x", "amount" => 1 },
        { "id" => "x", "amount" => 2 },
        { "id" => "x", "amount" => 3 },
        schema: json_schema, format: :json,
      )
      report = Canon::JsonParsing.parse(result.render(:json))
      conflict = report["conflicts"].first
      expect(conflict["reason"]).to eq("value")
      expect(conflict["schema"]).to include(
        "schema_path", "schema_type", "schema_required",
        "schema_change_kind"
      )
      expect(conflict["schema"]["schema_change_kind"]).to eq("typed_value")
    end

    it "keeps schema-less merge conflict shape and merges TOML" do
      plain = Canon.merge('{"a":1}', '{"a":2}', '{"a":3}')
      expect(plain.conflicts.first.keys).to eq(%i[path base ours theirs reason])
      if Canon::Native.available? || Canon::Toml.available?
        toml = Canon.merge("a = 1\n", "a = 2\n", "a = 3\n", format: :toml)
        expect(toml.conflicts.first.keys).to eq(%i[path base ours theirs reason])
        expect(toml.conflicts.first[:path]).to eq("/a")
        expect(toml.conflicts.first[:reason]).to eq(:value)
        expect(toml.conflicts.first[:ours]).to eq(2)
      end
    end
  end
end

# rubocop:enable RSpec/SpecFilePathFormat, RSpec/DescribeMethod, RSpec/ExampleLength
