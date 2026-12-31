# frozen_string_literal: true

require "spec_helper"
require "support/stream_digest_parity"

# The streaming canonicalize byte-identity gate (moxml/canon#451):
# Canon::Digest.canonicalize_io writes exactly the bytes
# Canon::Digest.digest_io hashes, and those bytes are identical to
# Canon::Digest.canonical_form outside the ledger in
# spec/support/stream_digest_parity.rb (the same ledger the streaming
# digest parity gate uses).
RSpec.describe "streaming canonicalize byte parity" do
  def expect_ledger(found, ledger, label)
    %i[diff stream_raise in_memory_raise].each do |kind|
      extra = found[kind] - ledger[kind]
      missing = ledger[kind] - found[kind]
      expect(extra).to be_empty,
                       "#{label} #{kind}: unexpected #{extra.inspect}"
      expect(missing).to be_empty,
                         "#{label} #{kind}: stale ledger entries " \
                         "#{missing.inspect}"
    end
  end

  describe "XML conformance corpus" do
    it "writes canonical_form bytes on every non-ledgered case" do
      lane = StreamDigestParity.xml_lane
      skip "ledgered on the leptris SAX streaming lane" if lane == :other_stream

      ledger = StreamDigestParity.xml_ledger(lane)
      found, = StreamDigestParity.classify(
        StreamDigestParity.xml_cases, :xml, skip: ledger[:skip],
                                            stream: :canonicalize
      )
      expect_ledger(found, ledger, lane)
    end
  end

  describe "JSONTestSuite corpus" do
    it "writes canonical_form bytes on every non-ledgered case" do
      found, counts = StreamDigestParity.classify(
        StreamDigestParity.json_cases, :json, stream: :canonicalize
      )
      expect_ledger(found, StreamDigestParity.json_ledger, :json)
      expect(counts[:same]).to be > 90
    end
  end

  describe "yaml-test-suite corpus" do
    it "writes canonical_form bytes on every non-ledgered case" do
      lane = Canon::YamlBackend.active
      ledger = StreamDigestParity::YAML_LEDGERS.fetch(lane)
      found, = StreamDigestParity.classify(
        StreamDigestParity.yaml_cases, :yaml, stream: :canonicalize
      )
      expect_ledger(found, ledger, "yaml #{lane}")
    end
  end
end
