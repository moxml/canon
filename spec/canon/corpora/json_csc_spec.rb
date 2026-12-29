# frozen_string_literal: true

require "spec_helper"

# Canon-level gate over the vendored RFC 8785 (JCS) reference vector
# set (cyberphone/json-canonicalization testdata, moxml/canon#434):
# every input/output pair must canonicalize byte-exactly to the
# published output. The outhex/ directory carries the same expected
# bytes in hexadecimal notation; the gate cross-checks both spellings
# so a corrupted or line-ending-mangled fixture fails as a corpus
# defect rather than a JCS one. All six inputs are valid I-JSON
# documents; the vector set defines no refusal cases.
module JsonCscGate
  ROOT = File.join(__dir__, "../../fixtures/corpora/json-csc").freeze
  VECTORS = %w[arrays french structures unicode values weird].freeze

  module_function

  def cases
    VECTORS.map do |name|
      expected = File.binread(File.join(ROOT, "output", "#{name}.json"))
      {
        id: name,
        input: File.read(File.join(ROOT, "input", "#{name}.json"),
                         encoding: Encoding::UTF_8),
        expected: expected,
        outhex: decode_hex(File.read(File.join(ROOT,
                                               "outhex/#{name}.txt"))),
      }
    end
  end

  def decode_hex(text)
    text.split.map { |byte| byte.to_i(16) }.pack("C*")
  end

  def canonicalize(item)
    Canon::Json::JCS.canonicalize(item[:input])
  end

  def outcome(item)
    canonicalize(item).b == item[:expected] ? :passed : :failed
  rescue Canon::Error
    :failed
  end
end

RSpec.describe "json-csc (RFC 8785 JCS) reference vector gate" do
  let(:cases) { JsonCscGate.cases }

  it "vendored the full vector set with matching outhex spellings" do
    expect(cases.count).to eq(6)
    cases.each do |c|
      message = "#{c[:id]}: outhex/ does not decode to output/"
      expect(c[:outhex]).to eq(c[:expected]), message
    end
    if ConformanceRegistry.enabled?
      outcomes = cases.map { |item| JsonCscGate.outcome(item) }
      ConformanceRegistry.record(
        suite: "json-csc (RFC 8785 JCS reference vectors)",
        lane: "json: Canon::Json::JCS",
        total: cases.count,
        passed: outcomes.count { |item| item == :passed },
        notes: "outhex/ cross-checked; no refusal cases in the vector set",
      )
    end
  end

  JsonCscGate.cases.each do |c|
    it "canonicalizes #{c[:id]} byte-exactly to the reference output" do
      expect(JsonCscGate.canonicalize(c).b).to eq(c[:expected])
    end

    it "canonicalizes #{c[:id]} to a fixed point" do
      once = JsonCscGate.canonicalize(c)
      expect(once.encoding).to eq(Encoding::UTF_8)
      expect(Canon::Json::JCS.canonicalize(once).b).to eq(c[:expected])
    end
  end
end
