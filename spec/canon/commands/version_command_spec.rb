# frozen_string_literal: true

require "spec_helper"
require "canon/cli"
require "canon/commands/version_command"
require "stringio"

RSpec.describe Canon::Commands::VersionCommand do
  def capture_stdout
    old_stdout = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = old_stdout
  end

  it "prints the canon version and the ruby version" do
    output = capture_stdout { described_class.new.run }
    lines = output.lines.map(&:chomp)
    expect(lines[0]).to eq("canon #{Canon::VERSION}")
    expect(lines[1]).to eq("ruby #{RUBY_VERSION}")
  end

  it "prints one line per available engine" do
    output = capture_stdout { described_class.new.run }
    engines = described_class.engine_versions
    expect(engines).to include("moxml", "leptris", "yeptris")
    engines.each do |name, version|
      expect(output).to include("#{name} #{version}\n")
    end
  end

  it "omits engines that are not installed" do
    expect(described_class.gem_version("canon-not-a-real-gem")).to be_nil
  end

  it "exposes the report as data" do
    report = described_class.report
    expect(report[:canon]).to eq(Canon::VERSION)
    expect(report[:ruby]).to eq(RUBY_VERSION)
    expect(report[:engines]["moxml"]).to match(/\d+\.\d+/)
  end

  it "emits JSON with json: true" do
    output = capture_stdout { described_class.new(json: true).run }
    parsed = Canon::JsonParsing.parse(output)
    expect(parsed["canon"]).to eq(Canon::VERSION)
    expect(parsed["ruby"]).to eq(RUBY_VERSION)
    expect(parsed["engines"]["leptris"]).to start_with(/\d/)
  end
end
