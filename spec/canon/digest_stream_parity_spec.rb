# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "yaml"

# The streaming digest parity gate (moxml/canon#411): digest_io equals
# the in-memory digest on every corpus document where the lanes claim
# identity; every divergence is ledgered here with its family. The gate
# fails on a finding beyond the ledger and on a stale ledger entry.
#
# XML families (the streaming lane is the SAX-fed C14N writer):
# * DTD internal subset: the leptris streaming SAX feed did not parse
#   internal DTD subsets (element/attlist/entity declarations;
#   leptris/leptris-ruby#801); leptris 1.10.21.0 (leptris#2505) closed
#   the feed gap, and the previously stream-raised subset documents
#   now agree or land in the entity-marker family below.
# * entity references in C14N (canon#428): the in-memory lanes now
#   expand internal-DTD entity references (C14n routes entity-bearing
#   documents through the SAX builder, whose parse sees the engine's
#   expanded character data, and the native lane guards them to that
#   processor). The entity-marker family (bigentname.xml,
#   c14n/example-5.xml, ent_738805.xml, entity-in-ns-uri.xml,
#   undeclared-entity.xml) agrees. Three documents the family used to
#   cover remain ledgered under their own causes:
#   - boundaries1.xml: document-level PI ordering (as example-1/pi2)
#     plus the SAX text-node boundary after CDATA;
#   - c14n/example-4.xml: attribute-value whitespace at the SAX seam —
#     the streaming writer cannot tell a literal attribute newline
#     from one a character reference produced and normalizes both,
#     while the DOM lanes preserve the character references;
#   - issue655.xml: entity replacement text holding a character
#     reference (`&#xA;`) — the in-memory processor decodes it
#     (rendering `&#xA;`), the streaming SAX event carries the
#     literal text (rendered `&amp;#xA;`); libxml2 normalizes it to
#     a space (upstream entity-value char-ref handling).
# * malformed namespace input (namespaces/err_2, err_3, err_10,
#   err_11): libxml2 recovers, the streaming SAX feed refuses.
# * non-ASCII element name (japancrlf.xml): the leptris streaming SAX
#   feed refuses it (its string lane accepts it;
#   leptris/leptris-ruby#801).
# * PI payload whitespace (c14n/example-1.xml): the native lane emits a
#   trailing LF after the last epilog PI; the streaming writer matches
#   libxml2 (leading LF only, no trailing LF).
# * empty CDATA section (emptycdata.xml): the streaming SAX feed emits
#   no cdata event for `<![CDATA[]]>` (the in-memory lanes keep an
#   empty CDATA child, which blocks the whitespace-only-leaf rule and
#   drops the surrounding newlines); the streaming lane sees the two
#   newlines as one pending text run and keeps it.
# * libxml2 namespace-prefix quirk (namespaces/err_8 — native lane):
#   libxml2's C14N reads an `xmlns…`-prefixed attribute name as a
#   namespace declaration; the streaming lane applies the xml-prefix
#   fixed binding and omits the rebinding.
# * duplicate expanded-name attributes (namespaces/err_9.xml — Windows
#   native lane only): the invalid document's equal (URI, local) sort
#   keys tie-break differently under the Windows libc qsort.
# * duplicate expanded-name attributes (namespaces/err_9.xml — native
#   lane since moxml 0.6.90): moxml's StrictWF strict-parse
#   pre-validator rejects the Namespaces-WF violation, so the native
#   C14N lane falls back to the Ruby processor and reports the same
#   recovery shape as the ruby_moxml lane (one of the two attributes).
# * document-level PI ordering (ruby lanes: c14n/example-1, pi2): the
#   Ruby processor renders the document element first.
# * undeclared entity (undeclared-entity.xml): libxml2 renders a
#   replacement character; the streaming lane emits the literal text.
# * malformed namespace recovery (namespaces/err_1, err_9 — ruby
#   lanes): the Ruby tree builder's recovery shape differs.
#
# YAML families (the streaming lane is Psych's event parser; the
# default in-memory loader is yeptris):
# * parser acceptance differences: 29 suite documents Psych refuses and
#   yeptris accepts, 30 documents yeptris refuses and Psych accepts.
# * scalar/typing differences: 8 documents (tags, !!binary, anchors
#   with colons, folded document scalars).
# * under CANON_YAML_BACKEND=psych (in-memory Psych too) only the
#   container-tag documents differ: !!omap (J7PZ) and !!set (2XXW).
#
# JSON families:
# * i_structure_500_nested_arrays.json: ledgered dynamically on engine
#   builds whose nesting guard caps below 500 (the mingw builds refuse
#   a 500-deep array where the Unix builds accept 999).
module StreamDigestParity
  module_function

  XML_ROOT = File.join(__dir__, "../fixtures/corpora/xml-conformance").freeze
  JSON_ROOT = File.join(__dir__,
                        "../fixtures/corpora/json-test-suite/test_parsing").freeze
  YAML_ROOT = File.join(__dir__,
                        "../fixtures/corpora/yaml-test-suite/src").freeze
  JSON_KINDS = %w[y n i].freeze
  AGREEING = %i[same both_raise].freeze

  def xml_cases
    Dir.glob(File.join(XML_ROOT, "**/*.xml")).filter_map do |path|
      id = path.delete_prefix("#{XML_ROOT}/")
      content = File.read(path)
      next nil if content.include?("<!-- Items deliberately not well") ||
        content.include?("<!DOCTYPE doc [ <!-- INVALID")

      { id: id, source: content }
    end
  end

  def json_cases
    Dir.glob(File.join(JSON_ROOT, "*.json")).filter_map do |path|
      id = File.basename(path)
      next nil unless JSON_KINDS.include?(id[0])

      { id: id, source: File.read(path) }
    end
  end

  def yaml_cases
    Dir.glob(File.join(YAML_ROOT, "*.yaml")).filter_map do |path|
      id = File.basename(path, ".yaml")
      meta = YAML.safe_load_file(path, aliases: true)
      next nil unless meta.is_a?(Array) && !meta.empty? && meta.first.is_a?(Hash)

      { id: id, source: meta.first["yaml"] }
    end.reject { |entry| entry[:source].nil? }
  end

  def outcome(source, format)
    mem = attempt { Canon::Digest.digest(source, format) }
    str = attempt { Canon::Digest.digest_io(StringIO.new(source), format) }
    if mem[0] == :ok && str[0] == :ok
      mem[1] == str[1] ? :same : :diff
    elsif mem[0] != :ok && str[0] != :ok
      :both_raise
    elsif mem[0] != :ok
      :in_memory_raise
    else
      :stream_raise
    end
  end

  def attempt
    [:ok, yield]
  rescue StandardError
    [:err, nil]
  end

  def classify(cases, format, skip: [])
    found = Hash.new { |hash, key| hash[key] = [] }
    counts = Hash.new(0)
    cases.each do |entry|
      next if skip.include?(entry[:id])

      verdict = outcome(entry[:source], format)
      counts[verdict] += 1
      found[verdict] << entry[:id] unless AGREEING.include?(verdict)
    end
    [found, counts]
  end

  # The in-memory JSON engine's nesting guard is build-dependent: the
  # mingw (Windows) build refuses a 500-deep array where the Unix
  # builds accept 999. The streaming writer's guard is the Unix value
  # (JsonStream::MAX_DEPTH); on a lower-capped build the corpus's
  # 500-deep case is an engine refusal, not a divergence.
  def json_ledger
    ledger = JSON_LEDGER
    return ledger if engine_json_accepts_depth_500?

    ledger.merge(in_memory_raise: ledger[:in_memory_raise] +
                                  %w[i_structure_500_nested_arrays.json])
  end

  def engine_json_accepts_depth_500?
    Canon.format_json("#{'[' * 500}#{']' * 500}")
    true
  rescue StandardError
    false
  end

  # The native C14N lane's attribute sort is not a stable tie-break
  # across libc qsort implementations: for namespaces/err_9.xml (invalid
  # XML — two attributes with the same expanded name) the Windows build
  # emits b:err before a:err where the Unix builds keep document order.
  # The strict parse may also refuse the document outright (moxml
  # 0.6.90 StrictWF): the native lane then falls back to the Ruby
  # processor, whose recovery shape differs from the streaming lane's
  # on every platform. Probe the fallback so the entry drops when the
  # engine accepts the document again.
  def xml_ledger(lane)
    ledger = XML_LEDGERS.fetch(lane)
    return ledger unless lane == :native

    extra = []
    extra << "namespaces/err_9.xml" if native_falls_back_on_err_9?
    extra << "namespaces/err_9.xml" if Gem.win_platform?
    return ledger if extra.empty?

    ledger.merge(diff: (ledger[:diff] + extra).uniq)
  end

  def native_falls_back_on_err_9?
    source = File.read(File.join(XML_ROOT, "namespaces/err_9.xml"))
    Canon::Xml::C14n.native_canonicalize(source, false).nil?
  rescue StandardError
    false
  end

  def xml_lane
    if Canon::XmlBackend.nokogiri?
      :ruby_nokogiri
    elsif Canon::XmlParsing.moxml_adapter_name != :leptris
      :other_stream
    elsif ENV["CANON_C14N_BACKEND"].to_s.casecmp("ruby").zero? ||
        !Canon::Xml::C14n.native_c14n_available?
      :ruby_moxml
    else
      :native
    end
  end

  XML_STREAM_RAISE = %w[
    namespaces/err_10.xml namespaces/err_11.xml namespaces/err_2.xml
    namespaces/err_3.xml
  ].freeze

  XML_LEDGERS = {
    native: {
      skip: [],
      diff: %w[boundaries1.xml c14n/example-1.xml c14n/example-4.xml
               emptycdata.xml issue655.xml namespaces/err_8.xml],
      stream_raise: XML_STREAM_RAISE,
      in_memory_raise: [],
    }.freeze,
    ruby_moxml: {
      skip: [],
      diff: %w[boundaries1.xml c14n/example-1.xml c14n/example-4.xml
               emptycdata.xml issue655.xml namespaces/err_8.xml
               namespaces/err_9.xml pi2.xml],
      stream_raise: XML_STREAM_RAISE,
      in_memory_raise: [],
    }.freeze,
    ruby_nokogiri: {
      skip: [],
      diff: %w[boundaries1.xml c14n/example-1.xml c14n/example-4.xml
               emptycdata.xml issue655.xml namespaces/err_1.xml
               namespaces/err_9.xml pi2.xml],
      stream_raise: XML_STREAM_RAISE,
      in_memory_raise: [],
    }.freeze,
  }.freeze

  JSON_LEDGER = {
    diff: [],
    stream_raise: [],
    in_memory_raise: [],
  }.freeze

  YAML_LEDGERS = {
    yeptris: {
      diff: %w[565N 652Z DK3J DWX9 FP8R S4JQ T26H Y2GN],
      stream_raise: %w[
        2JQS 2LFX 2SXE 4ABK 4MUZ 58MP 5MUD 5T43 6LVF 6M2F 8XYN 9SA2 BEC7
        CFD4 DBG4 FRK4 HM87 HWV9 K3WX M2N8 NJ66 NKF9 QT73 S3PD UKK6 UT92
        VJP3 W4TN W5VH
      ],
      in_memory_raise: %w[
        26DV 3HFZ 4H7K 4Q9F 4RWC 6FWR 753E 93WF 9HCY 9JBA B3HG BS4K CVW2
        EB22 G5U8 G992 K527 KS4U M9B4 MJS9 MUS6 MYW6 QB6E QLJ7 RHX7 SU5Z
        T5N4 TS54 X4QW YJV2
      ],
    }.freeze,
    psych: {
      diff: %w[J7PZ],
      stream_raise: [],
      in_memory_raise: %w[2XXW],
    }.freeze,
  }.freeze
end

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
  end
end
