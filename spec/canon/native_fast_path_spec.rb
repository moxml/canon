# frozen_string_literal: true

require "spec_helper"
require "stringio"

# Differential parity for the automatic native fast paths
# (moxml/canon#538): the default `native: :auto` lane must produce the
# same results as the explicit pure-Ruby `native: false` lane, and the
# capability surface must describe both extension states consistently.
RSpec.describe "Canon::Native automatic fast paths" do
  let(:native) { Canon::Native }

  def string_io(text)
    StringIO.new(text)
  end

  def semantic_shape(left, right, **options)
    result = Canon::Comparison.equivalent?(
      left, right,
      { format: :xml, diff_algorithm: :semantic, verbose: true, **options }
    )
    {
      equivalent: result.equivalent?,
      differences: result.differences.map do |diff|
        [diff.path, diff.dimension.to_s, diff.reason,
         diff.normative?, diff.serialized_before, diff.serialized_after]
      end,
      operations: result.operations.map do |operation|
        [operation.type.to_s, operation[:path], operation[:changes]]
      end,
      statistics: result.match_options[:tree_diff_statistics],
    }
  end

  def cbor_diff_shape(result)
    result.differences.map do |diff|
      [diff.path, diff.kind, diff.message, diff.value_a, diff.value_b]
    end
  end

  describe "capabilities" do
    it "reports a consistent capability shape in both extension states" do
      caps = native.capabilities
      expect(caps).to be_frozen
      expect(caps[:available]).to eq(native.available?)
      expect(caps.keys).to eq(%i[available version operations automatic])
      expect(caps[:operations].keys).to eq(
        %i[canonicalization streaming jcs cbor rdfc semantic_diff merge patch],
      )
      expect(caps[:operations]).to be_frozen
      if native.available?
        expect(caps[:version]).to match(/\A\d+\.\d+\.\d+\z/)
        expect(caps[:operations][:jcs]).to be(true)
        expect(caps[:operations][:canonicalization])
          .to include(:xml, :json, :yaml, :html)
        expect(caps[:automatic]).to include(:jcs, :cbor, :rdfc,
                                            :xml_streaming, :semantic_diff)
      else
        expect(caps[:version]).to be_nil
        expect(caps[:operations].values)
          .to eq([[], [], false, false, false, [], [], []])
        expect(caps[:automatic]).to eq([])
      end
    end
  end

  describe "JCS and JSON Lines" do
    let(:jsonl) do
      "{\"b\":1,\"a\":2}\n{\"z\":[1,2],\"y\":true}\n"
    end

    it "matches pure Ruby under native: :auto" do
      json = '{"b":[3,2,1],"a":{"x":"é"}}'
      expect(Canon::Json::JCS.canonicalize(json))
        .to eq(Canon::Json::JCS.canonicalize(json, native: false))
      if native.available?
        expect(Canon::Json::JCS.canonicalize(json))
          .to eq(Canon::Json::JCS.canonicalize(json, native: true))
      end
    end

    it "routes JSON Lines records through the selected JCS lane" do
      expect(Canon::Multidoc::Jsonl.canonical_form(jsonl))
        .to eq(Canon::Multidoc::Jsonl.canonical_form(jsonl, native: false))
      expect(Canon::Multidoc::Jsonl.canonical_digest(jsonl))
        .to eq(Canon::Multidoc::Jsonl.canonical_digest(jsonl, native: false))
      expect(Canon::Multidoc::Jsonl.digests(jsonl))
        .to eq(Canon::Multidoc::Jsonl.digests(jsonl, native: false))
      expect(Canon::Multidoc::Jsonl.equivalent?(jsonl, jsonl, sorted: true))
        .to be(true)
      out = +""
      Canon::Multidoc::Jsonl.canonicalize_io(string_io(jsonl), out)
      pure_out = +""
      Canon::Multidoc::Jsonl.canonicalize_io(string_io(jsonl), pure_out,
                                             native: false)
      expect(out).to eq(pure_out)
      expect(Canon::Multidoc::Jsonl.digest_io(string_io(jsonl)))
        .to eq(Canon::Multidoc::Jsonl.digest_io(string_io(jsonl),
                                                native: false))
      if native.available?
        expect(Canon::Multidoc::Jsonl.canonical_form(jsonl, native: true))
          .to eq(Canon::Multidoc::Jsonl.canonical_form(jsonl, native: false))
      else
        expect do
          Canon::Multidoc::Jsonl.canonical_form(jsonl, native: true)
        end.to raise_error(Canon::Native::NotBuiltError)
      end
    end

    it "keeps JCS refusals identical under automatic routing" do
      invalid = '{"a":1,"a":2}'
      expect do
        Canon::Json::JCS.canonicalize(invalid)
      end.to raise_error(Canon::Json::JCS::Error, /duplicate key/)
      expect do
        Canon::Multidoc::Jsonl.canonical_form("not json\n")
      end.to raise_error(Canon::JsonlParseError)
    end
  end

  describe "CBOR and RDFC" do
    let(:cbor_input) { "\xbf\x61b\x02\x61a\x01\xff".b }
    let(:cbor_a) { "\xa2\x61a\x01\x61b\x02".b }
    let(:cbor_b) { "\xa2\x61b\x02\x61a\x01".b }
    let(:nquads) do
      "_:b1 <http://example.org/p> _:b2 .\n" \
        "_:b2 <http://example.org/p> _:b1 .\n" \
        "<http://example.org/s> <http://example.org/p> \"v\" .\n"
    end

    it "matches pure Ruby for CBOR entry points" do
      expect(Canon::Cbor.canonical_form(cbor_input))
        .to eq(Canon::Cbor.canonical_form(cbor_input, native: false))
      expect(Canon::Cbor.canonical_digest(cbor_input))
        .to eq(Canon::Cbor.canonical_digest(cbor_input, native: false))
      expect(Canon::Cbor.equivalent?(cbor_a, cbor_b)).to be(true)
      expect(Canon::Cbor.equivalent?(cbor_a, cbor_b, native: false))
        .to be(true)
      auto_diff = Canon::Cbor.diff(cbor_a, "\xa1\x61a\x01".b)
      pure_diff = Canon::Cbor.diff(cbor_a, "\xa1\x61a\x01".b,
                                   native: false)
      expect(auto_diff.equivalent?).to eq(pure_diff.equivalent?)
      expect(auto_diff.equivalent?).to be(false)
      expect(cbor_diff_shape(auto_diff)).to eq(cbor_diff_shape(pure_diff))
      if native.available?
        expect(Canon::Cbor.canonical_form(cbor_input, native: true))
          .to eq(Canon::Cbor.canonical_form(cbor_input, native: false))
        expect(Canon::Cbor.canonical_digest(cbor_input, native: true))
          .to eq(Canon::Cbor.canonical_digest(cbor_input, native: false))
      end
    end

    it "matches pure Ruby for RDFC entry points" do
      expect(Canon::Rdfc.canonicalize(nquads))
        .to eq(Canon::Rdfc.canonicalize(nquads, native: false))
      expect(Canon::Rdfc.canonical_digest(nquads))
        .to eq(Canon::Rdfc.canonical_digest(nquads, native: false))
      expect(Canon::Rdfc.equivalent?(nquads, nquads)).to be(true)
      expect(Canon::Rdfc.equivalent?(nquads, nquads, native: false))
        .to be(true)
      expect(Canon::Rdfc.diff(nquads, nquads))
        .to eq(Canon::Rdfc.diff(nquads, nquads, native: false))
      if native.available?
        expect(Canon::Rdfc.canonicalize(nquads, native: true))
          .to eq(Canon::Rdfc.canonicalize(nquads, native: false))
        expect(Canon::Rdfc.canonical_digest(nquads, native: true))
          .to eq(Canon::Rdfc.canonical_digest(nquads, native: false))
      end
    end
  end

  describe "streaming, semantic diff and merge" do
    let(:xml) { "<root b=\"2\" a=\"1\"><item>café</item></root>" }

    it "matches pure Ruby for streaming XML digest and canonical bytes" do
      expect(Canon::Digest.digest_io(string_io(xml), :xml))
        .to eq(Canon::Digest.digest_io(string_io(xml), :xml, native: false))
      auto_out = +""
      pure_out = +""
      Canon::Digest.canonicalize_io(string_io(xml), auto_out, format: :xml)
      Canon::Digest.canonicalize_io(string_io(xml), pure_out,
                                    format: :xml, native: false)
      expect(auto_out).to eq(pure_out)
      if native.available?
        expect(Canon::Digest.digest_io(string_io(xml), :xml, native: true))
          .to eq(Canon::Digest.digest_io(string_io(xml), :xml, native: false))
      end
    end

    it "matches pure Ruby for semantic diff automatic routing" do
      left = "<root><item>old</item><keep>same</keep></root>"
      right = "<root><item>new</item><keep>same</keep></root>"
      pure = semantic_shape(left, right, native: false)
      expect(semantic_shape(left, right)).to eq(pure)
      if native.available?
        expect(semantic_shape(left, right, native: true)).to eq(pure)
      end
    end

    it "matches pure Ruby for merge automatic routing" do
      base = '{"a":1,"b":2}'
      ours = '{"a":10,"b":2}'
      theirs = '{"a":1,"b":20}'
      pure = Canon::Merge.merge(base, ours, theirs, format: :json,
                                                    native: false)
      auto = Canon::Merge.merge(base, ours, theirs, format: :json)
      expect(auto.merged).to eq(pure.merged)
      expect(auto.conflicts).to eq(pure.conflicts)
      expect(auto.clean?).to eq(pure.clean?)
      if native.available?
        forced = Canon::Merge.merge(base, ours, theirs, format: :json,
                                                        native: true)
        expect(forced.merged).to eq(pure.merged)
        expect(forced.conflicts).to eq(pure.conflicts)
      end
    end
  end
end
