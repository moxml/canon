# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "yaml"
require_relative "../../scripts/benchmark_gate"

# The benchmark regression gate (moxml/canon#484): relative CPU-cost
# thresholds with tolerance. The gate measures CPU time
# (CLOCK_PROCESS_CPUTIME_ID) against an in-run calibration loop, so the
# tiny real lanes below behave deterministically even on a loaded host.
RSpec.describe BenchmarkGate do
  # A gate with injected lanes: the measurement, threshold, skip and
  # update logic is what is under test, not the production lane set.
  let(:test_gate_class) do
    Class.new(described_class) do
      def initialize(path, injected_lanes)
        @injected_lanes = injected_lanes
        super(path)
      end

      def lanes
        @injected_lanes
      end
    end
  end

  let(:root) { File.expand_path("../..", __dir__) }

  def fast_lane
    { reps: 5, call: -> { 20.times.reduce(0) { |acc, i| acc + (i * 7) } } }
  end

  def with_update_env
    previous = ENV.fetch("CANON_BENCH_GATE_UPDATE", nil)
    ENV["CANON_BENCH_GATE_UPDATE"] = "1"
    yield
  ensure
    if previous.nil?
      ENV.delete("CANON_BENCH_GATE_UPDATE")
    else
      ENV["CANON_BENCH_GATE_UPDATE"] = previous
    end
  end

  it "fails when a lane's relative cost exceeds reference x tolerance" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "thresholds.yml")
      File.write(path, YAML.dump("tolerance" => 1.5,
                                 "lanes" => { "lane_a" => 0.000001 }))
      gate = test_gate_class.new(path, { "lane_a" => fast_lane })
      expect { expect(gate.run).to be(false) }
        .to output(/REGRESSED/).to_stdout
    end
  end

  it "writes reference ratios in update mode and then passes the check" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "thresholds.yml")
      gate = test_gate_class.new(path, { "lane_a" => fast_lane })
      with_update_env do
        expect { expect(gate.run).to be(true) }
          .to output(/updated/).to_stdout
      end
      config = YAML.safe_load_file(path)
      expect(config.dig("lanes", "lane_a")).to be_a(Numeric)
      expect(config.dig("lanes", "lane_a")).to be > 0
      check = test_gate_class.new(path, { "lane_a" => fast_lane })
      expect { expect(check.run).to be(true) }
        .to output(/PASS/).to_stdout
    end
  end

  it "skips a lane whose optional engine is absent" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "thresholds.yml")
      File.write(path, YAML.dump("tolerance" => 2.0,
                                 "lanes" => { "optional_lane" => 1.0 }))
      optional = { reps: 1, call: -> {}, optional: -> { false } }
      gate = test_gate_class.new(path, { "optional_lane" => optional })
      expect { expect(gate.run).to be(true) }
        .to output(/skipped/).to_stdout
    end
  end

  it "fails a lane with no committed reference" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "thresholds.yml")
      File.write(path, YAML.dump("tolerance" => 2.0, "lanes" => {}))
      gate = test_gate_class.new(path, { "new_lane" => fast_lane })
      expect { expect(gate.run).to be(false) }
        .to output(/missing/).to_stdout
    end
  end

  it "keeps a committed reference for every non-optional gate lane" do
    config = YAML.safe_load_file(File.join(root, BenchmarkGate::THRESHOLDS))
    expect(config.fetch("tolerance")).to be >= 2.0
    described_class.new.lanes.each do |name, lane|
      next if lane[:optional]

      expect(config.dig("lanes", name))
        .to be_a(Numeric), "#{name} has no committed benchmark reference"
    end
  end

  it "documents the refresh command in the thresholds file" do
    text = File.read(File.join(root, BenchmarkGate::THRESHOLDS))
    expect(text).to include("CANON_BENCH_GATE_UPDATE=1")
    expect(text).to include("rake performance:gate")
  end
end
