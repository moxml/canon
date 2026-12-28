# frozen_string_literal: true

require "spec_helper"
require "stringio"

# TEMPORARY Windows diagnostic probe (deleted before merge).
RSpec.describe "zz tmp win probe" do
  it "prints the windows streaming outputs" do
    next unless Gem.win_platform?

    sink = Struct.new(:buffer, :bytes) do
      def initialize
        super(+"", 0)
      end

      def <<(chunk)
        self.buffer << chunk
        self.bytes += chunk.bytesize
        self
      end

      def hexdigest
        buffer
      end
    end
    doc = File.read(File.join(__dir__,
                              "../fixtures/corpora/xml-conformance/namespaces/err_9.xml"))
    stream = Canon::Digest::C14nStream.new(sink.new)
    Canon::Xml::Sax.parse_io(StringIO.new(doc), stream)
    stream.finish
    warn "DBG native_fast=#{defined?(Leptris::XML::NATIVE_FAST).inspect}"
    warn "DBG err9 file=#{doc.inspect}"
    warn "DBG err9 mem=#{Canon::Digest.canonical_form(doc, :xml).inspect}"
    warn "DBG err9 stream=#{stream.hexdigest.inspect}"

    rel = '<r xmlns:p="relative"/>'
    stream2 = Canon::Digest::C14nStream.new(sink.new)
    Canon::Xml::Sax.parse_io(StringIO.new(rel), stream2)
    stream2.finish
    warn "DBG relative stream=#{stream2.hexdigest.inspect}"
    warn "DBG relative mem=#{begin
      Canon::Digest.canonical_form(rel, :xml).inspect
    rescue StandardError => e
      "ERROR #{e.class}: #{e.message}"
    end}"
  end
end
