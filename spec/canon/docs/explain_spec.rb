# frozen_string_literal: true

require "spec_helper"

# Review gate for the change explanation document (moxml/canon#485): the
# tokens asserted here read the implementation's own constants, so an
# explanation-lane change without a doc update fails.
RSpec.describe "change explanation document review" do
  let(:path) { File.join(__dir__, "../../../docs/features/explain.adoc") }
  let(:doc) { File.read(path) }

  it "exists" do
    expect(File.exist?(path)).to be(true)
  end

  it "cites the entry points" do
    %w[
      Canon::Explain.summary Canon::Explain.explain Canon::Explain.narrate
      Canon::Explain::Summary Canon::Explain::Change
      Canon::Explain::HttpProvider Canon::Explain::ProviderError
      Canon.explain Canon.explain_summary
    ].each do |entry|
      expect(doc).to include(entry)
    end
  end

  it "cites every change kind and count key" do
    Canon::Explain::Change::KINDS.each do |kind|
      expect(doc).to include("`:#{kind}`")
    end

    summary = Canon::Explain.summary('{"a":1}', '{"a":2,"b":3}', format: :json)
    expect(summary.counts.keys).to include(:total, :normative, :informative)
    summary.counts.each_key do |key|
      expect(doc).to include("`#{key}`")
    end
  end

  it "cites the change fields and exercises a summary" do
    %w[path kind dimension normative formatting before after reason
       description].each do |field|
      expect(doc).to include("`#{field}`")
    end

    summary = Canon::Explain.summary('{"a":1}', '{"a":2}', format: :json)
    expect(summary.changes.first.to_h.keys.map(&:to_s)).to eq(
      %w[path kind dimension normative formatting before after reason description],
    )
    expect(summary.text).to eq(
      "The two json documents differ: 1 change (1 changed).\n" \
      "- Changed value at a: 1 → 2.",
    )
    expect(Canon::Explain.explain('{"a":1}', '{"a":2}', format: :json))
      .to eq(summary.text)
    expect(Canon.explain('{"a":1}', '{"a":2}', format: :json))
      .to eq(summary.text)
    expect(Canon.explain_summary('{"a":1}', '{"a":2}', format: :json).to_h)
      .to eq(summary.to_h)
  end

  it "cites the summary shape keys and profile option" do
    summary = Canon::Explain.summary(
      '{"a":1,"b":2}', '{"b":2,"a":1}', format: :json, profile: :strict
    )
    expect(summary.to_h.keys.map(&:to_s)).to eq(
      %w[format equivalent profile algorithm counts changes text],
    )
    expect(summary.to_h[:profile]).to eq(:strict)
    expect(summary.changes.first.kind).to eq(:reordered)
    expect(doc).to include("profile:")
    expect(doc).to include("diff_algorithm:")
    expect(doc).to include("`profile:`")
  end

  it "cites every count key and the informative classification" do
    summary = Canon::Explain.summary(
      '<r a="1" b="2"/>', '<r b="2" a="1"/>', format: :xml
    )
    expect(summary.equivalent?).to be(true)
    expect(summary.changes.first.informative?).to be(true)
    expect(doc).to include("Informative changes")
    expect(doc).to include("without")
    expect(doc).to include("affecting equivalence")
  end

  it "cites the CLI options and exit-code contract" do
    %w[--format --profile --json --provider-endpoint --redact].each do |option|
      expect(doc).to include(option)
    end
    expect(doc).to include("exits `0`")
    expect(doc).to include("`1` when they differ")
    expect(doc).to include("canon explain FILE1 FILE2")
    expect(doc).to include("canon diff")
  end

  it "cites the provider contract, env vars and wire shape" do
    expect(doc).to include("CANON_EXPLAIN_ENDPOINT")
    expect(doc).to include("CANON_EXPLAIN_MODEL")
    expect(doc).to include("CANON_EXPLAIN_API_KEY")
    expect(Canon::Explain::HttpProvider::ENV_ENDPOINT)
      .to eq("CANON_EXPLAIN_ENDPOINT")
    expect(Canon::Explain::HttpProvider::ENV_MODEL)
      .to eq("CANON_EXPLAIN_MODEL")
    expect(Canon::Explain::HttpProvider::ENV_API_KEY)
      .to eq("CANON_EXPLAIN_API_KEY")
    %w[Bearer].each { |token| expect(doc).to include(token) }
    expect(doc).to include("Authorization: Bearer")
    expect(doc).to include('"text"')
    expect(doc).to include('"prompt"')
    expect(doc).to include('"model"')
    expect(doc).to include("--provider-endpoint")
    expect(doc).to include("#complete(prompt)")
    expect(Canon::Explain::ProviderError < Canon::Error).to be(true)
  end

  it "cites the data-handling contract and redaction mask" do
    expect(doc).to include("[[data-handling]]")
    expect(doc).to include("Offline by default")
    expect(doc).to include("no network access")
    expect(doc).to include("never sent")
    expect(doc).to include("never sends the documents")
    expect(doc).to include("[REDACTED]")
    expect(Canon::Explain::Redactor::MASK).to eq("[REDACTED]")
    redactor = Canon::Explain::Redactor.new(["secret-token"])
    expect(redactor.apply("value secret-token here"))
      .to eq("value [REDACTED] here")
    expect(doc).to include("never logged")
    expect(doc).to include("Redaction")
  end

  it "cites the isolation guarantee" do
    expect(doc).to include("never changes equivalence")
    expect(doc).to include("canonical form")
    expect(doc).to include("digest")
    expect(doc).to include("never mutates its inputs")
  end

  it "cites the gate specs" do
    expect(doc).to include("spec/canon/explain_spec.rb")
    expect(doc).to include("spec/canon/commands/explain_command_spec.rb")
    expect(doc).to include("spec/canon/cli_spec.rb")
    expect(doc).to include("spec/canon/docs/explain_spec.rb")
    expect(doc).to include("spec/support/explain_http_stub.rb")
    expect(doc).to include("TCPServer")
    expect(doc).to include("no test doubles")
  end
end
