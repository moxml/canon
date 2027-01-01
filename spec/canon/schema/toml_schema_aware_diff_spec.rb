# frozen_string_literal: true

# rubocop:disable RSpec/SpecFilePathFormat, RSpec/DescribeMethod

require "spec_helper"
require "date"

RSpec.describe Canon::Schema::AwareDiff, "TOML native schema-aware diff" do
  def fixture(name)
    File.read(File.join(__dir__, "../../fixtures/schema_aware", name))
  end

  def diff_fixture(left, right, schema_name, **options)
    described_class.diff(fixture(left), fixture(right),
                         schema: fixture(schema_name), format: :toml,
                         **options)
  end

  def diff_node(result, path, dimension = nil)
    result.differences.find do |diff|
      diff.path == path && (dimension.nil? || diff.dimension == dimension)
    end
  end

  def validation_nodes(result)
    result.differences.select { |d| d.dimension == :schema_validation }
  end

  def toml_datetime(kind, **attributes)
    Canon::Toml::Datetime.new(kind: kind, **attributes)
  end

  describe "native TOML types and mapping" do
    let(:schema) do
      Canon::Schema.load_json_schema(
        "type" => "object",
        "properties" => {
          "i" => { "type" => "integer" },
          "n" => { "type" => "number" },
          "when" => { "type" => "string", "format" => "date-time" },
          "day" => { "type" => "string", "format" => "date" },
          "at" => { "type" => "string", "format" => "time" },
          "table" => { "type" => "object" },
          "array" => { "type" => "array" },
        },
      )
    end

    it "keeps exact integers and schema integer versus number semantics" do
      same = described_class.diff(
        { "i" => 42, "n" => 1.0 },
        { "i" => 42, "n" => 1 },
        schema: schema, format: :toml,
      )
      expect(same.equivalent?).to be(true)
      large = 9_007_199_254_740_993
      exact = described_class.diff({ "i" => large }, { "i" => large },
                                   schema: schema, format: :toml)
      rounded = described_class.diff({ "n" => large },
                                     { "n" => 9_007_199_254_740_992.0 },
                                     schema: schema, format: :toml)
      expect(exact.equivalent?).to be(true)
      expect(rounded.equivalent?).to be(false)
      expect(diff_node(rounded, "/n", :typed_value)).not_to be_nil
    end

    it "flags a TOML float where the schema requires an integer" do
      result = described_class.diff({ "i" => 1.0 }, { "i" => 1 },
                                    schema: schema, format: :toml)
      expect(result.equivalent?).to be(false)
      violation = validation_nodes(result).find { |d| d.path == "/i" }
      expect(violation).not_to be_nil
      expect(violation.schema_change_kind).to eq(:type_mismatch)
      expect(violation.reason).to include("integer", "number")
    end

    it "treats non-finite floats as TOML numbers with NaN never equal" do
      nan = described_class.diff({ "n" => Float::NAN }, { "n" => Float::NAN },
                                 schema: schema, format: :toml)
      inf = described_class.diff(
        { "n" => Float::INFINITY }, { "n" => Float::INFINITY },
        schema: schema, format: :toml
      )
      expect(nan.equivalent?).to be(false)
      expect(diff_node(nan, "/n", :typed_value)).not_to be_nil
      expect(inf.equivalent?).to be(true)
    end

    it "distinguishes offset and local temporal kinds" do
      utc = toml_datetime(:offset, year: 2027, month: 1, day: 1,
                                   hour: 10, minute: 0, second: 0,
                                   offset_seconds: 0)
      plus = toml_datetime(:offset, year: 2027, month: 1, day: 1,
                                    hour: 11, minute: 0, second: 0,
                                    offset_seconds: 3600)
      local = toml_datetime(:local, year: 2027, month: 1, day: 1,
                                    hour: 10, minute: 0, second: 0)
      date = toml_datetime(:date, year: 2027, month: 1, day: 1)
      time = toml_datetime(:time, hour: 10, minute: 0, second: 0)

      instant = described_class.diff({ "when" => utc }, { "when" => plus },
                                     schema: schema, format: :toml)
      mixed = described_class.diff({ "when" => utc }, { "when" => local },
                                   schema: schema, format: :toml)
      expect(instant.equivalent?).to be(true)
      expect(mixed.equivalent?).to be(false)
      expect(diff_node(mixed, "/when", :typed_value)).not_to be_nil

      date_diff = described_class.diff({ "day" => date }, { "day" => date },
                                       schema: schema, format: :toml)
      time_diff = described_class.diff({ "at" => time }, { "at" => time },
                                       schema: schema, format: :toml)
      cross = described_class.diff({ "when" => date }, { "when" => utc },
                                   schema: schema, format: :toml)
      expect(date_diff.equivalent?).to be(true)
      expect(time_diff.equivalent?).to be(true)
      expect(cross.equivalent?).to be(false)
      violation = validation_nodes(cross).find { |d| d.path == "/when" }
      expect(violation&.schema_change_kind).to eq(:type_mismatch)
      expect(violation.reason).to include("date_time", "TOML date")
    end

    it "maps native TOML values and tables onto the typed model" do
      offset = toml_datetime(:offset, year: 2027, month: 1, day: 1,
                                      hour: 10, minute: 0, second: 0,
                                      offset_seconds: 0)
      local = toml_datetime(:local, year: 2027, month: 1, day: 1,
                                    hour: 10, minute: 0, second: 0)
      date = toml_datetime(:date, year: 2027, month: 1, day: 1)
      time = toml_datetime(:time, hour: 10, minute: 0, second: 0)
      doc = Canon::Schema::TypedDocument.build(
        {
          "int" => 1, "float" => 1.5, "when" => offset,
          "day" => date, "at" => time, "table" => { "k" => "v" },
          "array" => [{ "id" => 1 }], "local" => local
        },
        schema, format: :toml
      )
      expect(doc).to be_valid
      expect(doc.root.tag).to eq(:table)
      expect(doc.node_at("/int").tag).to eq(:integer)
      expect(doc.node_at("/float").tag).to eq(:float)
      expect(doc.node_at("/when").tag).to eq(:date_time)
      expect(doc.node_at("/day").tag).to eq(:date)
      expect(doc.node_at("/at").tag).to eq(:time)
      expect(doc.node_at("/table").tag).to eq(:table)
      expect(doc.node_at("/array").tag).to eq(:array)
      expect(doc.node_at("/local").tag).to eq(:date_time)
      expect(doc.node_at("/local").value_space.timezone).to eq(:prohibited)
      expect(doc.node_at("/when").value_space.kind).to eq(:date_time)
    end

    it "maps JSON Schema null as unsatisfiable and absent versus required" do
      null_schema = {
        "type" => "object",
        "required" => ["value"],
        "properties" => {
          "value" => { "type" => ["string", "null"] },
          "only_null" => { "type" => "null" },
        },
      }
      result = described_class.diff(
        { "value" => "present" },
        { "value" => "present", "only_null" => "text" },
        schema: null_schema, format: :toml,
      )
      violations = validation_nodes(result)
      expect(violations.map(&:path)).to include("/only_null")
      expect(violations.map(&:path)).not_to include("/value")
      expect(violations.find { |d| d.path == "/only_null" }.reason)
        .to include("null")
      absent = described_class.diff(
        {}, { "value" => "present" }, schema: null_schema, format: :toml
      )
      expect(absent.equivalent?).to be(false)
      missing = diff_node(absent, "/value", :required_property)
      expect(missing.schema_change_kind).to eq(:missing_required)
    end
  end

  describe "TOML tables, arrays and arrays of tables" do
    let(:schema) do
      {
        "type" => "object",
        "properties" => {
          "meta" => {
            "type" => "object",
            "required" => ["owner"],
            "properties" => { "owner" => { "type" => "string" } },
          },
          "items" => {
            "type" => "array",
            "items" => {
              "type" => "object",
              "required" => ["id"],
              "x-key" => { "name" => "item-key", "fields" => ["id"] },
              "properties" => {
                "id" => { "type" => "string" },
                "qty" => { "type" => "integer" },
              },
            },
          },
        },
      }
    end

    it "treats tables, inline tables and dotted keys as unordered maps" do
      left = { "meta" => { "owner" => "ops" }, "items" => [] }
      right = { "items" => [], "meta" => { "owner" => "ops" } }
      result = described_class.diff(left, right, schema: schema,
                                                 format: :toml)
      expect(result.equivalent?).to be(true)
    end

    it "keeps arrays ordered and aligns arrays of tables by schema key" do
      left = {
        "items" => [{ "id" => "a", "qty" => 1 },
                    { "id" => "b", "qty" => 2 }],
      }
      right = {
        "items" => [{ "id" => "b", "qty" => 2 },
                    { "id" => "a", "qty" => 5 }],
      }
      result = described_class.diff(left, right, schema: schema,
                                                 format: :toml)
      value = diff_node(result, "/items/id=a/qty", :typed_value)
      expect(value.identity_key).to eq("id=a")
      order = diff_node(result, "/items", :element_order)
      expect(order.schema_change_kind).to eq(:order)
      semantic = described_class.diff(left, right, schema: schema,
                                                   format: :toml,
                                                   diff_algorithm: :semantic)
      moved = semantic.differences.select { |d| d.dimension == :moved }
      expect(moved.map(&:identity_key)).to include("id=a")
      plain = described_class.diff(
        { "values" => [1, 2] }, { "values" => [2, 1] },
        schema: { "type" => "object",
                  "properties" => {
                    "values" => { "type" => "array",
                                  "items" => { "type" => "integer" } },
                  } },
        format: :toml
      )
      expect(plain.equivalent?).to be(false)
      expect(plain.differences.map(&:path))
        .to contain_exactly("/values/0", "/values/1")
      expect(plain.differences.map(&:dimension)).to all(eq(:typed_value))
    end

    it "supports the manual match_by identity override" do
      unkeyed_schema = {
        "type" => "object",
        "properties" => {
          "items" => {
            "type" => "array",
            "items" => {
              "type" => "object",
              "properties" => {
                "id" => { "type" => "string" },
                "qty" => { "type" => "integer" },
              },
            },
          },
        },
      }
      left = {
        "items" => [{ "id" => "a", "qty" => 1 },
                    { "id" => "b", "qty" => 2 }],
      }
      right = {
        "items" => [{ "id" => "b", "qty" => 2 },
                    { "id" => "a", "qty" => 5 }],
      }
      result = described_class.diff(left, right, schema: unkeyed_schema,
                                                 format: :toml, match_by: "id")
      value = diff_node(result, "/items/id=a/qty", :typed_value)
      expect(value).not_to be_nil
      expect(value.identity_key).to eq("id=a")
    end
  end

  describe "TOML fixtures" do
    before do
      skip "teptris gem not available in this bundle" unless
        Canon::Toml.available?
    end

    it "compares native TOML types, tables and arrays of tables" do
      result = diff_fixture("toml_types_a.toml", "toml_types_b.toml",
                            "toml_types.schema.json")
      expect(result.format).to eq(:toml)
      expect(result.equivalent?).to be(false)
      value = diff_node(result, "/items/id=a/qty", :typed_value)
      expect(value.identity_key).to eq("id=a")
      expect(value.schema_change_kind).to eq(:typed_value)
      expect(value.schema_type).to eq("xs:integer")
      order = diff_node(result, "/items", :element_order)
      expect(order.schema_change_kind).to eq(:order)
      unaffected = ["/count", "/ratio", "/when", "/day", "/at", "/meta",
                    "/meta/owner", "/meta/tags"]
      expect(result.differences.map(&:path) & unaffected).to be_empty
    end

    it "compares standard tables, inline tables and dotted keys alike" do
      std_inline = diff_fixture("toml_tables_std.toml",
                                "toml_tables_inline.toml",
                                "toml_tables.schema.json")
      std_dotted = diff_fixture("toml_tables_std.toml",
                                "toml_tables_dotted.toml",
                                "toml_tables.schema.json")
      inline_dotted = diff_fixture("toml_tables_inline.toml",
                                   "toml_tables_dotted.toml",
                                   "toml_tables.schema.json")
      expect(std_inline.equivalent?).to be(true)
      expect(std_dotted.equivalent?).to be(true)
      expect(inline_dotted.equivalent?).to be(true)
      types = diff_fixture("toml_types_a.toml", "toml_types_c.toml",
                           "toml_types.schema.json")
      expect(types.equivalent?).to be(true)
    end

    it "reports local versus offset date-time differences" do
      result = diff_fixture("toml_types_a.toml", "toml_types_local.toml",
                            "toml_types.schema.json")
      expect(result.equivalent?).to be(false)
      value = diff_node(result, "/when", :typed_value)
      expect(value).not_to be_nil
      expect(result.differences.map(&:path)).to eq(["/when"])
    end

    it "reports type and facet violations with schema annotations" do
      result = diff_fixture("toml_types_a.toml", "toml_types_invalid.toml",
                            "toml_types.schema.json")
      violations = validation_nodes(result)
      paths = violations.map(&:path)
      expect(paths).to include("/count", "/ratio", "/label", "/when",
                               "/day", "/meta/tags/0", "/items/0/qty")
      by_path = violations.to_h { |diff| [diff.path, diff] }
      expect(by_path["/count"].schema_change_kind).to eq(:type_mismatch)
      expect(by_path["/label"].schema_change_kind).to eq(:facet_violation)
      expect(by_path["/when"].reason).to include("date_time", "TOML date")
      expect(by_path["/day"].reason).to include("date", "TOML offset")
    end

    it "maps null schema types onto TOML's no-null data model" do
      result = diff_fixture("toml_no_null.toml", "toml_no_null.toml",
                            "toml_no_null.schema.json")
      violations = validation_nodes(result)
      expect(violations.map(&:path).uniq).to eq(["/only_null"])
      expect(violations.map(&:schema_change_kind)).to all(eq(:type_mismatch))
      expect(violations.first.reason).to include("null")
    end

    it "leaves canonical TOML wire bytes and digests unchanged" do
      source = fixture("toml_types_a.toml")
      before_form = Canon::Toml.canonical_form(source)
      before_digest = Canon::Toml.canonical_digest(source)
      diff_fixture("toml_types_a.toml", "toml_types_b.toml",
                   "toml_types.schema.json")
      expect(Canon::Toml.canonical_form(source)).to eq(before_form)
      expect(Canon::Toml.canonical_digest(source)).to eq(before_digest)
    end
  end
end

# rubocop:enable RSpec/SpecFilePathFormat, RSpec/DescribeMethod
