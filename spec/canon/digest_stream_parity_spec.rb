# frozen_string_literal: true

require "spec_helper"
require "support/stream_digest_parity"
require "stringio"
require "yaml"

# The streaming digest parity gate (moxml/canon#411): digest_io equals
# the in-memory digest on every corpus document where the lanes claim
# identity; every divergence is ledgered in
# spec/support/stream_digest_parity.rb with its family. The gate fails
# on a finding beyond the ledger and on a stale ledger entry.
RSpec.describe "streaming digest corpus parity" do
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
    let(:cases) { StreamDigestParity.xml_cases }
    let(:lane) { StreamDigestParity.xml_lane }

    it "matches the in-memory digest on every non-ledgered case" do
      skip "ledgered on the leptris SAX streaming lane" if lane == :other_stream

      ledger = StreamDigestParity.xml_ledger(lane)
      found, = StreamDigestParity.classify(cases, :xml, skip: ledger[:skip])
      expect_ledger(found, ledger, lane)
      ledger[:skip].each do |id|
        expect(cases.map { |entry| entry[:id] }).to include(id)
      end
    end

    it "vendored the corpus of all four engine lanes" do
      expect(cases.count).to eq(191)
    end

    # moxml/canon#482: the XML streaming digest rides the canon-rs
    # chunk-fed C14N writer under the native extension (the pure-Ruby
    # SAX writer without it). The native lane must keep the existing
    # streaming outputs byte-for-byte: every corpus document yields the
    # same digest, or both lanes refuse.
    it "keeps the native XML streaming lane byte-identical to the pure-Ruby lane" do
      skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?

      cases.each do |entry|
        native = StreamDigestParity.attempt do
          Canon::Digest.digest_io(StringIO.new(entry[:source]), :xml,
                                  native: true)
        end
        pure = StreamDigestParity.attempt do
          Canon::Digest.digest_io(StringIO.new(entry[:source]), :xml,
                                  native: false)
        end
        expect(native).to eq(pure), entry[:id]
      end
    end
  end

  describe "JSONTestSuite corpus" do
    let(:cases) { StreamDigestParity.json_cases }

    it "matches the in-memory digest on every non-ledgered case" do
      found, counts = StreamDigestParity.classify(cases, :json)
      expect_ledger(found, StreamDigestParity.json_ledger, :json)
      expect(counts[:same]).to be > 90
    end
  end

  describe "yaml-test-suite corpus" do
    let(:cases) { StreamDigestParity.yaml_cases }

    it "matches the in-memory digest on every non-ledgered case" do
      lane = Canon::YamlBackend.active
      ledger = StreamDigestParity::YAML_LEDGERS.fetch(lane)
      found, = StreamDigestParity.classify(cases, :yaml)
      expect_ledger(found, ledger, "yaml #{lane}")
    end

    # moxml/canon#482: the canon-rs chunked YAML stream diverges from
    # canon's streaming YAML writer on the yaml-test-suite corpus, so
    # the default `native: :auto` lane keeps the pure-Ruby writer; the
    # corpus parity ledger above stays pinned to the pure-Ruby bytes.
    it "keeps the pure-Ruby YAML streaming writer by default" do
      skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?

      cases.each do |entry|
        default = StreamDigestParity.attempt do
          Canon::Digest.digest_io(StringIO.new(entry[:source]), :yaml)
        end
        pure = StreamDigestParity.attempt do
          Canon::Digest.digest_io(StringIO.new(entry[:source]), :yaml,
                                  native: false)
        end
        expect(default).to eq(pure), entry[:id]
      end
    end
  end
end
