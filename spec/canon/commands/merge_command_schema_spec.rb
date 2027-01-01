# frozen_string_literal: true

# rubocop:disable RSpec/SpecFilePathFormat, RSpec/DescribeMethod

require "spec_helper"
require "canon/commands/merge_command"
require "tmpdir"
require "stringio"

RSpec.describe Canon::Commands::MergeCommand, "schema-aware merge" do
  let(:fixture_dir) do
    File.join(__dir__, "../../fixtures/schema_merge")
  end

  def fixture(name)
    File.join(fixture_dir, name)
  end

  def invoke(options)
    stdout = StringIO.new
    stderr = StringIO.new
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = stdout
    $stderr = stderr
    status = 0
    begin
      described_class.new(options).run
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = old_stdout
      $stderr = old_stderr
    end
    [stdout.string, stderr.string, status]
  end

  def files(base, ours, theirs)
    { base: fixture(base), ours: fixture(ours), theirs: fixture(theirs) }
  end

  it "emits a JSON conflict report carrying schema annotations" do
    stdout, stderr, status = invoke(
      files("order_base.json", "order_ours.json",
            "order_theirs_conflict.json").merge(
              schema: fixture("order.schema.json"), conflict_style: "json",
            ),
    )
    expect(status).to eq(1)
    expect(stderr).to eq("")
    report = Canon::JsonParsing.parse(stdout)
    expect(report["clean"]).to be(false)
    conflict = report["conflicts"].find do |entry|
      entry["path"] == "/lines/no=1/qty"
    end
    expect(conflict["reason"]).to eq("value")
    expect(conflict["schema"]).to include(
      "schema_path", "schema_type", "schema_required",
      "schema_change_kind", "identity_key"
    )
    expect(conflict["schema"]["schema_change_kind"]).to eq("typed_value")
    expect(conflict["schema"]["identity_key"]).to eq("no=1")
  end

  it "reports schema annotations in text mode and exits 1 on conflicts" do
    _stdout, stderr, status = invoke(
      files("order_base.json", "order_ours.json",
            "order_theirs_conflict.json").merge(
              schema: fixture("order.schema.json"), color: false,
            ),
    )
    expect(status).to eq(1)
    expect(stderr).to include(
      "Conflict at /lines/no=1/qty (value)",
      "schema_path=", "schema_type=xs:integer",
      "schema_change_kind=typed_value", "identity_key=no=1"
    )
  end

  it "merges schema-aware XML reorder under xs:all cleanly" do
    stdout, _stderr, status = invoke(
      files("all_base.xml", "all_ours.xml", "all_theirs.xml").merge(
        schema: fixture("all_order.xsd"),
      ),
    )
    expect(status).to eq(0)
    expect(stdout).to include("<b>y</b>")
    expect(stdout).to include("<a>2</a>")
  end

  it "merges schema-aware YAML fixtures" do
    stdout, _stderr, status = invoke(
      files("order_base.yaml", "order_ours.yaml", "order_theirs.yaml").merge(
        schema: fixture("order.schema.json"),
      ),
    )
    expect(status).to eq(0)
    expect(stdout).to include("qty: 9")
    expect(stdout).to include("qty: 5")
  end

  it "merges schema-aware TOML fixtures when the engine is available" do
    skip "teptris gem not available in this bundle" unless
      Canon::Toml.available?

    merged_path = File.join(Dir.mktmpdir, "merged.toml")
    stdout, _stderr, status = invoke(
      files("order_base.toml", "order_ours.toml",
            "order_theirs.toml").merge(
              schema: fixture("order.schema.json"),
              output: merged_path,
            ),
    )
    expect(status).to eq(0)
    expect(stdout).to eq("")
    parsed = Canon::Toml.parse(File.read(merged_path))
    expect(parsed["lines"].map { |line| line["no"] }).to eq([2, 1])
    expect(parsed["lines"].map { |line| line["qty"] }).to eq([9, 5])
  end
end

# rubocop:enable RSpec/SpecFilePathFormat, RSpec/DescribeMethod
