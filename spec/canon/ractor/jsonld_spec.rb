# frozen_string_literal: true

require "spec_helper"
require "support/ractor"

# JSON-LD expansion and RDFC-1.0 canonicalization from a worker Ractor
# (moxml/canon#486): the pure-Ruby expansion pipeline must hold no
# main-Ractor-only state, so a worker produces the same canonical
# N-Quads and digest as the main Ractor.
RSpec.describe "Canon::Jsonld from a worker Ractor" do
  let(:document) do
    '{"@context":{"ex":"http://example.org/"},"@id":"http://example.org/a",' \
      '"ex:name":"Alice","ex:knows":[{"@id":"_:x"},{"@id":"_:y"}]}'
  end

  before do
    skip RactorSpecSupport.skip_reason if RactorSpecSupport.skip_reason

    # Warm the autoloads on the main Ractor (Ruby 3.x workers cannot
    # autoload): the spec exercises the pure-Ruby pipeline state, not
    # the autoload boundary.
    Canon::Jsonld.canonical_rdf(document)
  end

  it "produces the same canonical N-Quads and digest in a worker" do
    expected_canonical = Canon::Jsonld.canonical_rdf(document)
    expected_digest = Canon::Jsonld.canonical_digest(document)

    worker = Ractor.new(document) do |input|
      [
        Canon::Jsonld.canonical_rdf(input),
        Canon::Jsonld.canonical_digest(input),
      ]
    end

    canonical, digest = RactorSpecSupport.result(worker)
    expect(canonical).to eq(expected_canonical)
    expect(digest).to eq(expected_digest)
  end

  it "agrees with a reordered equivalent document on the main Ractor" do
    reordered = '{"@id":"http://example.org/a","ex:knows":[{"@id":"_:z"},' \
                '{"@id":"_:w"}],"ex:name":"Alice",' \
                '"@context":{"ex":"http://example.org/"}}'
    canonical = RactorSpecSupport.result(
      Ractor.new(document) { |input| Canon::Jsonld.canonical_rdf(input) },
    )
    expect(canonical).to eq(Canon::Jsonld.canonical_rdf(document))
    expect(Canon::Jsonld.equivalent?(document, reordered)).to be(true)
  end
end
