# frozen_string_literal: true

require "spec_helper"
require_relative "../../scripts/canon_fuzz"

# Canon-level differential fuzz harness (moxml/canon#435): seeded,
# structure-aware generated inputs through the engine-lane, formatter
# idempotency, determinism, streaming-digest and comparator-verdict
# properties. Heavy by design, so gated like the allocation-budget lane:
# set CANON_FUZZ_SPEC=1 to run it. Budgets come from CANON_FUZZ_ITERATIONS
# (default 25) and CANON_FUZZ_SEED (default 20261230); CANON_FUZZ_CASE
# reproduces one generated case from a failure message.
RSpec.describe "canon differential fuzz", if: ENV["CANON_FUZZ_SPEC"] == "1" do
  it "reproduces a generated case from its seed and index" do
    first = CanonFuzz::Generator.xml_case(12_345, 7)
    second = CanonFuzz::Generator.xml_case(12_345, 7)
    expect(first[:input]).to eq(second[:input])
    expect(first[:pairs]).to eq(second[:pairs])
  end

  it "covers every generator family within one cycle" do
    {
      xml: CanonFuzz::Generator::XML_FAMILIES,
      json: CanonFuzz::Generator::JSON_FAMILIES,
      yaml: CanonFuzz::Generator::YAML_FAMILIES,
      html: CanonFuzz::Generator::HTML_FAMILIES,
    }.each do |format, families|
      features = families.length.times.flat_map do |index|
        CanonFuzz::Generator.public_send("#{format}_case", 20_261_230,
                                         index)[:features]
      end
      expect(features).to include(*families)
    end
  end

  it "keeps every differential property within its ledger" do
    seed = Integer(ENV.fetch("CANON_FUZZ_SEED", "20261230"))
    iterations = Integer(ENV.fetch("CANON_FUZZ_ITERATIONS", "25"))
    result = CanonFuzz::Harness.new(
      seed: seed,
      iterations: iterations,
      case_index: ENV.fetch("CANON_FUZZ_CASE", nil),
      properties: ENV.fetch("CANON_FUZZ_PROPERTIES", nil),
    ).run
    expect(result[:failures]).to be_empty,
                                 CanonFuzz::Harness.describe_failures(result)
  end
end
